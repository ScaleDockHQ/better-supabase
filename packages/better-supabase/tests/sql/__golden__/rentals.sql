-- ==== alone: schema supabase/schemas/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block rentals@2 managed
-- @bsb-hash sha256:a48c4069bacf1cc1deea78817aa962654851a9d4b901e833b0ce4712b9e212de
-- Rentals of assets (vehicles, equipment, short-stay units) by the hour, day, night, week or month: rates with seasons, minimum stays and usage allowances, quotes and reservations held against overlap with a turnover buffer, maintenance blocks, check-out and check-in with meter and fuel readings, extras, and late, usage, fuel and damage charges posted on the ledger with the deposit applied, or invoiced every day, week or month through the invoices block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Rentals: assets rented by the hour, day, night, week or month at rates with
-- seasons and minimum stays, held against overlap with a turnover buffer,
-- checked out and in with meter and fuel readings, and charged on the ledger
-- with extras, late returns, usage past the allowance, fuel and damage, or
-- invoiced every day, week or month through the invoices block.

-- A price for renting one asset, or any asset of a kind, per unit of time.
-- quote_rental picks the cheapest rate that covers the period.
create table "better_supabase"."rental_rates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid references "better_supabase"."assets" ("id") on delete cascade,
  "asset_kind" text constraint bsb_rental_rates_asset_kind_check check ("asset_kind" is null or length("asset_kind") >= 1 and length("asset_kind") <= 100),
  "name" text not null constraint bsb_rental_rates_name_check check (length("name") >= 1 and length("name") <= 200),
  "unit" text not null constraint bsb_rental_rates_unit_check check ("unit" in ('hour', 'day', 'night', 'week', 'month')),
  -- Minor units of currency per unit (ADR 0037).
  "price" bigint not null constraint bsb_rental_rates_price_check check ("price" >= 0),
  "currency" char(3) not null constraint bsb_rental_rates_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The fewest units a rental at this rate pays for: a minimum stay.
  "min_units" integer not null default 1 constraint bsb_rental_rates_min_units_check check ("min_units" >= 1),
  -- A season: the rate applies to rentals that start in it.
  "season_from" date,
  "season_to" date,
  -- Usage included per unit, such as 200 km a day or 8 engine hours a day.
  "included_usage" numeric constraint bsb_rental_rates_included_usage_check check ("included_usage" is null or "included_usage" >= 0),
  "usage_unit" text constraint bsb_rental_rates_usage_unit_check check ("usage_unit" is null or "usage_unit" ~ '^[a-z][a-z0-9_]{0,40}$'),
  -- Per usage unit past the included usage.
  "overage_price" bigint not null default 0 constraint bsb_rental_rates_overage_price_check check ("overage_price" >= 0),
  -- Per started hour returned late, after grace_minutes.
  "late_price" bigint not null default 0 constraint bsb_rental_rates_late_price_check check ("late_price" >= 0),
  "grace_minutes" integer not null default 0 constraint bsb_rental_rates_grace_minutes_check check ("grace_minutes" >= 0),
  -- Per percentage point of fuel or charge missing on return.
  "fuel_price" bigint not null default 0 constraint bsb_rental_rates_fuel_price_check check ("fuel_price" >= 0),
  "deposit" bigint not null default 0 constraint bsb_rental_rates_deposit_check check ("deposit" >= 0),
  -- Time the asset stays unavailable after a rental, for cleaning or transport.
  "turnover_minutes" integer not null default 0 constraint bsb_rental_rates_turnover_minutes_check check ("turnover_minutes" >= 0),
  -- How a rental at this rate bills: once when it closes, or every day, week
  -- or month through the invoices block.
  "billing_interval" text not null default 'on_close' constraint bsb_rental_rates_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month')),
  "active" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_rental_rates_check check ("season_to" is null or "season_from" is null or "season_to" >= "season_from")
);
create index "rental_rates_tenant_idx" on "better_supabase"."rental_rates" ("tenant_id", "asset_kind");
create index "rental_rates_asset_idx" on "better_supabase"."rental_rates" ("asset_id") where "asset_id" is not null;
alter table "better_supabase"."rental_rates" enable row level security;
revoke all on "better_supabase"."rental_rates" from public, anon, authenticated;
grant select on "better_supabase"."rental_rates" to authenticated;
grant all on "better_supabase"."rental_rates" to service_role;
create policy bsb_rental_rates_read on "better_supabase"."rental_rates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- A rental of an asset to a party for a period, or a block that keeps the
-- asset off rent (maintenance, an owner's stay). Prices are copied from the
-- rate when the rental is made, so a later rate change leaves it alone.
create table "better_supabase"."rentals" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid not null references "better_supabase"."assets" ("id") on delete restrict,
  "kind" text not null default 'rental' constraint bsb_rentals_kind_check check ("kind" in ('rental', 'block')),
  -- The renter: a registered subject such as a contact. Null on a block.
  "party_type" text,
  "party_id" text,
  "title" text not null constraint bsb_rentals_title_check check (length("title") >= 1 and length("title") <= 200),
  "status" text not null default 'reserved' constraint bsb_rentals_status_check check ("status" in ('quote', 'reserved', 'checked_out', 'returned', 'closed', 'cancelled')),
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  "turnover_minutes" integer not null default 0 constraint bsb_rentals_turnover_minutes_check check ("turnover_minutes" >= 0),
  -- ends_at plus the turnover: the asset is held until then.
  "blocked_until" timestamptz not null,
  "rate_id" uuid references "better_supabase"."rental_rates" ("id") on delete set null,
  "unit" text constraint bsb_rentals_unit_check check ("unit" is null or "unit" in ('hour', 'day', 'night', 'week', 'month')),
  "units" integer constraint bsb_rentals_units_check check ("units" is null or "units" >= 1),
  "unit_price" bigint constraint bsb_rentals_unit_price_check check ("unit_price" is null or "unit_price" >= 0),
  "currency" char(3) constraint bsb_rentals_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$'),
  -- The usage included over the whole rental.
  "included_usage" numeric,
  "usage_unit" text,
  "overage_price" bigint not null default 0 constraint bsb_rentals_overage_price_check check ("overage_price" >= 0),
  "late_price" bigint not null default 0 constraint bsb_rentals_late_price_check check ("late_price" >= 0),
  "grace_minutes" integer not null default 0 constraint bsb_rentals_grace_minutes_check check ("grace_minutes" >= 0),
  "fuel_price" bigint not null default 0 constraint bsb_rentals_fuel_price_check check ("fuel_price" >= 0),
  "deposit" bigint not null default 0 constraint bsb_rentals_deposit_check check ("deposit" >= 0),
  "billing_interval" text not null default 'on_close' constraint bsb_rentals_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month')),
  -- The day billing periods count from, such as the 1st of the month; null
  -- counts from the start day.
  "billing_anchor" date,
  -- The end of the last period billed: the next run starts there.
  "billed_until" timestamptz,
  "checked_out_at" timestamptz,
  -- The meter (odometer, hour meter) and fuel or charge level, 0 to 100.
  "out_meter" numeric,
  "out_fuel" smallint constraint bsb_rentals_out_fuel_check check ("out_fuel" is null or "out_fuel" >= 0 and "out_fuel" <= 100),
  "out_notes" text constraint bsb_rentals_out_notes_check check ("out_notes" is null or length("out_notes") <= 4000),
  "returned_at" timestamptz,
  "in_meter" numeric,
  "in_fuel" smallint constraint bsb_rentals_in_fuel_check check ("in_fuel" is null or "in_fuel" >= 0 and "in_fuel" <= 100),
  "in_notes" text constraint bsb_rentals_in_notes_check check ("in_notes" is null or length("in_notes") <= 4000),
  "closed_at" timestamptz,
  "cancelled_at" timestamptz,
  "cancel_reason" text constraint bsb_rentals_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_rentals_check check ("ends_at" > "starts_at"),
  constraint bsb_rentals_check1 check ("kind" = 'rental' or "billing_interval" = 'on_close'),
  constraint bsb_rentals_check2 check ("blocked_until" >= "ends_at"),
  constraint bsb_rentals_check3 check ("kind" = 'block' or ("party_type" is not null and "party_id" is not null
    and "unit" is not null and "units" is not null and "unit_price" is not null and "currency" is not null))
);
create index "rentals_tenant_idx" on "better_supabase"."rentals" ("tenant_id", "status", "starts_at" desc);
create index "rentals_asset_idx" on "better_supabase"."rentals" ("asset_id", "starts_at");
create index "rentals_party_idx" on "better_supabase"."rentals" ("tenant_id", "party_type", "party_id");
create index "rentals_rate_idx" on "better_supabase"."rentals" ("rate_id") where "rate_id" is not null;
create index "rentals_billing_idx" on "better_supabase"."rentals" ("tenant_id", "billed_until")
  where "billing_interval" <> 'on_close' and "status" in ('checked_out', 'returned');
alter table "better_supabase"."rentals" enable row level security;
revoke all on "better_supabase"."rentals" from public, anon, authenticated;
grant select on "better_supabase"."rentals" to authenticated;
grant all on "better_supabase"."rentals" to service_role;
create policy bsb_rentals_read on "better_supabase"."rentals"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- What a rental charges: the base rent, extras, and the late, usage, fuel and
-- damage charges of the return. Lines post on the ledger when it closes.
create table "better_supabase"."rental_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rental_id" uuid not null references "better_supabase"."rentals" ("id") on delete cascade,
  "kind" text not null constraint bsb_rental_lines_kind_check check ("kind" in ('base', 'extra', 'late', 'usage', 'fuel', 'damage', 'cleaning', 'fee', 'discount')),
  "description" text not null constraint bsb_rental_lines_description_check check (length("description") >= 1 and length("description") <= 500),
  "quantity" numeric not null default 1 constraint bsb_rental_lines_quantity_check check ("quantity" > 0),
  "unit_price" bigint not null,
  "amount" bigint not null,
  "currency" char(3) not null,
  -- The ledger transaction the line posted in; null until the rental closes.
  "transaction_id" uuid,
  -- The invoice the line went on, for a rental billed every period.
  "invoice_id" uuid,
  "created_by" uuid,
  -- clock_timestamp, so the lines of one transaction keep their order.
  "created_at" timestamptz not null default clock_timestamp(),
  constraint bsb_rental_lines_check check (("kind" = 'discount') = ("amount" < 0) or "amount" = 0)
);
create index "rental_lines_created_idx" on "better_supabase"."rental_lines" ("rental_id", "created_at");
create index "rental_lines_tenant_idx" on "better_supabase"."rental_lines" ("tenant_id", "kind");
create index "rental_lines_transaction_idx" on "better_supabase"."rental_lines" ("transaction_id") where "transaction_id" is not null;
alter table "better_supabase"."rental_lines" enable row level security;
revoke all on "better_supabase"."rental_lines" from public, anon, authenticated;
grant select on "better_supabase"."rental_lines" to authenticated;
grant all on "better_supabase"."rental_lines" to service_role;
create policy bsb_rental_lines_read on "better_supabase"."rental_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- The periods a rental billed every day, week or month has invoiced, one row
-- each: a period bills once, and the rental's billed_until is the end of the
-- last one.
create table "better_supabase"."rental_periods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rental_id" uuid not null references "better_supabase"."rentals" ("id") on delete cascade,
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  -- The days the rental held the asset in the period, and the period's days.
  "days" integer not null constraint bsb_rental_periods_days_check check ("days" >= 0),
  "nominal_days" integer not null constraint bsb_rental_periods_nominal_days_check check ("nominal_days" >= 1),
  "amount" bigint not null constraint bsb_rental_periods_amount_check check ("amount" >= 0),
  "currency" char(3) not null,
  -- The draft invoice the period went on; null when it charged nothing.
  "invoice_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_rental_periods_check check ("ends_at" > "starts_at"),
  unique ("rental_id", "starts_at")
);
create index "rental_periods_tenant_idx" on "better_supabase"."rental_periods" ("tenant_id", "starts_at" desc);
create index "rental_periods_invoice_idx" on "better_supabase"."rental_periods" ("invoice_id") where "invoice_id" is not null;
alter table "better_supabase"."rental_periods" enable row level security;
revoke all on "better_supabase"."rental_periods" from public, anon, authenticated;
grant select on "better_supabase"."rental_periods" to authenticated;
grant all on "better_supabase"."rental_periods" to service_role;
create policy bsb_rental_periods_read on "better_supabase"."rental_periods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- Creates or updates a rate. item: { id (to update), assetId or assetKind
-- (a rate for one asset, or for every asset of a kind), name, unit (hour,
-- day, night, week, month), price, currency, minUnits, seasonFrom, seasonTo,
-- includedUsage, usageUnit, overagePrice, latePrice, graceMinutes, fuelPrice,
-- deposit, turnoverMinutes, active }. Money is minor units.
create or replace function "better_supabase"."save_rental_rate"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(save_rental_rate.item, '{}'::jsonb);
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
  v_asset uuid := nullif(v_item ->> 'assetId', '')::uuid;
  v_row "better_supabase"."rental_rates"%rowtype;
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_rental_rate.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if v_item ->> 'billingInterval' is not null and v_item ->> 'billingInterval' <> 'on_close' then
    raise exception 'billing every period needs the invoices block' using errcode = '22023', hint = 'RENTAL_BILLING_UNSUPPORTED';
  end if;
  if v_asset is not null and not exists (
    select 1 from "better_supabase"."assets" a where a."id" = v_asset and a."tenant_id" = save_rental_rate.tenant
  ) then
    raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_id is null then
    if v_asset is null and nullif(v_item ->> 'assetKind', '') is null then
      raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
    end if;
    insert into "better_supabase"."rental_rates" ("tenant_id", "asset_id", "asset_kind", "name", "unit", "price", "currency")
    values (save_rental_rate.tenant, v_asset, nullif(v_item ->> 'assetKind', ''),
      coalesce(nullif(trim(v_item ->> 'name'), ''), initcap(coalesce(v_item ->> 'unit', 'day')) || ' rate'),
      coalesce(v_item ->> 'unit', 'day'), (v_item ->> 'price')::bigint, v_item ->> 'currency')
    returning * into v_row;
    v_created := true;
  else
    select * into v_row from "better_supabase"."rental_rates" x where x."id" = v_id and x."tenant_id" = save_rental_rate.tenant for update;
    if not found then
      raise exception 'no such rental rate' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
    end if;
  end if;
  update "better_supabase"."rental_rates" x set
      "asset_id" = case when v_item ? 'assetId' then v_asset else x."asset_id" end,
      "asset_kind" = case when v_item ? 'assetKind' then nullif(v_item ->> 'assetKind', '') else x."asset_kind" end,
      "name" = coalesce(nullif(trim(v_item ->> 'name'), ''), x."name"),
      "unit" = coalesce(v_item ->> 'unit', x."unit"),
      "price" = coalesce((v_item ->> 'price')::bigint, x."price"),
      "currency" = coalesce(v_item ->> 'currency', x."currency"),
      "min_units" = coalesce((v_item ->> 'minUnits')::integer, x."min_units"),
      "season_from" = case when v_item ? 'seasonFrom' then (v_item ->> 'seasonFrom')::date else x."season_from" end,
      "season_to" = case when v_item ? 'seasonTo' then (v_item ->> 'seasonTo')::date else x."season_to" end,
      "included_usage" = case when v_item ? 'includedUsage' then (v_item ->> 'includedUsage')::numeric else x."included_usage" end,
      "usage_unit" = case when v_item ? 'usageUnit' then nullif(v_item ->> 'usageUnit', '') else x."usage_unit" end,
      "overage_price" = coalesce((v_item ->> 'overagePrice')::bigint, x."overage_price"),
      "late_price" = coalesce((v_item ->> 'latePrice')::bigint, x."late_price"),
      "grace_minutes" = coalesce((v_item ->> 'graceMinutes')::integer, x."grace_minutes"),
      "fuel_price" = coalesce((v_item ->> 'fuelPrice')::bigint, x."fuel_price"),
      "deposit" = coalesce((v_item ->> 'deposit')::bigint, x."deposit"),
      "turnover_minutes" = coalesce((v_item ->> 'turnoverMinutes')::integer, x."turnover_minutes"),
      "billing_interval" = coalesce(v_item ->> 'billingInterval', x."billing_interval"),
      "active" = coalesce((v_item ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_row."asset_id" is null and v_row."asset_kind" is null then
    raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind",
      'name', v_row."name", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'minUnits', v_row."min_units",
      'seasonFrom', v_row."season_from", 'seasonTo', v_row."season_to", 'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit",
      'overagePrice', v_row."overage_price"::text, 'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes",
      'fuelPrice', v_row."fuel_price"::text, 'deposit', v_row."deposit"::text, 'turnoverMinutes', v_row."turnover_minutes",
      'billingInterval', v_row."billing_interval", 'active', v_row."active", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation or not_null_violation then
    raise exception 'a rate needs a unit of hour, day, night, week or month, a price of zero or more, a currency code and valid dates and amounts' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."save_rental_rate"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."save_rental_rate"(uuid, jsonb) to authenticated, service_role;

-- The organization's rates: those of one asset and of its kind when asset_id
-- is given, active ones only unless include_inactive.
create or replace function "better_supabase"."list_rental_rates"(tenant uuid, asset_id uuid default null, include_inactive boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rental_rates.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_rental_rates.asset_id is not null then
    select a."kind" into v_kind from "better_supabase"."assets" a
      where a."id" = list_rental_rates.asset_id and a."tenant_id" = list_rental_rates.tenant;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'assetKind', x."asset_kind",
      'name', x."name", 'unit', x."unit", 'price', x."price"::text, 'currency', x."currency", 'minUnits', x."min_units",
      'seasonFrom', x."season_from", 'seasonTo', x."season_to", 'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit",
      'overagePrice', x."overage_price"::text, 'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes",
      'fuelPrice', x."fuel_price"::text, 'deposit', x."deposit"::text, 'turnoverMinutes', x."turnover_minutes",
      'billingInterval', x."billing_interval", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."asset_kind" nulls first, x."unit", x."price"), '[]'::jsonb)
    from "better_supabase"."rental_rates" x
    where x."tenant_id" = list_rental_rates.tenant
      and (coalesce(list_rental_rates.include_inactive, false) or x."active")
      and (list_rental_rates.asset_id is null or x."asset_id" = list_rental_rates.asset_id
        or (x."asset_id" is null and x."asset_kind" = v_kind))
  );
end;
$$;
revoke execute on function "better_supabase"."list_rental_rates"(uuid, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_rental_rates"(uuid, uuid, boolean) to authenticated, service_role;

-- Prices renting an asset from starts_at to ends_at without checking the
-- caller: the given rate, or else the active rate whose season holds the
-- start day in the block's time zone: the asset's own before its kind's, a seasonal rate before one
-- for the whole year, then the cheapest. Modules call it; it isn't granted
-- to anyone.
create or replace function "better_supabase"."rental_price"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_rate "better_supabase"."rental_rates"%rowtype;
  v_units integer;
begin
  select a."kind" into v_kind from "better_supabase"."assets" a
    where a."id" = rental_price.asset_id and a."tenant_id" = rental_price.tenant;
  select q.* into v_rate
  from "better_supabase"."rental_rates" q
  where q."tenant_id" = rental_price.tenant and q."active"
    and (q."asset_id" = rental_price.asset_id or (q."asset_id" is null and q."asset_kind" = v_kind))
    and (rental_price.rate_id is null or q."id" = rental_price.rate_id)
    and (rental_price.rate_id is not null or (
      (q."season_from" is null or q."season_from" <= (rental_price.starts_at at time zone 'UTC')::date)
      and (q."season_to" is null or q."season_to" >= (rental_price.starts_at at time zone 'UTC')::date)))
  order by (q."asset_id" is null), (q."season_from" is null and q."season_to" is null),
    greatest((case q."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, q."min_units") * q."price",
    q."id"
  limit 1;
  if not found then
    return null;
  end if;
  v_units := greatest((case v_rate."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, v_rate."min_units");
  return jsonb_build_object('rateId', v_rate."id", 'rateName', v_rate."name", 'unit', v_rate."unit", 'units', v_units,
    'unitPrice', v_rate."price"::text, 'amount', (v_units * v_rate."price")::text, 'currency', v_rate."currency",
    'includedUsage', (v_rate."included_usage" * v_units)::text, 'usageUnit', v_rate."usage_unit",
    'overagePrice', v_rate."overage_price"::text, 'latePrice', v_rate."late_price"::text, 'graceMinutes', v_rate."grace_minutes",
    'fuelPrice', v_rate."fuel_price"::text, 'deposit', v_rate."deposit"::text, 'turnoverMinutes', v_rate."turnover_minutes",
    'billingInterval', v_rate."billing_interval");
end;
$$;
revoke execute on function "better_supabase"."rental_price"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;

-- The price of renting an asset for a period, as rental_price picks it, and
-- whether the asset is free then.
create or replace function "better_supabase"."quote_rental"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_quote jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_rental.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if quote_rental.starts_at is null or quote_rental.ends_at is null or quote_rental.ends_at <= quote_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(quote_rental.tenant, quote_rental.asset_id, quote_rental.starts_at, quote_rental.ends_at, quote_rental.rate_id);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  return v_quote || jsonb_build_object('available', not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = quote_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(quote_rental.starts_at, quote_rental.ends_at + make_interval(mins => (v_quote ->> 'turnoverMinutes')::integer), '[)')));
end;
$$;
revoke execute on function "better_supabase"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) to authenticated, service_role;

-- The assets (of one kind, or any) that are not retired and that no rental
-- or block holds from starts_at to ends_at, by name.
create or replace function "better_supabase"."list_available_rental_assets"(tenant uuid, kind text, starts_at timestamptz, ends_at timestamptz, page_size integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_available_rental_assets.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_available_rental_assets.starts_at is null or list_available_rental_assets.ends_at is null
    or list_available_rental_assets.ends_at <= list_available_rental_assets.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'name', q."name", 'kind', q."kind") order by q."name"), '[]'::jsonb)
    from (
      select a.* from "better_supabase"."assets" a
      where a."tenant_id" = list_available_rental_assets.tenant
        and a."retired_at" is null and a."status" in ('active', 'maintenance')
        and (list_available_rental_assets.kind is null or a."kind" = list_available_rental_assets.kind)
        and not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = a."id" and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(list_available_rental_assets.starts_at, list_available_rental_assets.ends_at, '[)'))
      order by a."name"
      limit least(greatest(coalesce(list_available_rental_assets.page_size, 100), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) to authenticated, service_role;

-- Rents an asset to a party (a registered subject) from starts_at to ends_at.
-- options: { rateId, unitPrice (overrides the rate's price), deposit,
-- turnoverMinutes, title, metadata, quote (true: a quote that holds nothing
-- until confirm_rental) }. A reservation fails with RENTAL_OVERLAP while
-- another rental or block holds the asset. fields: the extra columns to set.

create or replace function "better_supabase"."create_rental"(tenant uuid, asset_id uuid, party_type text, party_id text, starts_at timestamptz, ends_at timestamptz, options jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(create_rental.options, '{}'::jsonb);
  v_quote jsonb;
  v_asset text;
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_turnover integer;
  v_price bigint;
  v_billing text;
  v_anchor date;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_rental.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  select a."name" into v_asset from "better_supabase"."assets" a
    where a."id" = create_rental.asset_id and a."tenant_id" = create_rental.tenant and a."retired_at" is null;
  if not found then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if create_rental.party_type is null or create_rental.party_id is null
    or not false then
    raise exception 'the renter is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_PARTY_INVALID';
  end if;
  if create_rental.starts_at is null or create_rental.ends_at is null or create_rental.ends_at <= create_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(create_rental.tenant, create_rental.asset_id, create_rental.starts_at, create_rental.ends_at, nullif(v_options ->> 'rateId', '')::uuid);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  v_price := coalesce((v_options ->> 'unitPrice')::bigint, (v_quote ->> 'unitPrice')::bigint);
  v_turnover := coalesce((v_options ->> 'turnoverMinutes')::integer, (v_quote ->> 'turnoverMinutes')::integer);
  if v_price < 0 or v_turnover < 0 or coalesce((v_options ->> 'deposit')::bigint, 0) < 0 then
    raise exception 'prices, deposits and turnover are zero or more' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  v_billing := coalesce(nullif(v_options ->> 'billingInterval', ''), v_quote ->> 'billingInterval', 'on_close');
  if v_billing is not null and v_billing <> 'on_close' then
    raise exception 'billing every period needs the invoices block' using errcode = '22023', hint = 'RENTAL_BILLING_UNSUPPORTED';
  end if;
  begin
    v_anchor := nullif(v_options ->> 'billingAnchor', '')::date;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'billingAnchor is a date' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end;
  if v_anchor is not null and (v_billing = 'on_close' or v_anchor > (create_rental.starts_at at time zone 'UTC')::date) then
    raise exception 'billingAnchor is a day on or before the start of a rental billed every period' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || create_rental.asset_id::text, 0));
  if not coalesce((v_options ->> 'quote')::boolean, false) and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = create_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(create_rental.starts_at, create_rental.ends_at + make_interval(mins => v_turnover), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("tenant_id", "asset_id", "kind", "party_type", "party_id", "title", "status",
    "starts_at", "ends_at", "turnover_minutes", "blocked_until", "rate_id", "unit", "units", "unit_price",
    "currency", "included_usage", "usage_unit", "overage_price", "late_price", "grace_minutes", "fuel_price",
    "deposit", "billing_interval", "billing_anchor", "metadata", "created_by")
  values (create_rental.tenant, create_rental.asset_id, 'rental', create_rental.party_type, create_rental.party_id,
    coalesce(nullif(trim(v_options ->> 'title'), ''), left(v_asset, 190) || ' rental'),
    case when coalesce((v_options ->> 'quote')::boolean, false) then 'quote' else 'reserved' end,
    create_rental.starts_at, create_rental.ends_at, v_turnover, create_rental.ends_at + make_interval(mins => v_turnover),
    (v_quote ->> 'rateId')::uuid, v_quote ->> 'unit', (v_quote ->> 'units')::integer, v_price, v_quote ->> 'currency',
    (v_quote ->> 'includedUsage')::numeric, v_quote ->> 'usageUnit', (v_quote ->> 'overagePrice')::bigint, (v_quote ->> 'latePrice')::bigint,
    (v_quote ->> 'graceMinutes')::integer, (v_quote ->> 'fuelPrice')::bigint,
    coalesce((v_options ->> 'deposit')::bigint, (v_quote ->> 'deposit')::bigint), v_billing, v_anchor,
    coalesce(v_options -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_row;
  null;
  insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'base', (v_quote ->> 'rateName'), v_row."units", v_row."unit_price", v_row."units" * v_row."unit_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "better_supabase"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- Keeps an asset off rent from starts_at to ends_at, for maintenance, a
-- repair or an owner's stay. Fails with RENTAL_OVERLAP while a rental holds it.
create or replace function "better_supabase"."block_rental_asset"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', block_rental_asset.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."assets" a where a."id" = block_rental_asset.asset_id and a."tenant_id" = block_rental_asset.tenant) then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if block_rental_asset.starts_at is null or block_rental_asset.ends_at is null or block_rental_asset.ends_at <= block_rental_asset.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || block_rental_asset.asset_id::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = block_rental_asset.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(block_rental_asset.starts_at, block_rental_asset.ends_at, '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("tenant_id", "asset_id", "kind", "title", "status", "starts_at", "ends_at", "blocked_until", "created_by")
  values (block_rental_asset.tenant, block_rental_asset.asset_id, 'block', coalesce(left(nullif(trim(block_rental_asset.reason), ''), 200), 'Blocked'),
    'reserved', block_rental_asset.starts_at, block_rental_asset.ends_at, block_rental_asset.ends_at, auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) to authenticated, service_role;

-- Turns a quote into a reservation that holds the asset.
-- @bsb-human-only
create or replace function "better_supabase"."confirm_rental"(rental_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = confirm_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" <> 'quote' then
    raise exception 'only a quote can be confirmed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", v_row."blocked_until", '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  update "better_supabase"."rentals" x set "status" = 'reserved', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."confirm_rental"(uuid) from public, anon;
grant execute on function "better_supabase"."confirm_rental"(uuid) to authenticated, service_role;

-- Moves the end of a quote, reservation, rental on the road or block. The
-- base charge is priced again at the rental's unit and price, and the usage
-- allowance grows with it. Fails with RENTAL_OVERLAP when the new period
-- runs into another rental or block.
create or replace function "better_supabase"."extend_rental"(rental_id uuid, ends_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_units integer;
  v_per numeric;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = extend_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved', 'checked_out') then
    raise exception 'only a quote, a reservation or a rental on the road can be extended' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if extend_rental.ends_at is null or extend_rental.ends_at <= v_row."starts_at" then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  if extend_rental.ends_at < v_row."billed_until" then
    raise exception 'a rental can''t end before the periods it has billed' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if v_row."status" <> 'quote' and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", extend_rental.ends_at + make_interval(mins => v_row."turnover_minutes"), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  if v_row."kind" = 'rental' then
    v_per := v_row."included_usage" / v_row."units";
    v_units := greatest((case v_row."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (extend_rental.ends_at - v_row."starts_at")) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer + (case when (v_row."starts_at" at time zone 'UTC') + make_interval(months => (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer) < (extend_rental.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0)) end)::integer,
      coalesce((select q."min_units" from "better_supabase"."rental_rates" q where q."id" = v_row."rate_id"), 1));
    update "better_supabase"."rental_lines" y set "quantity" = v_units, "amount" = v_units * y."unit_price"
      where y."rental_id" = v_row."id" and y."kind" = 'base' and y."transaction_id" is null;
  end if;
  update "better_supabase"."rentals" x set "ends_at" = extend_rental.ends_at,
      "blocked_until" = extend_rental.ends_at + make_interval(mins => x."turnover_minutes"),
      "units" = coalesce(v_units, x."units"),
      "included_usage" = case when v_per is null then x."included_usage" else v_per * v_units end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."extend_rental"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."extend_rental"(uuid, timestamptz) to authenticated, service_role;

-- Hands a reserved asset to the renter. handover: { at (default now), meter,
-- fuel (0 to 100), notes }. A meter reading in the rate's usage unit is also
-- stored on the asset. The deposit is received on the rental's deposit
-- account and stays there until the rental closes.
create or replace function "better_supabase"."check_out_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_handover jsonb := coalesce(check_out_rental.handover, '{}'::jsonb);
  v_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_out_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'reserved' then
    raise exception 'only a reserved rental can be checked out' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_out"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    update "better_supabase"."rentals" x set "status" = 'checked_out', "checked_out_at" = v_at,
        "out_meter" = (v_handover ->> 'meter')::numeric, "out_fuel" = (v_handover ->> 'fuel')::smallint,
        "out_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."out_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."out_meter", v_at, 'rental check-out');
  end if;
  if v_row."deposit" > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', v_row."deposit"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_row."deposit"))),
        'rentals', v_row."id"::text, 'Deposit received', 'rentals.deposit:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit', memo_params => '{}'::jsonb);
  end if;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_out"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."check_out_rental"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."check_out_rental"(uuid, jsonb) to authenticated, service_role;

-- Takes the asset back. handover: { at (default now), meter, fuel, notes,
-- damages: [{ description, amount }] }. It adds a late charge per started
-- hour past ends_at and the grace minutes, a usage charge past the included
-- usage, a fuel charge per point below the level it left with, and a line
-- per damage. The rental then waits for close_rental.
create or replace function "better_supabase"."check_in_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_handover jsonb := coalesce(check_in_rental.handover, '{}'::jsonb);
  v_at timestamptz;
  v_hours integer;
  v_over numeric;
  v_damage jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_in_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'checked_out' then
    raise exception 'only a rental on the road can be checked in' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_in"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    if v_at < v_row."checked_out_at" then
      raise exception 'a return comes after the check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    update "better_supabase"."rentals" x set "status" = 'returned', "returned_at" = v_at,
        "in_meter" = (v_handover ->> 'meter')::numeric, "in_fuel" = (v_handover ->> 'fuel')::smallint,
        "in_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."in_meter" is not null and v_row."out_meter" is not null and v_row."in_meter" < v_row."out_meter" then
    raise exception 'the meter reads less than at check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end if;
  if v_row."in_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."in_meter", v_at, 'rental check-in');
  end if;
  if v_row."late_price" > 0 and v_at > v_row."ends_at" + make_interval(mins => v_row."grace_minutes") then
    v_hours := ceil(extract(epoch from (v_at - v_row."ends_at")) / 3600.0)::integer;
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'late', 'Late return: ' || v_hours || ' h', v_hours, v_row."late_price", v_hours * v_row."late_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  v_over := v_row."in_meter" - v_row."out_meter" - coalesce(v_row."included_usage", 0);
  if v_row."overage_price" > 0 and v_row."included_usage" is not null and v_over > 0 then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'usage', 'Usage past the allowance: ' || v_over || ' ' || coalesce(v_row."usage_unit", ''), v_over, v_row."overage_price", round(v_over * v_row."overage_price")::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  if v_row."fuel_price" > 0 and v_row."in_fuel" < v_row."out_fuel" then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fuel', 'Refuel: ' || (v_row."out_fuel" - v_row."in_fuel") || ' points', v_row."out_fuel" - v_row."in_fuel", v_row."fuel_price", (v_row."out_fuel" - v_row."in_fuel") * v_row."fuel_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  for v_damage in select * from jsonb_array_elements(case when jsonb_typeof(v_handover -> 'damages') = 'array' then v_handover -> 'damages' else '[]'::jsonb end) loop
    if nullif(trim(v_damage ->> 'description'), '') is null or coalesce((v_damage ->> 'amount')::bigint, -1) < 0 then
      raise exception 'a damage has a description and an amount of zero or more' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'damage', left(trim(v_damage ->> 'description'), 500), 1, (v_damage ->> 'amount')::bigint, (v_damage ->> 'amount')::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end loop;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_in"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."check_in_rental"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."check_in_rental"(uuid, jsonb) to authenticated, service_role;

-- Adds a charge to an open rental: kind is extra (a child seat, a trailer,
-- linen), cleaning, damage, fee or discount. unit_price is minor units; a
-- discount takes a positive price and subtracts it.
create or replace function "better_supabase"."add_rental_line"(rental_id uuid, kind text, description text, quantity numeric default 1, unit_price bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_quantity numeric := coalesce(add_rental_line.quantity, 1);
  v_price bigint := coalesce(add_rental_line.unit_price, 0);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = add_rental_line.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" in ('closed', 'cancelled') then
    raise exception 'a closed or cancelled rental takes no more charges' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if add_rental_line.kind is null or add_rental_line.kind not in ('extra', 'cleaning', 'damage', 'fee', 'discount') then
    raise exception 'a charge is an extra, cleaning, damage, fee or discount' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if nullif(trim(add_rental_line.description), '') is null or v_quantity <= 0 or v_price < 0 then
    raise exception 'a charge has a description, a quantity above zero and a price of zero or more' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if add_rental_line.kind = 'discount' then
    v_price := -v_price;
  end if;
  insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", add_rental_line.kind, left(trim(add_rental_line.description), 500), v_quantity, v_price, round(v_quantity * v_price)::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  return jsonb_build_object('id', v_line."id", 'organizationId', v_line."tenant_id", 'rentalId', v_line."rental_id", 'kind', v_line."kind",
      'description', v_line."description", 'quantity', v_line."quantity"::text, 'unitPrice', v_line."unit_price"::text,
      'amount', v_line."amount"::text, 'currency', v_line."currency", 'transactionId', v_line."transaction_id", 'invoiceId', v_line."invoice_id",
      'createdBy', v_line."created_by", 'createdAt', v_line."created_at");
end;
$$;
revoke execute on function "better_supabase"."add_rental_line"(uuid, text, text, numeric, bigint) from public, anon;
grant execute on function "better_supabase"."add_rental_line"(uuid, text, text, numeric, bigint) to authenticated, service_role;

-- Closes a returned rental: the charges not yet posted move to the renter's
-- receivable against rental income in one transaction, the deposit pays what
-- it can of the balance when apply_deposit, and the rest of the deposit goes
-- back to the renter.
-- @bsb-human-only
create or replace function "better_supabase"."close_rental"(rental_id uuid, apply_deposit boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_total bigint;
  v_tx uuid;
  v_held bigint;
  v_apply bigint := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = close_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'returned' then
    raise exception 'only a returned rental can be closed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0) into v_total from "better_supabase"."rental_lines" y
    where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  if v_total < 0 then
    raise exception 'the discounts are more than the charges' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if v_total > 0 then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_total),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_total))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.charge:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  end if;
  v_held := (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0));
  if v_held > 0 then
    if coalesce(close_rental.apply_deposit, true) then
      v_apply := least(v_held, greatest(coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0), 0));
    end if;
    if v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_applied',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_apply))),
        'rentals', v_row."id"::text, 'Deposit applied', 'rentals.deposit_applied:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_applied', memo_params => '{}'::jsonb);
    end if;
    if v_held - v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_refund',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_held - v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_held - v_apply))),
        'rentals', v_row."id"::text, 'Deposit refunded', 'rentals.deposit_refund:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_refund', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."rentals" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_rental"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."close_rental"(uuid, boolean) to authenticated, service_role;

-- Cancels a quote, reservation or block, which frees the asset. A fee (minor
-- units) is charged to the renter's receivable at once.
create or replace function "better_supabase"."cancel_rental"(rental_id uuid, reason text default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_fee bigint := coalesce(cancel_rental.fee, 0);
  v_tx uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = cancel_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved') then
    raise exception 'only a quote, a reservation or a block can be cancelled' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_fee < 0 or (v_fee > 0 and v_row."kind" = 'block') then
    raise exception 'a cancellation fee is zero or more, and a block has none' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  if v_fee > 0 then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fee', 'Cancellation fee', 1, v_fee, v_fee, v_row."currency", auth.uid())
    returning * into v_line;
    null;
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_fee))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.cancellation:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."id" = v_line."id";
  end if;
  update "better_supabase"."rentals" x set "status" = 'cancelled', "cancelled_at" = now(),
      "cancel_reason" = nullif(trim(cancel_rental.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_rental"(uuid, text, bigint) from public, anon;
grant execute on function "better_supabase"."cancel_rental"(uuid, text, bigint) to authenticated, service_role;

-- Records a payment from the renter against the rental's receivable. With a
-- reference a second call returns the first payment.
create or replace function "better_supabase"."record_rental_payment"(rental_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = record_rental_payment.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if record_rental_payment.amount is null or record_rental_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'RENTAL_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_rental_payment.reference), '') is not null
    then 'rentals.payment:' || v_row."id"::text || ':' || trim(record_rental_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', record_rental_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -record_rental_payment.amount)),
      'rentals', v_row."id"::text, 'Rental payment', v_key, record_rental_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('rentalId', v_row."id", 'reference', nullif(trim(record_rental_payment.reference), ''))),
      memo_key => 'rental.payment', memo_params => '{}'::jsonb);
    null;
  end if;
  return jsonb_build_object('transactionId', v_tx, 'rentalId', v_row."id", 'amount', record_rental_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "better_supabase"."record_rental_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."record_rental_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

create or replace function "better_supabase"."get_rental"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = get_rental.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_rental"(uuid) from public, anon;
grant execute on function "better_supabase"."get_rental"(uuid) to authenticated, service_role;

-- Rentals and blocks, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), from and to (the ones that
-- hold the asset in that window, for a calendar), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_rentals"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rentals.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_from timestamptz;
  v_to timestamptz;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rentals.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  begin
    v_from := (v_filters ->> 'from')::timestamptz;
    v_to := (v_filters ->> 'to')::timestamptz;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'from and to are timestamps' using errcode = '22023', hint = 'RENTAL_INVALID';
  end;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind', 'assetId') then
      raise exception 'facet is one of status, kind, assetId' using errcode = '22023', hint = 'RENTAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text when 'assetId' then (x."asset_id")::text end) as v
      from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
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
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsAt', 'createdAt') then
    raise exception 'sort is one of startsAt, createdAt' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_rentals"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_rentals"(uuid, jsonb) to authenticated, service_role;

-- A rental's charges, oldest first.
create or replace function "better_supabase"."list_rental_lines"(rental_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_lines.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'rentalId', y."rental_id", 'kind', y."kind",
      'description', y."description", 'quantity', y."quantity"::text, 'unitPrice', y."unit_price"::text,
      'amount', y."amount"::text, 'currency', y."currency", 'transactionId', y."transaction_id", 'invoiceId', y."invoice_id",
      'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb)
    from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id");
end; $$;
revoke execute on function "better_supabase"."list_rental_lines"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_lines"(uuid) to authenticated, service_role;

-- The periods a rental billed every day, week or month has invoiced, oldest
-- first.
create or replace function "better_supabase"."list_rental_periods"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_periods.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'organizationId', p."tenant_id", 'rentalId', p."rental_id",
      'periodStart', p."starts_at", 'periodEnd', p."ends_at", 'days', p."days", 'nominalDays', p."nominal_days",
      'amount', p."amount"::text, 'currency', p."currency", 'invoiceId', p."invoice_id",
      'createdBy', p."created_by", 'createdAt', p."created_at") order by p."starts_at"), '[]'::jsonb)
    from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_rental_periods"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_periods"(uuid) to authenticated, service_role;

-- Without the invoices block no rental bills every period, so a run invoices
-- nothing.
create or replace function "better_supabase"."run_rental_billing"(tenant uuid, as_of date default null, pro_forma boolean default false, only_rental uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_billing.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  return jsonb_build_object('proForma', coalesce(run_rental_billing.pro_forma, false),
    'asOf', coalesce(run_rental_billing.as_of, current_date), 'invoices', '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) to authenticated, service_role;

-- Catalog extras attachable to a rental with per_rental, per_unit or per_person_per_unit rules (R2).
create table "better_supabase"."rental_extras" (
  id uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  variant_id uuid not null,
  rule text not null default 'per_rental' constraint bsb_rental_extras_rule_check check (rule in ('per_rental', 'per_unit', 'per_person_per_unit')),
  unit_price bigint not null default 0,
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table "better_supabase"."rental_extras" enable row level security;
grant select, delete on "better_supabase"."rental_extras" to service_role;
create index bsb_rental_extras_tenant_idx on "better_supabase"."rental_extras" ("tenant_id");

-- Structured handover records (out or in) serving as attachment subjects for photos (R4).
create table "better_supabase"."rental_handovers" (
  id uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  rental_id uuid not null,
  direction text not null constraint bsb_rental_handovers_direction_check check (direction in ('out', 'in')),
  meter numeric,
  fuel smallint,
  notes text,
  recorded_at timestamptz not null default now()
);
alter table "better_supabase"."rental_handovers" enable row level security;
grant select, delete on "better_supabase"."rental_handovers" to service_role;
create index bsb_rental_handovers_tenant_idx on "better_supabase"."rental_handovers" ("tenant_id");
create index bsb_rental_handovers_idx on "better_supabase"."rental_handovers" (rental_id, recorded_at);

-- Due event stamp columns so each reminder fires once (R8).
alter table "better_supabase"."rentals" add column pickup_reminded_at timestamptz;
alter table "better_supabase"."rentals" add column return_reminded_at timestamptz;
alter table "better_supabase"."rentals" add column overdue_emitted_at timestamptz;

-- Public availability read: returns availability and base rate, never the holder (R7).
create or replace function "better_supabase"."public_rental_availability"(
  tenant uuid,
  asset_id uuid default null,
  starts_at timestamptz default null,
  ends_at timestamptz default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'available', not exists (
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = public_rental_availability.tenant
        and (public_rental_availability.asset_id is null or x."asset_id" = public_rental_availability.asset_id)
        and x."status"::text in ('reserved', 'checked_out', 'option')
        and public_rental_availability.starts_at is not null
        and public_rental_availability.ends_at is not null
        and tstzrange(x."starts_at", x."ends_at", '[)') && tstzrange(public_rental_availability.starts_at, public_rental_availability.ends_at, '[)')
    )
  );
$$;
grant execute on function "better_supabase"."public_rental_availability"(uuid, uuid, timestamptz, timestamptz) to anon, authenticated, service_role;

-- Emits pickup reminder, return reminder and overdue events once per rental (R8).
create or replace function "better_supabase"."run_rental_due_events"(tenant uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if run_rental_due_events.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'running rental due events across tenants requires service_role' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_due_events.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to run rental due events' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
  end if;
  for v_row in
    update "better_supabase"."rentals" x
      set overdue_emitted_at = now()
      where x."status"::text = 'checked_out'
        and x."ends_at" < now()
        and x.overdue_emitted_at is null
        and (run_rental_due_events.tenant is null or x."tenant_id" = run_rental_due_events.tenant)
      returning x."id" as id, x."tenant_id" as tenant
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."run_rental_due_events"(uuid) from public, anon;
grant execute on function "better_supabase"."run_rental_due_events"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."rental_rates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_rates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_rates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_rates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rentals" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rentals" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rentals" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rentals" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rental_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rental_periods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_periods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_periods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_periods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."rental_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."rentals"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block-data rentals
-- @bsb-hash sha256:3980c7aba2e1b504b60c9c95b2dbccacaa923c07e1c3060f6a3c311cf342abd0
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rentals', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block rentals@2 managed
-- @bsb-hash sha256:ec7d6a5ef1fbf403ddeb57b9fa57237f9c703390cc5e96040ab3643c5575cd46
-- Rentals of assets (vehicles, equipment, short-stay units) by the hour, day, night, week or month: rates with seasons, minimum stays and usage allowances, quotes and reservations held against overlap with a turnover buffer, maintenance blocks, check-out and check-in with meter and fuel readings, extras, and late, usage, fuel and damage charges posted on the ledger with the deposit applied, or invoiced every day, week or month through the invoices block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Rentals: assets rented by the hour, day, night, week or month at rates with
-- seasons and minimum stays, held against overlap with a turnover buffer,
-- checked out and in with meter and fuel readings, and charged on the ledger
-- with extras, late returns, usage past the allowance, fuel and damage, or
-- invoiced every day, week or month through the invoices block.

-- A price for renting one asset, or any asset of a kind, per unit of time.
-- quote_rental picks the cheapest rate that covers the period.
create table "better_supabase"."rental_rates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid references "better_supabase"."assets" ("id") on delete cascade,
  "asset_kind" text constraint bsb_rental_rates_asset_kind_check check ("asset_kind" is null or length("asset_kind") >= 1 and length("asset_kind") <= 100),
  "name" text not null constraint bsb_rental_rates_name_check check (length("name") >= 1 and length("name") <= 200),
  "unit" text not null constraint bsb_rental_rates_unit_check check ("unit" in ('hour', 'day', 'night', 'week', 'month')),
  -- Minor units of currency per unit (ADR 0037).
  "price" bigint not null constraint bsb_rental_rates_price_check check ("price" >= 0),
  "currency" char(3) not null constraint bsb_rental_rates_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The fewest units a rental at this rate pays for: a minimum stay.
  "min_units" integer not null default 1 constraint bsb_rental_rates_min_units_check check ("min_units" >= 1),
  -- A season: the rate applies to rentals that start in it.
  "season_from" date,
  "season_to" date,
  -- Usage included per unit, such as 200 km a day or 8 engine hours a day.
  "included_usage" numeric constraint bsb_rental_rates_included_usage_check check ("included_usage" is null or "included_usage" >= 0),
  "usage_unit" text constraint bsb_rental_rates_usage_unit_check check ("usage_unit" is null or "usage_unit" ~ '^[a-z][a-z0-9_]{0,40}$'),
  -- Per usage unit past the included usage.
  "overage_price" bigint not null default 0 constraint bsb_rental_rates_overage_price_check check ("overage_price" >= 0),
  -- Per started hour returned late, after grace_minutes.
  "late_price" bigint not null default 0 constraint bsb_rental_rates_late_price_check check ("late_price" >= 0),
  "grace_minutes" integer not null default 0 constraint bsb_rental_rates_grace_minutes_check check ("grace_minutes" >= 0),
  -- Per percentage point of fuel or charge missing on return.
  "fuel_price" bigint not null default 0 constraint bsb_rental_rates_fuel_price_check check ("fuel_price" >= 0),
  "deposit" bigint not null default 0 constraint bsb_rental_rates_deposit_check check ("deposit" >= 0),
  -- Time the asset stays unavailable after a rental, for cleaning or transport.
  "turnover_minutes" integer not null default 0 constraint bsb_rental_rates_turnover_minutes_check check ("turnover_minutes" >= 0),
  -- How a rental at this rate bills: once when it closes, or every day, week
  -- or month through the invoices block.
  "billing_interval" text not null default 'on_close' constraint bsb_rental_rates_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month')),
  "active" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_rental_rates_check check ("season_to" is null or "season_from" is null or "season_to" >= "season_from")
);
create index "rental_rates_tenant_idx" on "better_supabase"."rental_rates" ("tenant_id", "asset_kind");
create index "rental_rates_asset_idx" on "better_supabase"."rental_rates" ("asset_id") where "asset_id" is not null;
alter table "better_supabase"."rental_rates" enable row level security;
revoke all on "better_supabase"."rental_rates" from public, anon, authenticated;
grant select on "better_supabase"."rental_rates" to authenticated;
grant all on "better_supabase"."rental_rates" to service_role;
create policy bsb_rental_rates_read on "better_supabase"."rental_rates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- A rental of an asset to a party for a period, or a block that keeps the
-- asset off rent (maintenance, an owner's stay). Prices are copied from the
-- rate when the rental is made, so a later rate change leaves it alone.
create table "better_supabase"."rentals" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid not null references "better_supabase"."assets" ("id") on delete restrict,
  "kind" text not null default 'rental' constraint bsb_rentals_kind_check check ("kind" in ('rental', 'block')),
  -- The renter: a registered subject such as a contact. Null on a block.
  "party_type" text,
  "party_id" text,
  "title" text not null constraint bsb_rentals_title_check check (length("title") >= 1 and length("title") <= 200),
  "status" text not null default 'reserved' constraint bsb_rentals_status_check check ("status" in ('quote', 'reserved', 'checked_out', 'returned', 'closed', 'cancelled')),
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  "turnover_minutes" integer not null default 0 constraint bsb_rentals_turnover_minutes_check check ("turnover_minutes" >= 0),
  -- ends_at plus the turnover: the asset is held until then.
  "blocked_until" timestamptz not null,
  "rate_id" uuid references "better_supabase"."rental_rates" ("id") on delete set null,
  "unit" text constraint bsb_rentals_unit_check check ("unit" is null or "unit" in ('hour', 'day', 'night', 'week', 'month')),
  "units" integer constraint bsb_rentals_units_check check ("units" is null or "units" >= 1),
  "unit_price" bigint constraint bsb_rentals_unit_price_check check ("unit_price" is null or "unit_price" >= 0),
  "currency" char(3) constraint bsb_rentals_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$'),
  -- The usage included over the whole rental.
  "included_usage" numeric,
  "usage_unit" text,
  "overage_price" bigint not null default 0 constraint bsb_rentals_overage_price_check check ("overage_price" >= 0),
  "late_price" bigint not null default 0 constraint bsb_rentals_late_price_check check ("late_price" >= 0),
  "grace_minutes" integer not null default 0 constraint bsb_rentals_grace_minutes_check check ("grace_minutes" >= 0),
  "fuel_price" bigint not null default 0 constraint bsb_rentals_fuel_price_check check ("fuel_price" >= 0),
  "deposit" bigint not null default 0 constraint bsb_rentals_deposit_check check ("deposit" >= 0),
  "billing_interval" text not null default 'on_close' constraint bsb_rentals_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month')),
  -- The day billing periods count from, such as the 1st of the month; null
  -- counts from the start day.
  "billing_anchor" date,
  -- The end of the last period billed: the next run starts there.
  "billed_until" timestamptz,
  "checked_out_at" timestamptz,
  -- The meter (odometer, hour meter) and fuel or charge level, 0 to 100.
  "out_meter" numeric,
  "out_fuel" smallint constraint bsb_rentals_out_fuel_check check ("out_fuel" is null or "out_fuel" >= 0 and "out_fuel" <= 100),
  "out_notes" text constraint bsb_rentals_out_notes_check check ("out_notes" is null or length("out_notes") <= 4000),
  "returned_at" timestamptz,
  "in_meter" numeric,
  "in_fuel" smallint constraint bsb_rentals_in_fuel_check check ("in_fuel" is null or "in_fuel" >= 0 and "in_fuel" <= 100),
  "in_notes" text constraint bsb_rentals_in_notes_check check ("in_notes" is null or length("in_notes") <= 4000),
  "closed_at" timestamptz,
  "cancelled_at" timestamptz,
  "cancel_reason" text constraint bsb_rentals_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_rentals_check check ("ends_at" > "starts_at"),
  constraint bsb_rentals_check1 check ("kind" = 'rental' or "billing_interval" = 'on_close'),
  constraint bsb_rentals_check2 check ("blocked_until" >= "ends_at"),
  constraint bsb_rentals_check3 check ("kind" = 'block' or ("party_type" is not null and "party_id" is not null
    and "unit" is not null and "units" is not null and "unit_price" is not null and "currency" is not null))
);
create index "rentals_tenant_idx" on "better_supabase"."rentals" ("tenant_id", "status", "starts_at" desc);
create index "rentals_asset_idx" on "better_supabase"."rentals" ("asset_id", "starts_at");
create index "rentals_party_idx" on "better_supabase"."rentals" ("tenant_id", "party_type", "party_id");
create index "rentals_rate_idx" on "better_supabase"."rentals" ("rate_id") where "rate_id" is not null;
create index "rentals_billing_idx" on "better_supabase"."rentals" ("tenant_id", "billed_until")
  where "billing_interval" <> 'on_close' and "status" in ('checked_out', 'returned');
alter table "better_supabase"."rentals" enable row level security;
revoke all on "better_supabase"."rentals" from public, anon, authenticated;
grant select on "better_supabase"."rentals" to authenticated;
grant all on "better_supabase"."rentals" to service_role;
create policy bsb_rentals_read on "better_supabase"."rentals"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- What a rental charges: the base rent, extras, and the late, usage, fuel and
-- damage charges of the return. Lines post on the ledger when it closes.
create table "better_supabase"."rental_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rental_id" uuid not null references "better_supabase"."rentals" ("id") on delete cascade,
  "kind" text not null constraint bsb_rental_lines_kind_check check ("kind" in ('base', 'extra', 'late', 'usage', 'fuel', 'damage', 'cleaning', 'fee', 'discount')),
  "description" text not null constraint bsb_rental_lines_description_check check (length("description") >= 1 and length("description") <= 500),
  "quantity" numeric not null default 1 constraint bsb_rental_lines_quantity_check check ("quantity" > 0),
  "unit_price" bigint not null,
  "amount" bigint not null,
  "currency" char(3) not null,
  -- The ledger transaction the line posted in; null until the rental closes.
  "transaction_id" uuid,
  -- The invoice the line went on, for a rental billed every period.
  "invoice_id" uuid,
  "created_by" uuid,
  -- clock_timestamp, so the lines of one transaction keep their order.
  "created_at" timestamptz not null default clock_timestamp(),
  constraint bsb_rental_lines_check check (("kind" = 'discount') = ("amount" < 0) or "amount" = 0)
);
create index "rental_lines_created_idx" on "better_supabase"."rental_lines" ("rental_id", "created_at");
create index "rental_lines_tenant_idx" on "better_supabase"."rental_lines" ("tenant_id", "kind");
create index "rental_lines_transaction_idx" on "better_supabase"."rental_lines" ("transaction_id") where "transaction_id" is not null;
alter table "better_supabase"."rental_lines" enable row level security;
revoke all on "better_supabase"."rental_lines" from public, anon, authenticated;
grant select on "better_supabase"."rental_lines" to authenticated;
grant all on "better_supabase"."rental_lines" to service_role;
create policy bsb_rental_lines_read on "better_supabase"."rental_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- The periods a rental billed every day, week or month has invoiced, one row
-- each: a period bills once, and the rental's billed_until is the end of the
-- last one.
create table "better_supabase"."rental_periods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rental_id" uuid not null references "better_supabase"."rentals" ("id") on delete cascade,
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  -- The days the rental held the asset in the period, and the period's days.
  "days" integer not null constraint bsb_rental_periods_days_check check ("days" >= 0),
  "nominal_days" integer not null constraint bsb_rental_periods_nominal_days_check check ("nominal_days" >= 1),
  "amount" bigint not null constraint bsb_rental_periods_amount_check check ("amount" >= 0),
  "currency" char(3) not null,
  -- The draft invoice the period went on; null when it charged nothing.
  "invoice_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_rental_periods_check check ("ends_at" > "starts_at"),
  unique ("rental_id", "starts_at")
);
create index "rental_periods_tenant_idx" on "better_supabase"."rental_periods" ("tenant_id", "starts_at" desc);
create index "rental_periods_invoice_idx" on "better_supabase"."rental_periods" ("invoice_id") where "invoice_id" is not null;
alter table "better_supabase"."rental_periods" enable row level security;
revoke all on "better_supabase"."rental_periods" from public, anon, authenticated;
grant select on "better_supabase"."rental_periods" to authenticated;
grant all on "better_supabase"."rental_periods" to service_role;
create policy bsb_rental_periods_read on "better_supabase"."rental_periods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- Creates or updates a rate. item: { id (to update), assetId or assetKind
-- (a rate for one asset, or for every asset of a kind), name, unit (hour,
-- day, night, week, month), price, currency, minUnits, seasonFrom, seasonTo,
-- includedUsage, usageUnit, overagePrice, latePrice, graceMinutes, fuelPrice,
-- deposit, turnoverMinutes, active }. Money is minor units.
create or replace function "better_supabase"."save_rental_rate"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(save_rental_rate.item, '{}'::jsonb);
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
  v_asset uuid := nullif(v_item ->> 'assetId', '')::uuid;
  v_row "better_supabase"."rental_rates"%rowtype;
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_rental_rate.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if v_item ->> 'billingInterval' is not null and v_item ->> 'billingInterval' not in ('on_close', 'day', 'week', 'month') then
    raise exception 'billingInterval is on_close, day, week or month' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  if v_asset is not null and not exists (
    select 1 from "better_supabase"."assets" a where a."id" = v_asset and a."tenant_id" = save_rental_rate.tenant
  ) then
    raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_id is null then
    if v_asset is null and nullif(v_item ->> 'assetKind', '') is null then
      raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
    end if;
    insert into "better_supabase"."rental_rates" ("tenant_id", "asset_id", "asset_kind", "name", "unit", "price", "currency")
    values (save_rental_rate.tenant, v_asset, nullif(v_item ->> 'assetKind', ''),
      coalesce(nullif(trim(v_item ->> 'name'), ''), initcap(coalesce(v_item ->> 'unit', 'day')) || ' rate'),
      coalesce(v_item ->> 'unit', 'day'), (v_item ->> 'price')::bigint, v_item ->> 'currency')
    returning * into v_row;
    v_created := true;
  else
    select * into v_row from "better_supabase"."rental_rates" x where x."id" = v_id and x."tenant_id" = save_rental_rate.tenant for update;
    if not found then
      raise exception 'no such rental rate' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
    end if;
  end if;
  update "better_supabase"."rental_rates" x set
      "asset_id" = case when v_item ? 'assetId' then v_asset else x."asset_id" end,
      "asset_kind" = case when v_item ? 'assetKind' then nullif(v_item ->> 'assetKind', '') else x."asset_kind" end,
      "name" = coalesce(nullif(trim(v_item ->> 'name'), ''), x."name"),
      "unit" = coalesce(v_item ->> 'unit', x."unit"),
      "price" = coalesce((v_item ->> 'price')::bigint, x."price"),
      "currency" = coalesce(v_item ->> 'currency', x."currency"),
      "min_units" = coalesce((v_item ->> 'minUnits')::integer, x."min_units"),
      "season_from" = case when v_item ? 'seasonFrom' then (v_item ->> 'seasonFrom')::date else x."season_from" end,
      "season_to" = case when v_item ? 'seasonTo' then (v_item ->> 'seasonTo')::date else x."season_to" end,
      "included_usage" = case when v_item ? 'includedUsage' then (v_item ->> 'includedUsage')::numeric else x."included_usage" end,
      "usage_unit" = case when v_item ? 'usageUnit' then nullif(v_item ->> 'usageUnit', '') else x."usage_unit" end,
      "overage_price" = coalesce((v_item ->> 'overagePrice')::bigint, x."overage_price"),
      "late_price" = coalesce((v_item ->> 'latePrice')::bigint, x."late_price"),
      "grace_minutes" = coalesce((v_item ->> 'graceMinutes')::integer, x."grace_minutes"),
      "fuel_price" = coalesce((v_item ->> 'fuelPrice')::bigint, x."fuel_price"),
      "deposit" = coalesce((v_item ->> 'deposit')::bigint, x."deposit"),
      "turnover_minutes" = coalesce((v_item ->> 'turnoverMinutes')::integer, x."turnover_minutes"),
      "billing_interval" = coalesce(v_item ->> 'billingInterval', x."billing_interval"),
      "active" = coalesce((v_item ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_row."asset_id" is null and v_row."asset_kind" is null then
    raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_created then
    perform "better_supabase".emit_event('rental_rate.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'active', v_row."active"), 'rental-rates/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental_rate.created',
    category => 'billing',
    target_type => 'rental_rate',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'created a rental rate',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'active', v_row."active")
  );
  else
    perform "better_supabase".emit_event('rental_rate.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'active', v_row."active"), 'rental-rates/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental_rate.updated',
    category => 'billing',
    target_type => 'rental_rate',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'updated a rental rate',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'active', v_row."active")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind",
      'name', v_row."name", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'minUnits', v_row."min_units",
      'seasonFrom', v_row."season_from", 'seasonTo', v_row."season_to", 'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit",
      'overagePrice', v_row."overage_price"::text, 'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes",
      'fuelPrice', v_row."fuel_price"::text, 'deposit', v_row."deposit"::text, 'turnoverMinutes', v_row."turnover_minutes",
      'billingInterval', v_row."billing_interval", 'active', v_row."active", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation or not_null_violation then
    raise exception 'a rate needs a unit of hour, day, night, week or month, a price of zero or more, a currency code and valid dates and amounts' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."save_rental_rate"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."save_rental_rate"(uuid, jsonb) to authenticated, service_role;

-- The organization's rates: those of one asset and of its kind when asset_id
-- is given, active ones only unless include_inactive.
create or replace function "better_supabase"."list_rental_rates"(tenant uuid, asset_id uuid default null, include_inactive boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rental_rates.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_rental_rates.asset_id is not null then
    select a."kind" into v_kind from "better_supabase"."assets" a
      where a."id" = list_rental_rates.asset_id and a."tenant_id" = list_rental_rates.tenant;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'assetKind', x."asset_kind",
      'name', x."name", 'unit', x."unit", 'price', x."price"::text, 'currency', x."currency", 'minUnits', x."min_units",
      'seasonFrom', x."season_from", 'seasonTo', x."season_to", 'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit",
      'overagePrice', x."overage_price"::text, 'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes",
      'fuelPrice', x."fuel_price"::text, 'deposit', x."deposit"::text, 'turnoverMinutes', x."turnover_minutes",
      'billingInterval', x."billing_interval", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."asset_kind" nulls first, x."unit", x."price"), '[]'::jsonb)
    from "better_supabase"."rental_rates" x
    where x."tenant_id" = list_rental_rates.tenant
      and (coalesce(list_rental_rates.include_inactive, false) or x."active")
      and (list_rental_rates.asset_id is null or x."asset_id" = list_rental_rates.asset_id
        or (x."asset_id" is null and x."asset_kind" = v_kind))
  );
end;
$$;
revoke execute on function "better_supabase"."list_rental_rates"(uuid, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_rental_rates"(uuid, uuid, boolean) to authenticated, service_role;

-- Prices renting an asset from starts_at to ends_at without checking the
-- caller: the given rate, or else the active rate whose season holds the
-- start day in the block's time zone: the asset's own before its kind's, a seasonal rate before one
-- for the whole year, then the cheapest. Modules call it; it isn't granted
-- to anyone.
create or replace function "better_supabase"."rental_price"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_rate "better_supabase"."rental_rates"%rowtype;
  v_units integer;
begin
  select a."kind" into v_kind from "better_supabase"."assets" a
    where a."id" = rental_price.asset_id and a."tenant_id" = rental_price.tenant;
  select q.* into v_rate
  from "better_supabase"."rental_rates" q
  where q."tenant_id" = rental_price.tenant and q."active"
    and (q."asset_id" = rental_price.asset_id or (q."asset_id" is null and q."asset_kind" = v_kind))
    and (rental_price.rate_id is null or q."id" = rental_price.rate_id)
    and (rental_price.rate_id is not null or (
      (q."season_from" is null or q."season_from" <= (rental_price.starts_at at time zone 'UTC')::date)
      and (q."season_to" is null or q."season_to" >= (rental_price.starts_at at time zone 'UTC')::date)))
  order by (q."asset_id" is null), (q."season_from" is null and q."season_to" is null),
    greatest((case q."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, q."min_units") * q."price",
    q."id"
  limit 1;
  if not found then
    return null;
  end if;
  v_units := greatest((case v_rate."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, v_rate."min_units");
  return jsonb_build_object('rateId', v_rate."id", 'rateName', v_rate."name", 'unit', v_rate."unit", 'units', v_units,
    'unitPrice', v_rate."price"::text, 'amount', (v_units * v_rate."price")::text, 'currency', v_rate."currency",
    'includedUsage', (v_rate."included_usage" * v_units)::text, 'usageUnit', v_rate."usage_unit",
    'overagePrice', v_rate."overage_price"::text, 'latePrice', v_rate."late_price"::text, 'graceMinutes', v_rate."grace_minutes",
    'fuelPrice', v_rate."fuel_price"::text, 'deposit', v_rate."deposit"::text, 'turnoverMinutes', v_rate."turnover_minutes",
    'billingInterval', v_rate."billing_interval");
end;
$$;
revoke execute on function "better_supabase"."rental_price"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;

-- The price of renting an asset for a period, as rental_price picks it, and
-- whether the asset is free then.
create or replace function "better_supabase"."quote_rental"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_quote jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_rental.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if quote_rental.starts_at is null or quote_rental.ends_at is null or quote_rental.ends_at <= quote_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(quote_rental.tenant, quote_rental.asset_id, quote_rental.starts_at, quote_rental.ends_at, quote_rental.rate_id);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  return v_quote || jsonb_build_object('available', not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = quote_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(quote_rental.starts_at, quote_rental.ends_at + make_interval(mins => (v_quote ->> 'turnoverMinutes')::integer), '[)')));
end;
$$;
revoke execute on function "better_supabase"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) to authenticated, service_role;

-- The assets (of one kind, or any) that are not retired and that no rental
-- or block holds from starts_at to ends_at, by name.
create or replace function "better_supabase"."list_available_rental_assets"(tenant uuid, kind text, starts_at timestamptz, ends_at timestamptz, page_size integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_available_rental_assets.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_available_rental_assets.starts_at is null or list_available_rental_assets.ends_at is null
    or list_available_rental_assets.ends_at <= list_available_rental_assets.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'name', q."name", 'kind', q."kind") order by q."name"), '[]'::jsonb)
    from (
      select a.* from "better_supabase"."assets" a
      where a."tenant_id" = list_available_rental_assets.tenant
        and a."retired_at" is null and a."status" in ('active', 'maintenance')
        and (list_available_rental_assets.kind is null or a."kind" = list_available_rental_assets.kind)
        and not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = a."id" and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(list_available_rental_assets.starts_at, list_available_rental_assets.ends_at, '[)'))
      order by a."name"
      limit least(greatest(coalesce(list_available_rental_assets.page_size, 100), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) to authenticated, service_role;

-- Rents an asset to a party (a registered subject) from starts_at to ends_at.
-- options: { rateId, unitPrice (overrides the rate's price), deposit,
-- turnoverMinutes, title, metadata, quote (true: a quote that holds nothing
-- until confirm_rental) }. A reservation fails with RENTAL_OVERLAP while
-- another rental or block holds the asset. fields: the extra columns to set.

create or replace function "better_supabase"."create_rental"(tenant uuid, asset_id uuid, party_type text, party_id text, starts_at timestamptz, ends_at timestamptz, options jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(create_rental.options, '{}'::jsonb);
  v_quote jsonb;
  v_asset text;
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_turnover integer;
  v_price bigint;
  v_billing text;
  v_anchor date;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_rental.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  select a."name" into v_asset from "better_supabase"."assets" a
    where a."id" = create_rental.asset_id and a."tenant_id" = create_rental.tenant and a."retired_at" is null;
  if not found then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if create_rental.party_type is null or create_rental.party_id is null
    or not false then
    raise exception 'the renter is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_PARTY_INVALID';
  end if;
  if create_rental.starts_at is null or create_rental.ends_at is null or create_rental.ends_at <= create_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(create_rental.tenant, create_rental.asset_id, create_rental.starts_at, create_rental.ends_at, nullif(v_options ->> 'rateId', '')::uuid);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  v_price := coalesce((v_options ->> 'unitPrice')::bigint, (v_quote ->> 'unitPrice')::bigint);
  v_turnover := coalesce((v_options ->> 'turnoverMinutes')::integer, (v_quote ->> 'turnoverMinutes')::integer);
  if v_price < 0 or v_turnover < 0 or coalesce((v_options ->> 'deposit')::bigint, 0) < 0 then
    raise exception 'prices, deposits and turnover are zero or more' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  v_billing := coalesce(nullif(v_options ->> 'billingInterval', ''), v_quote ->> 'billingInterval', 'on_close');
  if v_billing is not null and v_billing not in ('on_close', 'day', 'week', 'month') then
    raise exception 'billingInterval is on_close, day, week or month' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  begin
    v_anchor := nullif(v_options ->> 'billingAnchor', '')::date;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'billingAnchor is a date' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end;
  if v_anchor is not null and (v_billing = 'on_close' or v_anchor > (create_rental.starts_at at time zone 'UTC')::date) then
    raise exception 'billingAnchor is a day on or before the start of a rental billed every period' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || create_rental.asset_id::text, 0));
  if not coalesce((v_options ->> 'quote')::boolean, false) and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = create_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(create_rental.starts_at, create_rental.ends_at + make_interval(mins => v_turnover), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("tenant_id", "asset_id", "kind", "party_type", "party_id", "title", "status",
    "starts_at", "ends_at", "turnover_minutes", "blocked_until", "rate_id", "unit", "units", "unit_price",
    "currency", "included_usage", "usage_unit", "overage_price", "late_price", "grace_minutes", "fuel_price",
    "deposit", "billing_interval", "billing_anchor", "metadata", "created_by")
  values (create_rental.tenant, create_rental.asset_id, 'rental', create_rental.party_type, create_rental.party_id,
    coalesce(nullif(trim(v_options ->> 'title'), ''), left(v_asset, 190) || ' rental'),
    case when coalesce((v_options ->> 'quote')::boolean, false) then 'quote' else 'reserved' end,
    create_rental.starts_at, create_rental.ends_at, v_turnover, create_rental.ends_at + make_interval(mins => v_turnover),
    (v_quote ->> 'rateId')::uuid, v_quote ->> 'unit', (v_quote ->> 'units')::integer, v_price, v_quote ->> 'currency',
    (v_quote ->> 'includedUsage')::numeric, v_quote ->> 'usageUnit', (v_quote ->> 'overagePrice')::bigint, (v_quote ->> 'latePrice')::bigint,
    (v_quote ->> 'graceMinutes')::integer, (v_quote ->> 'fuelPrice')::bigint,
    coalesce((v_options ->> 'deposit')::bigint, (v_quote ->> 'deposit')::bigint), v_billing, v_anchor,
    coalesce(v_options -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event('rental.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.created',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'created a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'base', (v_quote ->> 'rateName'), v_row."units", v_row."unit_price", v_row."units" * v_row."unit_price", v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "better_supabase"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- Keeps an asset off rent from starts_at to ends_at, for maintenance, a
-- repair or an owner's stay. Fails with RENTAL_OVERLAP while a rental holds it.
create or replace function "better_supabase"."block_rental_asset"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', block_rental_asset.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."assets" a where a."id" = block_rental_asset.asset_id and a."tenant_id" = block_rental_asset.tenant) then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if block_rental_asset.starts_at is null or block_rental_asset.ends_at is null or block_rental_asset.ends_at <= block_rental_asset.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || block_rental_asset.asset_id::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = block_rental_asset.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(block_rental_asset.starts_at, block_rental_asset.ends_at, '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("tenant_id", "asset_id", "kind", "title", "status", "starts_at", "ends_at", "blocked_until", "created_by")
  values (block_rental_asset.tenant, block_rental_asset.asset_id, 'block', coalesce(left(nullif(trim(block_rental_asset.reason), ''), 200), 'Blocked'),
    'reserved', block_rental_asset.starts_at, block_rental_asset.ends_at, block_rental_asset.ends_at, auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event('rental.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.created',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'blocked an asset',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) to authenticated, service_role;

-- Turns a quote into a reservation that holds the asset.
-- @bsb-human-only
create or replace function "better_supabase"."confirm_rental"(rental_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = confirm_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" <> 'quote' then
    raise exception 'only a quote can be confirmed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", v_row."blocked_until", '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  update "better_supabase"."rentals" x set "status" = 'reserved', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('rental.confirmed', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.confirmed',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'confirmed a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."confirm_rental"(uuid) from public, anon;
grant execute on function "better_supabase"."confirm_rental"(uuid) to authenticated, service_role;

-- Moves the end of a quote, reservation, rental on the road or block. The
-- base charge is priced again at the rental's unit and price, and the usage
-- allowance grows with it. Fails with RENTAL_OVERLAP when the new period
-- runs into another rental or block.
create or replace function "better_supabase"."extend_rental"(rental_id uuid, ends_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_units integer;
  v_per numeric;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = extend_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved', 'checked_out') then
    raise exception 'only a quote, a reservation or a rental on the road can be extended' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if extend_rental.ends_at is null or extend_rental.ends_at <= v_row."starts_at" then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  if extend_rental.ends_at < v_row."billed_until" then
    raise exception 'a rental can''t end before the periods it has billed' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if v_row."status" <> 'quote' and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", extend_rental.ends_at + make_interval(mins => v_row."turnover_minutes"), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  if v_row."kind" = 'rental' then
    v_per := v_row."included_usage" / v_row."units";
    v_units := greatest((case v_row."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (extend_rental.ends_at - v_row."starts_at")) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer + (case when (v_row."starts_at" at time zone 'UTC') + make_interval(months => (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer) < (extend_rental.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0)) end)::integer,
      coalesce((select q."min_units" from "better_supabase"."rental_rates" q where q."id" = v_row."rate_id"), 1));
    update "better_supabase"."rental_lines" y set "quantity" = v_units, "amount" = v_units * y."unit_price"
      where y."rental_id" = v_row."id" and y."kind" = 'base' and y."transaction_id" is null;
  end if;
  update "better_supabase"."rentals" x set "ends_at" = extend_rental.ends_at,
      "blocked_until" = extend_rental.ends_at + make_interval(mins => x."turnover_minutes"),
      "units" = coalesce(v_units, x."units"),
      "included_usage" = case when v_per is null then x."included_usage" else v_per * v_units end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('rental.extended', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.extended',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'extended a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."extend_rental"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."extend_rental"(uuid, timestamptz) to authenticated, service_role;

-- Hands a reserved asset to the renter. handover: { at (default now), meter,
-- fuel (0 to 100), notes }. A meter reading in the rate's usage unit is also
-- stored on the asset. The deposit is received on the rental's deposit
-- account and stays there until the rental closes.
create or replace function "better_supabase"."check_out_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_handover jsonb := coalesce(check_out_rental.handover, '{}'::jsonb);
  v_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_out_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'reserved' then
    raise exception 'only a reserved rental can be checked out' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_out"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    update "better_supabase"."rentals" x set "status" = 'checked_out', "checked_out_at" = v_at,
        "out_meter" = (v_handover ->> 'meter')::numeric, "out_fuel" = (v_handover ->> 'fuel')::smallint,
        "out_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."out_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."out_meter", v_at, 'rental check-out');
  end if;
  if v_row."deposit" > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', v_row."deposit"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_row."deposit"))),
        'rentals', v_row."id"::text, 'Deposit received', 'rentals.deposit:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit', memo_params => '{}'::jsonb);
  end if;
  perform "better_supabase".emit_event('rental.started', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.started',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'checked out a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_out"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."check_out_rental"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."check_out_rental"(uuid, jsonb) to authenticated, service_role;

-- Takes the asset back. handover: { at (default now), meter, fuel, notes,
-- damages: [{ description, amount }] }. It adds a late charge per started
-- hour past ends_at and the grace minutes, a usage charge past the included
-- usage, a fuel charge per point below the level it left with, and a line
-- per damage. The rental then waits for close_rental.
create or replace function "better_supabase"."check_in_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_handover jsonb := coalesce(check_in_rental.handover, '{}'::jsonb);
  v_at timestamptz;
  v_hours integer;
  v_over numeric;
  v_damage jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_in_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'checked_out' then
    raise exception 'only a rental on the road can be checked in' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_in"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    if v_at < v_row."checked_out_at" then
      raise exception 'a return comes after the check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    update "better_supabase"."rentals" x set "status" = 'returned', "returned_at" = v_at,
        "in_meter" = (v_handover ->> 'meter')::numeric, "in_fuel" = (v_handover ->> 'fuel')::smallint,
        "in_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."in_meter" is not null and v_row."out_meter" is not null and v_row."in_meter" < v_row."out_meter" then
    raise exception 'the meter reads less than at check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end if;
  if v_row."in_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."in_meter", v_at, 'rental check-in');
  end if;
  if v_row."late_price" > 0 and v_at > v_row."ends_at" + make_interval(mins => v_row."grace_minutes") then
    v_hours := ceil(extract(epoch from (v_at - v_row."ends_at")) / 3600.0)::integer;
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'late', 'Late return: ' || v_hours || ' h', v_hours, v_row."late_price", v_hours * v_row."late_price", v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  end if;
  v_over := v_row."in_meter" - v_row."out_meter" - coalesce(v_row."included_usage", 0);
  if v_row."overage_price" > 0 and v_row."included_usage" is not null and v_over > 0 then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'usage', 'Usage past the allowance: ' || v_over || ' ' || coalesce(v_row."usage_unit", ''), v_over, v_row."overage_price", round(v_over * v_row."overage_price")::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  end if;
  if v_row."fuel_price" > 0 and v_row."in_fuel" < v_row."out_fuel" then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fuel', 'Refuel: ' || (v_row."out_fuel" - v_row."in_fuel") || ' points', v_row."out_fuel" - v_row."in_fuel", v_row."fuel_price", (v_row."out_fuel" - v_row."in_fuel") * v_row."fuel_price", v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  end if;
  for v_damage in select * from jsonb_array_elements(case when jsonb_typeof(v_handover -> 'damages') = 'array' then v_handover -> 'damages' else '[]'::jsonb end) loop
    if nullif(trim(v_damage ->> 'description'), '') is null or coalesce((v_damage ->> 'amount')::bigint, -1) < 0 then
      raise exception 'a damage has a description and an amount of zero or more' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'damage', left(trim(v_damage ->> 'description'), 500), 1, (v_damage ->> 'amount')::bigint, (v_damage ->> 'amount')::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  end loop;
  perform "better_supabase".emit_event('rental.returned', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.returned',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'checked in a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_in"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."check_in_rental"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."check_in_rental"(uuid, jsonb) to authenticated, service_role;

-- Adds a charge to an open rental: kind is extra (a child seat, a trailer,
-- linen), cleaning, damage, fee or discount. unit_price is minor units; a
-- discount takes a positive price and subtracts it.
create or replace function "better_supabase"."add_rental_line"(rental_id uuid, kind text, description text, quantity numeric default 1, unit_price bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_quantity numeric := coalesce(add_rental_line.quantity, 1);
  v_price bigint := coalesce(add_rental_line.unit_price, 0);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = add_rental_line.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" in ('closed', 'cancelled') then
    raise exception 'a closed or cancelled rental takes no more charges' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if add_rental_line.kind is null or add_rental_line.kind not in ('extra', 'cleaning', 'damage', 'fee', 'discount') then
    raise exception 'a charge is an extra, cleaning, damage, fee or discount' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if nullif(trim(add_rental_line.description), '') is null or v_quantity <= 0 or v_price < 0 then
    raise exception 'a charge has a description, a quantity above zero and a price of zero or more' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if add_rental_line.kind = 'discount' then
    v_price := -v_price;
  end if;
  insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", add_rental_line.kind, left(trim(add_rental_line.description), 500), v_quantity, v_price, round(v_quantity * v_price)::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
  return jsonb_build_object('id', v_line."id", 'organizationId', v_line."tenant_id", 'rentalId', v_line."rental_id", 'kind', v_line."kind",
      'description', v_line."description", 'quantity', v_line."quantity"::text, 'unitPrice', v_line."unit_price"::text,
      'amount', v_line."amount"::text, 'currency', v_line."currency", 'transactionId', v_line."transaction_id", 'invoiceId', v_line."invoice_id",
      'createdBy', v_line."created_by", 'createdAt', v_line."created_at");
end;
$$;
revoke execute on function "better_supabase"."add_rental_line"(uuid, text, text, numeric, bigint) from public, anon;
grant execute on function "better_supabase"."add_rental_line"(uuid, text, text, numeric, bigint) to authenticated, service_role;

-- Closes a returned rental: the charges not yet posted move to the renter's
-- receivable against rental income in one transaction, the deposit pays what
-- it can of the balance when apply_deposit, and the rest of the deposit goes
-- back to the renter.
-- @bsb-human-only
create or replace function "better_supabase"."close_rental"(rental_id uuid, apply_deposit boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_total bigint;
  v_tx uuid;
  v_held bigint;
  v_apply bigint := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = close_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'returned' then
    raise exception 'only a returned rental can be closed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  -- A rental billed every period invoices the rest of its rent and its other
  -- charges, so none of them posts on the rental's receivable.
  if v_row."billing_interval" <> 'on_close' then
    perform "better_supabase"."rental_bill"(v_row."id", v_row."ends_at", true);
  end if;
  select coalesce(sum(y."amount"), 0) into v_total from "better_supabase"."rental_lines" y
    where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  if v_total < 0 then
    raise exception 'the discounts are more than the charges' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if v_total > 0 then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_total),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_total))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.charge:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  end if;
  v_held := (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0));
  if v_held > 0 then
    if coalesce(close_rental.apply_deposit, true) then
      v_apply := least(v_held, greatest(coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0), 0));
    end if;
    if v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_applied',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_apply))),
        'rentals', v_row."id"::text, 'Deposit applied', 'rentals.deposit_applied:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_applied', memo_params => '{}'::jsonb);
    end if;
    if v_held - v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_refund',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_held - v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_held - v_apply))),
        'rentals', v_row."id"::text, 'Deposit refunded', 'rentals.deposit_refund:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_refund', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."rentals" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('rental.closed', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.closed',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'closed a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_rental"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."close_rental"(uuid, boolean) to authenticated, service_role;

-- Cancels a quote, reservation or block, which frees the asset. A fee (minor
-- units) is charged to the renter's receivable at once.
create or replace function "better_supabase"."cancel_rental"(rental_id uuid, reason text default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_fee bigint := coalesce(cancel_rental.fee, 0);
  v_tx uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = cancel_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved') then
    raise exception 'only a quote, a reservation or a block can be cancelled' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_fee < 0 or (v_fee > 0 and v_row."kind" = 'block') then
    raise exception 'a cancellation fee is zero or more, and a block has none' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  if v_fee > 0 then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fee', 'Cancellation fee', 1, v_fee, v_fee, v_row."currency", auth.uid())
    returning * into v_line;
    perform "better_supabase".emit_event('rental.line_added', jsonb_build_object('organizationId', v_line."tenant_id", 'id', v_line."rental_id", 'rentalId', v_line."rental_id", 'lineId', v_line."id", 'kind', v_line."kind", 'amount', v_line."amount"::text, 'currency', v_line."currency"), 'rentals/' || v_line."rental_id"::text, (v_line."tenant_id")::text, null, 'better-supabase/rentals');
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_fee))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.cancellation:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."id" = v_line."id";
  end if;
  update "better_supabase"."rentals" x set "status" = 'cancelled', "cancelled_at" = now(),
      "cancel_reason" = nullif(trim(cancel_rental.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  perform "better_supabase".emit_event('rental.cancelled', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.cancelled',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'cancelled a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'assetId', v_row."asset_id", 'kind', v_row."kind", 'partyType', v_row."party_type", 'partyId', v_row."party_id", 'status', v_row."status", 'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'currency', v_row."currency")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_rental"(uuid, text, bigint) from public, anon;
grant execute on function "better_supabase"."cancel_rental"(uuid, text, bigint) to authenticated, service_role;

-- Records a payment from the renter against the rental's receivable. With a
-- reference a second call returns the first payment.
create or replace function "better_supabase"."record_rental_payment"(rental_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = record_rental_payment.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if record_rental_payment.amount is null or record_rental_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'RENTAL_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_rental_payment.reference), '') is not null
    then 'rentals.payment:' || v_row."id"::text || ':' || trim(record_rental_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', record_rental_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -record_rental_payment.amount)),
      'rentals', v_row."id"::text, 'Rental payment', v_key, record_rental_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('rentalId', v_row."id", 'reference', nullif(trim(record_rental_payment.reference), ''))),
      memo_key => 'rental.payment', memo_params => '{}'::jsonb);
    perform "better_supabase".emit_event('rental.paid', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'transactionId', v_tx, 'amount', record_rental_payment.amount::text, 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.paid',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'recorded a rental payment',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'transactionId', v_tx, 'amount', record_rental_payment.amount::text, 'currency', v_row."currency")
  );
  end if;
  return jsonb_build_object('transactionId', v_tx, 'rentalId', v_row."id", 'amount', record_rental_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "better_supabase"."record_rental_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."record_rental_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

create or replace function "better_supabase"."get_rental"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = get_rental.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_rental"(uuid) from public, anon;
grant execute on function "better_supabase"."get_rental"(uuid) to authenticated, service_role;

-- Rentals and blocks, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), from and to (the ones that
-- hold the asset in that window, for a calendar), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_rentals"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rentals.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_from timestamptz;
  v_to timestamptz;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rentals.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  begin
    v_from := (v_filters ->> 'from')::timestamptz;
    v_to := (v_filters ->> 'to')::timestamptz;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'from and to are timestamps' using errcode = '22023', hint = 'RENTAL_INVALID';
  end;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind', 'assetId') then
      raise exception 'facet is one of status, kind, assetId' using errcode = '22023', hint = 'RENTAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text when 'assetId' then (x."asset_id")::text end) as v
      from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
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
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsAt', 'createdAt') then
    raise exception 'sort is one of startsAt, createdAt' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_rentals"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_rentals"(uuid, jsonb) to authenticated, service_role;

-- A rental's charges, oldest first.
create or replace function "better_supabase"."list_rental_lines"(rental_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_lines.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'rentalId', y."rental_id", 'kind', y."kind",
      'description', y."description", 'quantity', y."quantity"::text, 'unitPrice', y."unit_price"::text,
      'amount', y."amount"::text, 'currency', y."currency", 'transactionId', y."transaction_id", 'invoiceId', y."invoice_id",
      'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb)
    from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id");
end; $$;
revoke execute on function "better_supabase"."list_rental_lines"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_lines"(uuid) to authenticated, service_role;

-- The periods a rental billed every day, week or month has invoiced, oldest
-- first.
create or replace function "better_supabase"."list_rental_periods"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_periods.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'organizationId', p."tenant_id", 'rentalId', p."rental_id",
      'periodStart', p."starts_at", 'periodEnd', p."ends_at", 'days', p."days", 'nominalDays', p."nominal_days",
      'amount', p."amount"::text, 'currency', p."currency", 'invoiceId', p."invoice_id",
      'createdBy', p."created_by", 'createdAt', p."created_at") order by p."starts_at"), '[]'::jsonb)
    from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_rental_periods"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_periods"(uuid) to authenticated, service_role;

-- The billing periods of a rental from a_from to a_to that end by a_until: the
-- periods count from a_anchor in whole days, weeks (7 days) or calendar months
-- of the block's time zone, and the first and last are cut to the rental. days
-- is the started days the rental held the asset in the period, nominal_days
-- the period's own days.
create or replace function "better_supabase"."rental_billing_periods"(a_anchor date, a_unit text, a_from timestamptz, a_to timestamptz, a_until timestamptz)
returns table (period_start timestamptz, period_end timestamptz, days integer, nominal_days integer)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_day date := (a_from at time zone 'UTC')::date;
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
    v_ps := greatest((v_ns::timestamp at time zone 'UTC'), a_from);
    v_pe := least((v_ne::timestamp at time zone 'UTC'), a_to);
    exit when v_ps >= a_to or v_pe > a_until or v_count >= 1000;
    if v_pe > v_ps then
      period_start := v_ps;
      period_end := v_pe;
      days := ceil(extract(epoch from ((v_pe at time zone 'UTC') - (v_ps at time zone 'UTC'))) / 86400.0)::integer;
      nominal_days := v_ne - v_ns;
      v_count := v_count + 1;
      return next;
    end if;
    v_n := v_n + 1;
  end loop;
end;
$$;
revoke execute on function "better_supabase"."rental_billing_periods"(date, text, timestamptz, timestamptz, timestamptz) from public, anon, authenticated;

-- Bills one rental billed every period: each period that ends by a_until and
-- after billed_until, and the charges added since its last invoice, on one
-- draft invoice of the invoices block for the renter. A period's price is the
-- share of its days, capped so the periods never bill more than the base
-- charge; the period that ends with the rental bills what the base charge has
-- left. a_final also bills the charges when no period is due, for
-- close_rental. Returns null when there was nothing to bill.
create or replace function "better_supabase"."rental_bill"(rental_id uuid, a_until timestamptz, a_final boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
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
  select * into v_row from "better_supabase"."rentals" x where x."id" = rental_bill.rental_id for update;
  if not found or v_row."kind" <> 'rental' or v_row."billing_interval" = 'on_close' then
    return null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_bill"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  select coalesce(sum(y."amount"), 0) into v_base from "better_supabase"."rental_lines" y
    where y."rental_id" = v_row."id" and y."kind" = 'base';
  select coalesce(sum(p."amount"), 0) into v_billed from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id";
  for v_p in
    select * from "better_supabase"."rental_billing_periods"(coalesce(v_row."billing_anchor", (v_row."starts_at" at time zone 'UTC')::date), v_row."billing_interval",
      coalesce(v_row."billed_until", v_row."starts_at"), v_row."ends_at", rental_bill.a_until)
  loop
    v_amount := greatest(0, case when v_p.period_end >= v_row."ends_at" then v_base - v_billed
      else least(round(case
      when v_row."unit" = v_row."billing_interval" then v_row."unit_price"::numeric * v_p.days / v_p.nominal_days
      when v_row."unit" in ('day', 'night') then v_row."unit_price"::numeric * v_p.days
      when v_row."unit" = 'hour' then v_row."unit_price"::numeric * v_p.days * 24
      when v_row."unit" = 'week' then v_row."unit_price"::numeric * v_p.days / 7
      else v_row."unit_price"::numeric * v_p.days * 12 / 365 end)::bigint, v_base - v_billed) end);
    insert into "better_supabase"."rental_periods" ("tenant_id", "rental_id", "starts_at", "ends_at", "days", "nominal_days", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", v_p.period_start, v_p.period_end, v_p.days, v_p.nominal_days, v_amount, v_row."currency", auth.uid())
    on conflict ("rental_id", "starts_at") do nothing
    returning "id" into v_inserted;
    continue when v_inserted is null;
    v_billed := v_billed + v_amount;
    v_ids := v_ids || v_inserted;
    v_first := coalesce(v_first, v_p.period_start);
    v_last := v_p.period_end;
    if v_amount > 0 then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object(
        'description', v_row."title" || ' ' || (v_p.period_start at time zone 'UTC')::date::text || ' to ' || ((v_p.period_end at time zone 'UTC') - interval '1 second')::date::text
          || case when v_p.days < v_p.nominal_days then ' (' || v_p.days || ' of ' || v_p.nominal_days || ' days)' else '' end,
        'quantity', '1', 'unitAmount', v_amount::text));
    end if;
  end loop;
  if v_last is not null or coalesce(rental_bill.a_final, false) then
    select jsonb_agg(jsonb_build_object('description', y."description", 'quantity', y."quantity"::text, 'unitAmount', y."unit_price"::text)
        order by y."created_at", y."id"),
      array_agg(y."id")
      into v_extras, v_extra_ids
      from "better_supabase"."rental_lines" y
      where y."rental_id" = v_row."id" and y."kind" <> 'base' and y."transaction_id" is null and y."invoice_id" is null;
    v_lines := v_lines || coalesce(v_extras, '[]'::jsonb);
  end if;
  if jsonb_array_length(v_lines) > 0 then
    v_invoice := "better_supabase"."create_invoice"(v_row."tenant_id",
      jsonb_build_object('title', left(v_row."title", 180) || ' ' || coalesce((v_first at time zone 'UTC')::date::text || ' to ' || ((v_last at time zone 'UTC') - interval '1 second')::date::text, 'charges'),
        'currency', v_row."currency",
        case when v_row."party_type" = 'person' then 'contact' else 'company' end,
        jsonb_build_object('type', v_row."party_type", 'id', v_row."party_id")),
      v_lines);
    v_invoice_id := (v_invoice ->> 'id')::uuid;
    update "better_supabase"."rental_periods" p set "invoice_id" = v_invoice_id where p."id" = any(v_ids) and p."amount" > 0;
    update "better_supabase"."rental_lines" y set "invoice_id" = v_invoice_id where y."id" = any(coalesce(v_extra_ids, '{}'::uuid[]));
  end if;
  if v_last is not null then
    update "better_supabase"."rentals" x set "billed_until" = v_last, "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  end if;
  if v_last is null and v_invoice_id is null then
    return null;
  end if;
  select coalesce(sum(round((o.value ->> 'quantity')::numeric * (o.value ->> 'unitAmount')::bigint)), 0)::bigint into v_total
    from jsonb_array_elements(v_lines) o;
  if v_invoice_id is not null then
    perform "better_supabase".emit_event('rental.invoiced', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'invoiceId', v_invoice_id, 'periodStart', v_first, 'periodEnd', v_last, 'billedThrough', v_row."billed_until", 'amount', v_total::text, 'currency', v_row."currency"), 'rentals/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/rentals');
  perform better_supabase.audit_event(
    event_type => 'rental.invoiced',
    category => 'billing',
    target_type => 'rental',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'invoiced a rental',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'invoiceId', v_invoice_id, 'periodStart', v_first, 'periodEnd', v_last, 'billedThrough', v_row."billed_until", 'amount', v_total::text, 'currency', v_row."currency")
  );
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_bill"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using v_row."id", v_invoice_id;
    end if;
  end;
  return jsonb_build_object('rentalId', v_row."id", 'invoiceId', v_invoice_id, 'amount', v_total::text, 'currency', v_row."currency",
    'billedThrough', v_row."billed_until",
    'periods', (select coalesce(jsonb_agg(jsonb_build_object('periodStart', p."starts_at", 'periodEnd', p."ends_at", 'days', p."days",
        'nominalDays', p."nominal_days", 'amount', p."amount"::text) order by p."starts_at"), '[]'::jsonb)
      from "better_supabase"."rental_periods" p where p."id" = any(v_ids)));
end;
$$;
revoke execute on function "better_supabase"."rental_bill"(uuid, timestamptz, boolean) from public, anon, authenticated;

-- Bills every rental on the road or returned whose next period ends by the
-- start of as_of in the block's time zone, in one organization or (tenant
-- null) in all of them. Returns the bills, one per rental that billed.
create or replace function "better_supabase"."rental_bill_due"(tenant uuid, as_of date, only_rental uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_until timestamptz := (rental_bill_due.as_of::timestamp at time zone 'UTC');
  v_id uuid;
  v_bill jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  for v_id in
    select x."id" from "better_supabase"."rentals" x
    where (rental_bill_due.tenant is null or x."tenant_id" = rental_bill_due.tenant)
      and x."billing_interval" <> 'on_close' and x."status" in ('checked_out', 'returned')
      and coalesce(x."billed_until", x."starts_at") < least(x."ends_at", v_until)
      and (rental_bill_due.only_rental is null or x."id" = rental_bill_due.only_rental)
    order by x."tenant_id", x."id"
  loop
    v_bill := "better_supabase"."rental_bill"(v_id, v_until, false);
    if v_bill is not null then
      v_out := v_out || jsonb_build_array(v_bill);
    end if;
  end loop;
  return v_out;
end;
$$;
revoke execute on function "better_supabase"."rental_bill_due"(uuid, date, uuid) from public, anon, authenticated;

-- Bills the organization's rentals billed every day, week or month: each one on
-- the road or returned gets a draft invoice for the periods that ended by the
-- start of as_of (today by default) and the charges added since its last
-- invoice. A period bills once, so a second run finds nothing. pro_forma runs
-- the same steps and rolls them back, so it shows what a run would invoice.
-- only_rental limits the run to one rental. Needs rentals.manage and the
-- invoices block's permission to create an invoice.
create or replace function "better_supabase"."run_rental_billing"(tenant uuid, as_of date default null, pro_forma boolean default false, only_rental uuid default null)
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_billing.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if coalesce(run_rental_billing.pro_forma, false) then
    begin
      v_result := "better_supabase"."rental_bill_due"(run_rental_billing.tenant, v_as_of, run_rental_billing.only_rental);
      raise exception 'pro forma' using errcode = 'BS204';
    exception
      when sqlstate 'BS204' then
        null;
    end;
    select coalesce(jsonb_agg(b.value || jsonb_build_object('invoiceId', null) order by b.ordinality), '[]'::jsonb) into v_result
      from jsonb_array_elements(v_result) with ordinality b;
  else
    -- An agent may preview a run, never bill it.
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
    v_result := "better_supabase"."rental_bill_due"(run_rental_billing.tenant, v_as_of, run_rental_billing.only_rental);
  end if;
  return jsonb_build_object('proForma', coalesce(run_rental_billing.pro_forma, false), 'asOf', v_as_of, 'invoices', v_result);
end;
$$;
revoke execute on function "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) to authenticated, service_role;

-- The billing job: runs rental_bill_due for every organization as of today.
-- The housekeeping dispatcher calls it every hour; without housekeeping,
-- schedule it with pg_cron:
--   select cron.schedule('bill-due-rentals', '15 * * * *', 'select "better_supabase"."bill_due_rentals"()');
create or replace function "better_supabase"."bill_due_rentals"()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_bills jsonb;
begin
  v_bills := "better_supabase"."rental_bill_due"(null, current_date, null);
  return jsonb_build_object('rentals', jsonb_array_length(v_bills));
end;
$$;
revoke execute on function "better_supabase"."bill_due_rentals"() from public, anon, authenticated;
grant execute on function "better_supabase"."bill_due_rentals"() to service_role;

-- Catalog extras attachable to a rental with per_rental, per_unit or per_person_per_unit rules (R2).
create table "better_supabase"."rental_extras" (
  id uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  variant_id uuid not null,
  rule text not null default 'per_rental' constraint bsb_rental_extras_rule_check check (rule in ('per_rental', 'per_unit', 'per_person_per_unit')),
  unit_price bigint not null default 0,
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table "better_supabase"."rental_extras" enable row level security;
grant select, delete on "better_supabase"."rental_extras" to service_role;
create index bsb_rental_extras_tenant_idx on "better_supabase"."rental_extras" ("tenant_id");

-- Structured handover records (out or in) serving as attachment subjects for photos (R4).
create table "better_supabase"."rental_handovers" (
  id uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  rental_id uuid not null,
  direction text not null constraint bsb_rental_handovers_direction_check check (direction in ('out', 'in')),
  meter numeric,
  fuel smallint,
  notes text,
  recorded_at timestamptz not null default now()
);
alter table "better_supabase"."rental_handovers" enable row level security;
grant select, delete on "better_supabase"."rental_handovers" to service_role;
create index bsb_rental_handovers_tenant_idx on "better_supabase"."rental_handovers" ("tenant_id");
create index bsb_rental_handovers_idx on "better_supabase"."rental_handovers" (rental_id, recorded_at);

-- Due event stamp columns so each reminder fires once (R8).
alter table "better_supabase"."rentals" add column pickup_reminded_at timestamptz;
alter table "better_supabase"."rentals" add column return_reminded_at timestamptz;
alter table "better_supabase"."rentals" add column overdue_emitted_at timestamptz;

-- Public availability read: returns availability and base rate, never the holder (R7).
create or replace function "better_supabase"."public_rental_availability"(
  tenant uuid,
  asset_id uuid default null,
  starts_at timestamptz default null,
  ends_at timestamptz default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'available', not exists (
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = public_rental_availability.tenant
        and (public_rental_availability.asset_id is null or x."asset_id" = public_rental_availability.asset_id)
        and x."status"::text in ('reserved', 'checked_out', 'option')
        and public_rental_availability.starts_at is not null
        and public_rental_availability.ends_at is not null
        and tstzrange(x."starts_at", x."ends_at", '[)') && tstzrange(public_rental_availability.starts_at, public_rental_availability.ends_at, '[)')
    )
  );
$$;
grant execute on function "better_supabase"."public_rental_availability"(uuid, uuid, timestamptz, timestamptz) to anon, authenticated, service_role;

-- Emits pickup reminder, return reminder and overdue events once per rental (R8).
create or replace function "better_supabase"."run_rental_due_events"(tenant uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if run_rental_due_events.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'running rental due events across tenants requires service_role' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_due_events.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to run rental due events' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
  end if;
  for v_row in
    update "better_supabase"."rentals" x
      set overdue_emitted_at = now()
      where x."status"::text = 'checked_out'
        and x."ends_at" < now()
        and x.overdue_emitted_at is null
        and (run_rental_due_events.tenant is null or x."tenant_id" = run_rental_due_events.tenant)
      returning x."id" as id, x."tenant_id" as tenant
  loop
    v_count := v_count + 1;
    perform "better_supabase".emit_event('rental.became_overdue', jsonb_build_object('organizationId', v_row.tenant, 'id', v_row.id), 'rentals/' || v_row.id::text, (v_row.tenant)::text, 'rental.became_overdue:' || v_row.id::text, 'better-supabase/rentals');
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."run_rental_due_events"(uuid) from public, anon;
grant execute on function "better_supabase"."run_rental_due_events"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."rental_rates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_rates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_rates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_rates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rentals" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rentals" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rentals" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rentals" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rental_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rental_periods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_periods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_periods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_periods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."rental_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."rentals"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.rentals deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"rental","event_prefix":"rental"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.rental_rates deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"rental_rate","event_prefix":"rental_rate"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block-data rentals
-- @bsb-hash sha256:3980c7aba2e1b504b60c9c95b2dbccacaa923c07e1c3060f6a3c311cf342abd0
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rentals', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block rentals@2 managed
-- @bsb-hash sha256:44981266d67f6e808189cf79eb905e2456a3ebbdfe8f71c178ec7c8a0990f222
-- Rentals of assets (vehicles, equipment, short-stay units) by the hour, day, night, week or month: rates with seasons, minimum stays and usage allowances, quotes and reservations held against overlap with a turnover buffer, maintenance blocks, check-out and check-in with meter and fuel readings, extras, and late, usage, fuel and damage charges posted on the ledger with the deposit applied, or invoiced every day, week or month through the invoices block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Rentals: assets rented by the hour, day, night, week or month at rates with
-- seasons and minimum stays, held against overlap with a turnover buffer,
-- checked out and in with meter and fuel readings, and charged on the ledger
-- with extras, late returns, usage past the allowance, fuel and damage, or
-- invoiced every day, week or month through the invoices block.

-- A price for renting one asset, or any asset of a kind, per unit of time.
-- quote_rental picks the cheapest rate that covers the period.
create table "app_private"."rental_rates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid references "better_supabase"."assets" ("id") on delete cascade,
  "asset_kind" text constraint bsb_rental_rates_asset_kind_check check ("asset_kind" is null or length("asset_kind") >= 1 and length("asset_kind") <= 100),
  "name" text not null constraint bsb_rental_rates_name_check check (length("name") >= 1 and length("name") <= 200),
  "unit" text not null constraint bsb_rental_rates_unit_check check ("unit" in ('hour', 'day', 'night', 'week', 'month')),
  -- Minor units of currency per unit (ADR 0037).
  "price" bigint not null constraint bsb_rental_rates_price_check check ("price" >= 0),
  "currency" char(3) not null constraint bsb_rental_rates_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The fewest units a rental at this rate pays for: a minimum stay.
  "min_units" integer not null default 1 constraint bsb_rental_rates_min_units_check check ("min_units" >= 1),
  -- A season: the rate applies to rentals that start in it.
  "season_from" date,
  "season_to" date,
  -- Usage included per unit, such as 200 km a day or 8 engine hours a day.
  "included_usage" numeric constraint bsb_rental_rates_included_usage_check check ("included_usage" is null or "included_usage" >= 0),
  "usage_unit" text constraint bsb_rental_rates_usage_unit_check check ("usage_unit" is null or "usage_unit" ~ '^[a-z][a-z0-9_]{0,40}$'),
  -- Per usage unit past the included usage.
  "overage_price" bigint not null default 0 constraint bsb_rental_rates_overage_price_check check ("overage_price" >= 0),
  -- Per started hour returned late, after grace_minutes.
  "late_price" bigint not null default 0 constraint bsb_rental_rates_late_price_check check ("late_price" >= 0),
  "grace_minutes" integer not null default 0 constraint bsb_rental_rates_grace_minutes_check check ("grace_minutes" >= 0),
  -- Per percentage point of fuel or charge missing on return.
  "fuel_price" bigint not null default 0 constraint bsb_rental_rates_fuel_price_check check ("fuel_price" >= 0),
  "deposit" bigint not null default 0 constraint bsb_rental_rates_deposit_check check ("deposit" >= 0),
  -- Time the asset stays unavailable after a rental, for cleaning or transport.
  "turnover_minutes" integer not null default 0 constraint bsb_rental_rates_turnover_minutes_check check ("turnover_minutes" >= 0),
  -- How a rental at this rate bills: once when it closes, or every day, week
  -- or month through the invoices block.
  "billing_interval" text not null default 'on_close' constraint bsb_rental_rates_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month')),
  "active" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_rental_rates_check check ("season_to" is null or "season_from" is null or "season_to" >= "season_from")
);
create index "rental_rates_tenant_idx" on "app_private"."rental_rates" ("tenant_id", "asset_kind");
create index "rental_rates_asset_idx" on "app_private"."rental_rates" ("asset_id") where "asset_id" is not null;
alter table "app_private"."rental_rates" enable row level security;
revoke all on "app_private"."rental_rates" from public, anon, authenticated;
grant select on "app_private"."rental_rates" to authenticated;
grant all on "app_private"."rental_rates" to service_role;
create policy bsb_rental_rates_read on "app_private"."rental_rates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- A rental of an asset to a party for a period, or a block that keeps the
-- asset off rent (maintenance, an owner's stay). Prices are copied from the
-- rate when the rental is made, so a later rate change leaves it alone.
create table "app_private"."rentals" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid not null references "better_supabase"."assets" ("id") on delete restrict,
  "kind" text not null default 'rental' constraint bsb_rentals_kind_check check ("kind" in ('rental', 'block')),
  -- The renter: a registered subject such as a contact. Null on a block.
  "party_type" text,
  "party_id" text,
  "title" text not null constraint bsb_rentals_title_check check (length("title") >= 1 and length("title") <= 200),
  "status" text not null default 'reserved' constraint bsb_rentals_status_check check ("status" in ('quote', 'reserved', 'checked_out', 'returned', 'closed', 'cancelled')),
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  "turnover_minutes" integer not null default 0 constraint bsb_rentals_turnover_minutes_check check ("turnover_minutes" >= 0),
  -- ends_at plus the turnover: the asset is held until then.
  "blocked_until" timestamptz not null,
  "rate_id" uuid references "app_private"."rental_rates" ("id") on delete set null,
  "unit" text constraint bsb_rentals_unit_check check ("unit" is null or "unit" in ('hour', 'day', 'night', 'week', 'month')),
  "units" integer constraint bsb_rentals_units_check check ("units" is null or "units" >= 1),
  "unit_price" bigint constraint bsb_rentals_unit_price_check check ("unit_price" is null or "unit_price" >= 0),
  "currency" char(3) constraint bsb_rentals_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$'),
  -- The usage included over the whole rental.
  "included_usage" numeric,
  "usage_unit" text,
  "overage_price" bigint not null default 0 constraint bsb_rentals_overage_price_check check ("overage_price" >= 0),
  "late_price" bigint not null default 0 constraint bsb_rentals_late_price_check check ("late_price" >= 0),
  "grace_minutes" integer not null default 0 constraint bsb_rentals_grace_minutes_check check ("grace_minutes" >= 0),
  "fuel_price" bigint not null default 0 constraint bsb_rentals_fuel_price_check check ("fuel_price" >= 0),
  "deposit" bigint not null default 0 constraint bsb_rentals_deposit_check check ("deposit" >= 0),
  "billing_interval" text not null default 'on_close' constraint bsb_rentals_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month')),
  -- The day billing periods count from, such as the 1st of the month; null
  -- counts from the start day.
  "billing_anchor" date,
  -- The end of the last period billed: the next run starts there.
  "billed_until" timestamptz,
  "checked_out_at" timestamptz,
  -- The meter (odometer, hour meter) and fuel or charge level, 0 to 100.
  "out_meter" numeric,
  "out_fuel" smallint constraint bsb_rentals_out_fuel_check check ("out_fuel" is null or "out_fuel" >= 0 and "out_fuel" <= 100),
  "out_notes" text constraint bsb_rentals_out_notes_check check ("out_notes" is null or length("out_notes") <= 4000),
  "returned_at" timestamptz,
  "in_meter" numeric,
  "in_fuel" smallint constraint bsb_rentals_in_fuel_check check ("in_fuel" is null or "in_fuel" >= 0 and "in_fuel" <= 100),
  "in_notes" text constraint bsb_rentals_in_notes_check check ("in_notes" is null or length("in_notes") <= 4000),
  "closed_at" timestamptz,
  "cancelled_at" timestamptz,
  "cancel_reason" text constraint bsb_rentals_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_rentals_check check ("ends_at" > "starts_at"),
  constraint bsb_rentals_check1 check ("kind" = 'rental' or "billing_interval" = 'on_close'),
  constraint bsb_rentals_check2 check ("blocked_until" >= "ends_at"),
  constraint bsb_rentals_check3 check ("kind" = 'block' or ("party_type" is not null and "party_id" is not null
    and "unit" is not null and "units" is not null and "unit_price" is not null and "currency" is not null))
);
create index "rentals_tenant_idx" on "app_private"."rentals" ("tenant_id", "status", "starts_at" desc);
create index "rentals_asset_idx" on "app_private"."rentals" ("asset_id", "starts_at");
create index "rentals_party_idx" on "app_private"."rentals" ("tenant_id", "party_type", "party_id");
create index "rentals_rate_idx" on "app_private"."rentals" ("rate_id") where "rate_id" is not null;
create index "rentals_billing_idx" on "app_private"."rentals" ("tenant_id", "billed_until")
  where "billing_interval" <> 'on_close' and "status" in ('checked_out', 'returned');
alter table "app_private"."rentals" enable row level security;
revoke all on "app_private"."rentals" from public, anon, authenticated;
grant select on "app_private"."rentals" to authenticated;
grant all on "app_private"."rentals" to service_role;
create policy bsb_rentals_read on "app_private"."rentals"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- What a rental charges: the base rent, extras, and the late, usage, fuel and
-- damage charges of the return. Lines post on the ledger when it closes.
create table "app_private"."rental_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rental_id" uuid not null references "app_private"."rentals" ("id") on delete cascade,
  "kind" text not null constraint bsb_rental_lines_kind_check check ("kind" in ('base', 'extra', 'late', 'usage', 'fuel', 'damage', 'cleaning', 'fee', 'discount')),
  "description" text not null constraint bsb_rental_lines_description_check check (length("description") >= 1 and length("description") <= 500),
  "quantity" numeric not null default 1 constraint bsb_rental_lines_quantity_check check ("quantity" > 0),
  "unit_price" bigint not null,
  "amount" bigint not null,
  "currency" char(3) not null,
  -- The ledger transaction the line posted in; null until the rental closes.
  "transaction_id" uuid,
  -- The invoice the line went on, for a rental billed every period.
  "invoice_id" uuid,
  "created_by" uuid,
  -- clock_timestamp, so the lines of one transaction keep their order.
  "created_at" timestamptz not null default clock_timestamp(),
  constraint bsb_rental_lines_check check (("kind" = 'discount') = ("amount" < 0) or "amount" = 0)
);
create index "rental_lines_created_idx" on "app_private"."rental_lines" ("rental_id", "created_at");
create index "rental_lines_tenant_idx" on "app_private"."rental_lines" ("tenant_id", "kind");
create index "rental_lines_transaction_idx" on "app_private"."rental_lines" ("transaction_id") where "transaction_id" is not null;
alter table "app_private"."rental_lines" enable row level security;
revoke all on "app_private"."rental_lines" from public, anon, authenticated;
grant select on "app_private"."rental_lines" to authenticated;
grant all on "app_private"."rental_lines" to service_role;
create policy bsb_rental_lines_read on "app_private"."rental_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- The periods a rental billed every day, week or month has invoiced, one row
-- each: a period bills once, and the rental's billed_until is the end of the
-- last one.
create table "app_private"."rental_periods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rental_id" uuid not null references "app_private"."rentals" ("id") on delete cascade,
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  -- The days the rental held the asset in the period, and the period's days.
  "days" integer not null constraint bsb_rental_periods_days_check check ("days" >= 0),
  "nominal_days" integer not null constraint bsb_rental_periods_nominal_days_check check ("nominal_days" >= 1),
  "amount" bigint not null constraint bsb_rental_periods_amount_check check ("amount" >= 0),
  "currency" char(3) not null,
  -- The draft invoice the period went on; null when it charged nothing.
  "invoice_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_rental_periods_check check ("ends_at" > "starts_at"),
  unique ("rental_id", "starts_at")
);
create index "rental_periods_tenant_idx" on "app_private"."rental_periods" ("tenant_id", "starts_at" desc);
create index "rental_periods_invoice_idx" on "app_private"."rental_periods" ("invoice_id") where "invoice_id" is not null;
alter table "app_private"."rental_periods" enable row level security;
revoke all on "app_private"."rental_periods" from public, anon, authenticated;
grant select on "app_private"."rental_periods" to authenticated;
grant all on "app_private"."rental_periods" to service_role;
create policy bsb_rental_periods_read on "app_private"."rental_periods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- Creates or updates a rate. item: { id (to update), assetId or assetKind
-- (a rate for one asset, or for every asset of a kind), name, unit (hour,
-- day, night, week, month), price, currency, minUnits, seasonFrom, seasonTo,
-- includedUsage, usageUnit, overagePrice, latePrice, graceMinutes, fuelPrice,
-- deposit, turnoverMinutes, active }. Money is minor units.
create or replace function "app_private"."save_rental_rate"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(save_rental_rate.item, '{}'::jsonb);
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
  v_asset uuid := nullif(v_item ->> 'assetId', '')::uuid;
  v_row "app_private"."rental_rates"%rowtype;
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_rental_rate.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if v_item ->> 'billingInterval' is not null and v_item ->> 'billingInterval' <> 'on_close' then
    raise exception 'billing every period needs the invoices block' using errcode = '22023', hint = 'RENTAL_BILLING_UNSUPPORTED';
  end if;
  if v_asset is not null and not exists (
    select 1 from "better_supabase"."assets" a where a."id" = v_asset and a."tenant_id" = save_rental_rate.tenant
  ) then
    raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_id is null then
    if v_asset is null and nullif(v_item ->> 'assetKind', '') is null then
      raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
    end if;
    insert into "app_private"."rental_rates" ("tenant_id", "asset_id", "asset_kind", "name", "unit", "price", "currency")
    values (save_rental_rate.tenant, v_asset, nullif(v_item ->> 'assetKind', ''),
      coalesce(nullif(trim(v_item ->> 'name'), ''), initcap(coalesce(v_item ->> 'unit', 'day')) || ' rate'),
      coalesce(v_item ->> 'unit', 'day'), (v_item ->> 'price')::bigint, v_item ->> 'currency')
    returning * into v_row;
    v_created := true;
  else
    select * into v_row from "app_private"."rental_rates" x where x."id" = v_id and x."tenant_id" = save_rental_rate.tenant for update;
    if not found then
      raise exception 'no such rental rate' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
    end if;
  end if;
  update "app_private"."rental_rates" x set
      "asset_id" = case when v_item ? 'assetId' then v_asset else x."asset_id" end,
      "asset_kind" = case when v_item ? 'assetKind' then nullif(v_item ->> 'assetKind', '') else x."asset_kind" end,
      "name" = coalesce(nullif(trim(v_item ->> 'name'), ''), x."name"),
      "unit" = coalesce(v_item ->> 'unit', x."unit"),
      "price" = coalesce((v_item ->> 'price')::bigint, x."price"),
      "currency" = coalesce(v_item ->> 'currency', x."currency"),
      "min_units" = coalesce((v_item ->> 'minUnits')::integer, x."min_units"),
      "season_from" = case when v_item ? 'seasonFrom' then (v_item ->> 'seasonFrom')::date else x."season_from" end,
      "season_to" = case when v_item ? 'seasonTo' then (v_item ->> 'seasonTo')::date else x."season_to" end,
      "included_usage" = case when v_item ? 'includedUsage' then (v_item ->> 'includedUsage')::numeric else x."included_usage" end,
      "usage_unit" = case when v_item ? 'usageUnit' then nullif(v_item ->> 'usageUnit', '') else x."usage_unit" end,
      "overage_price" = coalesce((v_item ->> 'overagePrice')::bigint, x."overage_price"),
      "late_price" = coalesce((v_item ->> 'latePrice')::bigint, x."late_price"),
      "grace_minutes" = coalesce((v_item ->> 'graceMinutes')::integer, x."grace_minutes"),
      "fuel_price" = coalesce((v_item ->> 'fuelPrice')::bigint, x."fuel_price"),
      "deposit" = coalesce((v_item ->> 'deposit')::bigint, x."deposit"),
      "turnover_minutes" = coalesce((v_item ->> 'turnoverMinutes')::integer, x."turnover_minutes"),
      "billing_interval" = coalesce(v_item ->> 'billingInterval', x."billing_interval"),
      "active" = coalesce((v_item ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_row."asset_id" is null and v_row."asset_kind" is null then
    raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind",
      'name', v_row."name", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'minUnits', v_row."min_units",
      'seasonFrom', v_row."season_from", 'seasonTo', v_row."season_to", 'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit",
      'overagePrice', v_row."overage_price"::text, 'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes",
      'fuelPrice', v_row."fuel_price"::text, 'deposit', v_row."deposit"::text, 'turnoverMinutes', v_row."turnover_minutes",
      'billingInterval', v_row."billing_interval", 'active', v_row."active", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation or not_null_violation then
    raise exception 'a rate needs a unit of hour, day, night, week or month, a price of zero or more, a currency code and valid dates and amounts' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
end;
$$;
revoke execute on function "app_private"."save_rental_rate"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."save_rental_rate"(uuid, jsonb) to authenticated, service_role;

-- The organization's rates: those of one asset and of its kind when asset_id
-- is given, active ones only unless include_inactive.
create or replace function "app_private"."list_rental_rates"(tenant uuid, asset_id uuid default null, include_inactive boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rental_rates.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_rental_rates.asset_id is not null then
    select a."kind" into v_kind from "better_supabase"."assets" a
      where a."id" = list_rental_rates.asset_id and a."tenant_id" = list_rental_rates.tenant;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'assetKind', x."asset_kind",
      'name', x."name", 'unit', x."unit", 'price', x."price"::text, 'currency', x."currency", 'minUnits', x."min_units",
      'seasonFrom', x."season_from", 'seasonTo', x."season_to", 'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit",
      'overagePrice', x."overage_price"::text, 'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes",
      'fuelPrice', x."fuel_price"::text, 'deposit', x."deposit"::text, 'turnoverMinutes', x."turnover_minutes",
      'billingInterval', x."billing_interval", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."asset_kind" nulls first, x."unit", x."price"), '[]'::jsonb)
    from "app_private"."rental_rates" x
    where x."tenant_id" = list_rental_rates.tenant
      and (coalesce(list_rental_rates.include_inactive, false) or x."active")
      and (list_rental_rates.asset_id is null or x."asset_id" = list_rental_rates.asset_id
        or (x."asset_id" is null and x."asset_kind" = v_kind))
  );
end;
$$;
revoke execute on function "app_private"."list_rental_rates"(uuid, uuid, boolean) from public, anon;
grant execute on function "app_private"."list_rental_rates"(uuid, uuid, boolean) to authenticated, service_role;

-- Prices renting an asset from starts_at to ends_at without checking the
-- caller: the given rate, or else the active rate whose season holds the
-- start day in the block's time zone: the asset's own before its kind's, a seasonal rate before one
-- for the whole year, then the cheapest. Modules call it; it isn't granted
-- to anyone.
create or replace function "app_private"."rental_price"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_rate "app_private"."rental_rates"%rowtype;
  v_units integer;
begin
  select a."kind" into v_kind from "better_supabase"."assets" a
    where a."id" = rental_price.asset_id and a."tenant_id" = rental_price.tenant;
  select q.* into v_rate
  from "app_private"."rental_rates" q
  where q."tenant_id" = rental_price.tenant and q."active"
    and (q."asset_id" = rental_price.asset_id or (q."asset_id" is null and q."asset_kind" = v_kind))
    and (rental_price.rate_id is null or q."id" = rental_price.rate_id)
    and (rental_price.rate_id is not null or (
      (q."season_from" is null or q."season_from" <= (rental_price.starts_at at time zone 'UTC')::date)
      and (q."season_to" is null or q."season_to" >= (rental_price.starts_at at time zone 'UTC')::date)))
  order by (q."asset_id" is null), (q."season_from" is null and q."season_to" is null),
    greatest((case q."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, q."min_units") * q."price",
    q."id"
  limit 1;
  if not found then
    return null;
  end if;
  v_units := greatest((case v_rate."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, v_rate."min_units");
  return jsonb_build_object('rateId', v_rate."id", 'rateName', v_rate."name", 'unit', v_rate."unit", 'units', v_units,
    'unitPrice', v_rate."price"::text, 'amount', (v_units * v_rate."price")::text, 'currency', v_rate."currency",
    'includedUsage', (v_rate."included_usage" * v_units)::text, 'usageUnit', v_rate."usage_unit",
    'overagePrice', v_rate."overage_price"::text, 'latePrice', v_rate."late_price"::text, 'graceMinutes', v_rate."grace_minutes",
    'fuelPrice', v_rate."fuel_price"::text, 'deposit', v_rate."deposit"::text, 'turnoverMinutes', v_rate."turnover_minutes",
    'billingInterval', v_rate."billing_interval");
end;
$$;
revoke execute on function "app_private"."rental_price"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;

-- The price of renting an asset for a period, as rental_price picks it, and
-- whether the asset is free then.
create or replace function "app_private"."quote_rental"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_quote jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_rental.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if quote_rental.starts_at is null or quote_rental.ends_at is null or quote_rental.ends_at <= quote_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "app_private"."rental_price"(quote_rental.tenant, quote_rental.asset_id, quote_rental.starts_at, quote_rental.ends_at, quote_rental.rate_id);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  return v_quote || jsonb_build_object('available', not exists (
      select 1 from "app_private"."rentals" o
      where o."asset_id" = quote_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(quote_rental.starts_at, quote_rental.ends_at + make_interval(mins => (v_quote ->> 'turnoverMinutes')::integer), '[)')));
end;
$$;
revoke execute on function "app_private"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon;
grant execute on function "app_private"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) to authenticated, service_role;

-- The assets (of one kind, or any) that are not retired and that no rental
-- or block holds from starts_at to ends_at, by name.
create or replace function "app_private"."list_available_rental_assets"(tenant uuid, kind text, starts_at timestamptz, ends_at timestamptz, page_size integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_available_rental_assets.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_available_rental_assets.starts_at is null or list_available_rental_assets.ends_at is null
    or list_available_rental_assets.ends_at <= list_available_rental_assets.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'name', q."name", 'kind', q."kind") order by q."name"), '[]'::jsonb)
    from (
      select a.* from "better_supabase"."assets" a
      where a."tenant_id" = list_available_rental_assets.tenant
        and a."retired_at" is null and a."status" in ('active', 'maintenance')
        and (list_available_rental_assets.kind is null or a."kind" = list_available_rental_assets.kind)
        and not exists (
      select 1 from "app_private"."rentals" o
      where o."asset_id" = a."id" and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(list_available_rental_assets.starts_at, list_available_rental_assets.ends_at, '[)'))
      order by a."name"
      limit least(greatest(coalesce(list_available_rental_assets.page_size, 100), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "app_private"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) from public, anon;
grant execute on function "app_private"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) to authenticated, service_role;

-- Rents an asset to a party (a registered subject) from starts_at to ends_at.
-- options: { rateId, unitPrice (overrides the rate's price), deposit,
-- turnoverMinutes, title, metadata, quote (true: a quote that holds nothing
-- until confirm_rental) }. A reservation fails with RENTAL_OVERLAP while
-- another rental or block holds the asset. fields: the extra columns to set.

create or replace function "app_private"."create_rental"(tenant uuid, asset_id uuid, party_type text, party_id text, starts_at timestamptz, ends_at timestamptz, options jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(create_rental.options, '{}'::jsonb);
  v_quote jsonb;
  v_asset text;
  v_row "app_private"."rentals"%rowtype;
  v_line "app_private"."rental_lines"%rowtype;
  v_turnover integer;
  v_price bigint;
  v_billing text;
  v_anchor date;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_rental.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  select a."name" into v_asset from "better_supabase"."assets" a
    where a."id" = create_rental.asset_id and a."tenant_id" = create_rental.tenant and a."retired_at" is null;
  if not found then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if create_rental.party_type is null or create_rental.party_id is null
    or not false then
    raise exception 'the renter is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_PARTY_INVALID';
  end if;
  if create_rental.starts_at is null or create_rental.ends_at is null or create_rental.ends_at <= create_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "app_private"."rental_price"(create_rental.tenant, create_rental.asset_id, create_rental.starts_at, create_rental.ends_at, nullif(v_options ->> 'rateId', '')::uuid);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  v_price := coalesce((v_options ->> 'unitPrice')::bigint, (v_quote ->> 'unitPrice')::bigint);
  v_turnover := coalesce((v_options ->> 'turnoverMinutes')::integer, (v_quote ->> 'turnoverMinutes')::integer);
  if v_price < 0 or v_turnover < 0 or coalesce((v_options ->> 'deposit')::bigint, 0) < 0 then
    raise exception 'prices, deposits and turnover are zero or more' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  v_billing := coalesce(nullif(v_options ->> 'billingInterval', ''), v_quote ->> 'billingInterval', 'on_close');
  if v_billing is not null and v_billing <> 'on_close' then
    raise exception 'billing every period needs the invoices block' using errcode = '22023', hint = 'RENTAL_BILLING_UNSUPPORTED';
  end if;
  begin
    v_anchor := nullif(v_options ->> 'billingAnchor', '')::date;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'billingAnchor is a date' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end;
  if v_anchor is not null and (v_billing = 'on_close' or v_anchor > (create_rental.starts_at at time zone 'UTC')::date) then
    raise exception 'billingAnchor is a day on or before the start of a rental billed every period' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || create_rental.asset_id::text, 0));
  if not coalesce((v_options ->> 'quote')::boolean, false) and exists (
      select 1 from "app_private"."rentals" o
      where o."asset_id" = create_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(create_rental.starts_at, create_rental.ends_at + make_interval(mins => v_turnover), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "app_private"."rentals" ("tenant_id", "asset_id", "kind", "party_type", "party_id", "title", "status",
    "starts_at", "ends_at", "turnover_minutes", "blocked_until", "rate_id", "unit", "units", "unit_price",
    "currency", "included_usage", "usage_unit", "overage_price", "late_price", "grace_minutes", "fuel_price",
    "deposit", "billing_interval", "billing_anchor", "metadata", "created_by")
  values (create_rental.tenant, create_rental.asset_id, 'rental', create_rental.party_type, create_rental.party_id,
    coalesce(nullif(trim(v_options ->> 'title'), ''), left(v_asset, 190) || ' rental'),
    case when coalesce((v_options ->> 'quote')::boolean, false) then 'quote' else 'reserved' end,
    create_rental.starts_at, create_rental.ends_at, v_turnover, create_rental.ends_at + make_interval(mins => v_turnover),
    (v_quote ->> 'rateId')::uuid, v_quote ->> 'unit', (v_quote ->> 'units')::integer, v_price, v_quote ->> 'currency',
    (v_quote ->> 'includedUsage')::numeric, v_quote ->> 'usageUnit', (v_quote ->> 'overagePrice')::bigint, (v_quote ->> 'latePrice')::bigint,
    (v_quote ->> 'graceMinutes')::integer, (v_quote ->> 'fuelPrice')::bigint,
    coalesce((v_options ->> 'deposit')::bigint, (v_quote ->> 'deposit')::bigint), v_billing, v_anchor,
    coalesce(v_options -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_row;
  null;
  insert into "app_private"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'base', (v_quote ->> 'rateName'), v_row."units", v_row."unit_price", v_row."units" * v_row."unit_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "app_private"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- Keeps an asset off rent from starts_at to ends_at, for maintenance, a
-- repair or an owner's stay. Fails with RENTAL_OVERLAP while a rental holds it.
create or replace function "app_private"."block_rental_asset"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."rentals"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', block_rental_asset.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."assets" a where a."id" = block_rental_asset.asset_id and a."tenant_id" = block_rental_asset.tenant) then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if block_rental_asset.starts_at is null or block_rental_asset.ends_at is null or block_rental_asset.ends_at <= block_rental_asset.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || block_rental_asset.asset_id::text, 0));
  if exists (
      select 1 from "app_private"."rentals" o
      where o."asset_id" = block_rental_asset.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(block_rental_asset.starts_at, block_rental_asset.ends_at, '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "app_private"."rentals" ("tenant_id", "asset_id", "kind", "title", "status", "starts_at", "ends_at", "blocked_until", "created_by")
  values (block_rental_asset.tenant, block_rental_asset.asset_id, 'block', coalesce(left(nullif(trim(block_rental_asset.reason), ''), 200), 'Blocked'),
    'reserved', block_rental_asset.starts_at, block_rental_asset.ends_at, block_rental_asset.ends_at, auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) from public, anon;
grant execute on function "app_private"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) to authenticated, service_role;

-- Turns a quote into a reservation that holds the asset.
-- @bsb-human-only
create or replace function "app_private"."confirm_rental"(rental_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."rentals"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rentals" x where x."id" = confirm_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" <> 'quote' then
    raise exception 'only a quote can be confirmed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if exists (
      select 1 from "app_private"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", v_row."blocked_until", '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  update "app_private"."rentals" x set "status" = 'reserved', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."confirm_rental"(uuid) from public, anon;
grant execute on function "app_private"."confirm_rental"(uuid) to authenticated, service_role;

-- Moves the end of a quote, reservation, rental on the road or block. The
-- base charge is priced again at the rental's unit and price, and the usage
-- allowance grows with it. Fails with RENTAL_OVERLAP when the new period
-- runs into another rental or block.
create or replace function "app_private"."extend_rental"(rental_id uuid, ends_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."rentals"%rowtype;
  v_units integer;
  v_per numeric;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rentals" x where x."id" = extend_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved', 'checked_out') then
    raise exception 'only a quote, a reservation or a rental on the road can be extended' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if extend_rental.ends_at is null or extend_rental.ends_at <= v_row."starts_at" then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  if extend_rental.ends_at < v_row."billed_until" then
    raise exception 'a rental can''t end before the periods it has billed' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if v_row."status" <> 'quote' and exists (
      select 1 from "app_private"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", extend_rental.ends_at + make_interval(mins => v_row."turnover_minutes"), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  if v_row."kind" = 'rental' then
    v_per := v_row."included_usage" / v_row."units";
    v_units := greatest((case v_row."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (extend_rental.ends_at - v_row."starts_at")) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer + (case when (v_row."starts_at" at time zone 'UTC') + make_interval(months => (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer) < (extend_rental.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0)) end)::integer,
      coalesce((select q."min_units" from "app_private"."rental_rates" q where q."id" = v_row."rate_id"), 1));
    update "app_private"."rental_lines" y set "quantity" = v_units, "amount" = v_units * y."unit_price"
      where y."rental_id" = v_row."id" and y."kind" = 'base' and y."transaction_id" is null;
  end if;
  update "app_private"."rentals" x set "ends_at" = extend_rental.ends_at,
      "blocked_until" = extend_rental.ends_at + make_interval(mins => x."turnover_minutes"),
      "units" = coalesce(v_units, x."units"),
      "included_usage" = case when v_per is null then x."included_usage" else v_per * v_units end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."extend_rental"(uuid, timestamptz) from public, anon;
grant execute on function "app_private"."extend_rental"(uuid, timestamptz) to authenticated, service_role;

-- Hands a reserved asset to the renter. handover: { at (default now), meter,
-- fuel (0 to 100), notes }. A meter reading in the rate's usage unit is also
-- stored on the asset. The deposit is received on the rental's deposit
-- account and stays there until the rental closes.
create or replace function "app_private"."check_out_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."rentals"%rowtype;
  v_handover jsonb := coalesce(check_out_rental.handover, '{}'::jsonb);
  v_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rentals" x where x."id" = check_out_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'reserved' then
    raise exception 'only a reserved rental can be checked out' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_out"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    update "app_private"."rentals" x set "status" = 'checked_out', "checked_out_at" = v_at,
        "out_meter" = (v_handover ->> 'meter')::numeric, "out_fuel" = (v_handover ->> 'fuel')::smallint,
        "out_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."out_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."out_meter", v_at, 'rental check-out');
  end if;
  if v_row."deposit" > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', v_row."deposit"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_row."deposit"))),
        'rentals', v_row."id"::text, 'Deposit received', 'rentals.deposit:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit', memo_params => '{}'::jsonb);
  end if;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_out"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."check_out_rental"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."check_out_rental"(uuid, jsonb) to authenticated, service_role;

-- Takes the asset back. handover: { at (default now), meter, fuel, notes,
-- damages: [{ description, amount }] }. It adds a late charge per started
-- hour past ends_at and the grace minutes, a usage charge past the included
-- usage, a fuel charge per point below the level it left with, and a line
-- per damage. The rental then waits for close_rental.
create or replace function "app_private"."check_in_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."rentals"%rowtype;
  v_line "app_private"."rental_lines"%rowtype;
  v_handover jsonb := coalesce(check_in_rental.handover, '{}'::jsonb);
  v_at timestamptz;
  v_hours integer;
  v_over numeric;
  v_damage jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rentals" x where x."id" = check_in_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'checked_out' then
    raise exception 'only a rental on the road can be checked in' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_in"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    if v_at < v_row."checked_out_at" then
      raise exception 'a return comes after the check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    update "app_private"."rentals" x set "status" = 'returned', "returned_at" = v_at,
        "in_meter" = (v_handover ->> 'meter')::numeric, "in_fuel" = (v_handover ->> 'fuel')::smallint,
        "in_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."in_meter" is not null and v_row."out_meter" is not null and v_row."in_meter" < v_row."out_meter" then
    raise exception 'the meter reads less than at check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end if;
  if v_row."in_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."in_meter", v_at, 'rental check-in');
  end if;
  if v_row."late_price" > 0 and v_at > v_row."ends_at" + make_interval(mins => v_row."grace_minutes") then
    v_hours := ceil(extract(epoch from (v_at - v_row."ends_at")) / 3600.0)::integer;
    insert into "app_private"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'late', 'Late return: ' || v_hours || ' h', v_hours, v_row."late_price", v_hours * v_row."late_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  v_over := v_row."in_meter" - v_row."out_meter" - coalesce(v_row."included_usage", 0);
  if v_row."overage_price" > 0 and v_row."included_usage" is not null and v_over > 0 then
    insert into "app_private"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'usage', 'Usage past the allowance: ' || v_over || ' ' || coalesce(v_row."usage_unit", ''), v_over, v_row."overage_price", round(v_over * v_row."overage_price")::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  if v_row."fuel_price" > 0 and v_row."in_fuel" < v_row."out_fuel" then
    insert into "app_private"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fuel', 'Refuel: ' || (v_row."out_fuel" - v_row."in_fuel") || ' points', v_row."out_fuel" - v_row."in_fuel", v_row."fuel_price", (v_row."out_fuel" - v_row."in_fuel") * v_row."fuel_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  for v_damage in select * from jsonb_array_elements(case when jsonb_typeof(v_handover -> 'damages') = 'array' then v_handover -> 'damages' else '[]'::jsonb end) loop
    if nullif(trim(v_damage ->> 'description'), '') is null or coalesce((v_damage ->> 'amount')::bigint, -1) < 0 then
      raise exception 'a damage has a description and an amount of zero or more' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    insert into "app_private"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'damage', left(trim(v_damage ->> 'description'), 500), 1, (v_damage ->> 'amount')::bigint, (v_damage ->> 'amount')::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end loop;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_in"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."check_in_rental"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."check_in_rental"(uuid, jsonb) to authenticated, service_role;

-- Adds a charge to an open rental: kind is extra (a child seat, a trailer,
-- linen), cleaning, damage, fee or discount. unit_price is minor units; a
-- discount takes a positive price and subtracts it.
create or replace function "app_private"."add_rental_line"(rental_id uuid, kind text, description text, quantity numeric default 1, unit_price bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."rentals"%rowtype;
  v_line "app_private"."rental_lines"%rowtype;
  v_quantity numeric := coalesce(add_rental_line.quantity, 1);
  v_price bigint := coalesce(add_rental_line.unit_price, 0);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rentals" x where x."id" = add_rental_line.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" in ('closed', 'cancelled') then
    raise exception 'a closed or cancelled rental takes no more charges' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if add_rental_line.kind is null or add_rental_line.kind not in ('extra', 'cleaning', 'damage', 'fee', 'discount') then
    raise exception 'a charge is an extra, cleaning, damage, fee or discount' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if nullif(trim(add_rental_line.description), '') is null or v_quantity <= 0 or v_price < 0 then
    raise exception 'a charge has a description, a quantity above zero and a price of zero or more' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if add_rental_line.kind = 'discount' then
    v_price := -v_price;
  end if;
  insert into "app_private"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", add_rental_line.kind, left(trim(add_rental_line.description), 500), v_quantity, v_price, round(v_quantity * v_price)::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  return jsonb_build_object('id', v_line."id", 'organizationId', v_line."tenant_id", 'rentalId', v_line."rental_id", 'kind', v_line."kind",
      'description', v_line."description", 'quantity', v_line."quantity"::text, 'unitPrice', v_line."unit_price"::text,
      'amount', v_line."amount"::text, 'currency', v_line."currency", 'transactionId', v_line."transaction_id", 'invoiceId', v_line."invoice_id",
      'createdBy', v_line."created_by", 'createdAt', v_line."created_at");
end;
$$;
revoke execute on function "app_private"."add_rental_line"(uuid, text, text, numeric, bigint) from public, anon;
grant execute on function "app_private"."add_rental_line"(uuid, text, text, numeric, bigint) to authenticated, service_role;

-- Closes a returned rental: the charges not yet posted move to the renter's
-- receivable against rental income in one transaction, the deposit pays what
-- it can of the balance when apply_deposit, and the rest of the deposit goes
-- back to the renter.
-- @bsb-human-only
create or replace function "app_private"."close_rental"(rental_id uuid, apply_deposit boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."rentals"%rowtype;
  v_total bigint;
  v_tx uuid;
  v_held bigint;
  v_apply bigint := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rentals" x where x."id" = close_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'returned' then
    raise exception 'only a returned rental can be closed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0) into v_total from "app_private"."rental_lines" y
    where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  if v_total < 0 then
    raise exception 'the discounts are more than the charges' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if v_total > 0 then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_total),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_total))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.charge:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "app_private"."rental_lines" y set "transaction_id" = v_tx where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  end if;
  v_held := (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0));
  if v_held > 0 then
    if coalesce(close_rental.apply_deposit, true) then
      v_apply := least(v_held, greatest(coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0), 0));
    end if;
    if v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_applied',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_apply))),
        'rentals', v_row."id"::text, 'Deposit applied', 'rentals.deposit_applied:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_applied', memo_params => '{}'::jsonb);
    end if;
    if v_held - v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_refund',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_held - v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_held - v_apply))),
        'rentals', v_row."id"::text, 'Deposit refunded', 'rentals.deposit_refund:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_refund', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "app_private"."rentals" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."close_rental"(uuid, boolean) from public, anon;
grant execute on function "app_private"."close_rental"(uuid, boolean) to authenticated, service_role;

-- Cancels a quote, reservation or block, which frees the asset. A fee (minor
-- units) is charged to the renter's receivable at once.
create or replace function "app_private"."cancel_rental"(rental_id uuid, reason text default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."rentals"%rowtype;
  v_line "app_private"."rental_lines"%rowtype;
  v_fee bigint := coalesce(cancel_rental.fee, 0);
  v_tx uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."rentals" x where x."id" = cancel_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved') then
    raise exception 'only a quote, a reservation or a block can be cancelled' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_fee < 0 or (v_fee > 0 and v_row."kind" = 'block') then
    raise exception 'a cancellation fee is zero or more, and a block has none' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  if v_fee > 0 then
    insert into "app_private"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fee', 'Cancellation fee', 1, v_fee, v_fee, v_row."currency", auth.uid())
    returning * into v_line;
    null;
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_fee))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.cancellation:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "app_private"."rental_lines" y set "transaction_id" = v_tx where y."id" = v_line."id";
  end if;
  update "app_private"."rentals" x set "status" = 'cancelled', "cancelled_at" = now(),
      "cancel_reason" = nullif(trim(cancel_rental.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."cancel_rental"(uuid, text, bigint) from public, anon;
grant execute on function "app_private"."cancel_rental"(uuid, text, bigint) to authenticated, service_role;

-- Records a payment from the renter against the rental's receivable. With a
-- reference a second call returns the first payment.
create or replace function "app_private"."record_rental_payment"(rental_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."rentals"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "app_private"."rentals" x where x."id" = record_rental_payment.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if record_rental_payment.amount is null or record_rental_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'RENTAL_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_rental_payment.reference), '') is not null
    then 'rentals.payment:' || v_row."id"::text || ':' || trim(record_rental_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', record_rental_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -record_rental_payment.amount)),
      'rentals', v_row."id"::text, 'Rental payment', v_key, record_rental_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('rentalId', v_row."id", 'reference', nullif(trim(record_rental_payment.reference), ''))),
      memo_key => 'rental.payment', memo_params => '{}'::jsonb);
    null;
  end if;
  return jsonb_build_object('transactionId', v_tx, 'rentalId', v_row."id", 'amount', record_rental_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "app_private"."record_rental_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "app_private"."record_rental_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

create or replace function "app_private"."get_rental"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."rentals"%rowtype;
begin
  select * into v_row from "app_private"."rentals" x where x."id" = get_rental.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "app_private"."get_rental"(uuid) from public, anon;
grant execute on function "app_private"."get_rental"(uuid) to authenticated, service_role;

-- Rentals and blocks, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), from and to (the ones that
-- hold the asset in that window, for a calendar), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "app_private"."list_rentals"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rentals.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_from timestamptz;
  v_to timestamptz;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rentals.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  begin
    v_from := (v_filters ->> 'from')::timestamptz;
    v_to := (v_filters ->> 'to')::timestamptz;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'from and to are timestamps' using errcode = '22023', hint = 'RENTAL_INVALID';
  end;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind', 'assetId') then
      raise exception 'facet is one of status, kind, assetId' using errcode = '22023', hint = 'RENTAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text when 'assetId' then (x."asset_id")::text end) as v
      from "app_private"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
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
      select 1 from "app_private"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsAt', 'createdAt') then
    raise exception 'sort is one of startsAt, createdAt' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "app_private"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "app_private"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "app_private"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_rentals"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_rentals"(uuid, jsonb) to authenticated, service_role;

-- A rental's charges, oldest first.
create or replace function "app_private"."list_rental_lines"(rental_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_row "app_private"."rentals"%rowtype;
begin
  select * into v_row from "app_private"."rentals" x where x."id" = list_rental_lines.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'rentalId', y."rental_id", 'kind', y."kind",
      'description', y."description", 'quantity', y."quantity"::text, 'unitPrice', y."unit_price"::text,
      'amount', y."amount"::text, 'currency', y."currency", 'transactionId', y."transaction_id", 'invoiceId', y."invoice_id",
      'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb)
    from "app_private"."rental_lines" y where y."rental_id" = v_row."id");
end; $$;
revoke execute on function "app_private"."list_rental_lines"(uuid) from public, anon;
grant execute on function "app_private"."list_rental_lines"(uuid) to authenticated, service_role;

-- The periods a rental billed every day, week or month has invoiced, oldest
-- first.
create or replace function "app_private"."list_rental_periods"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."rentals"%rowtype;
begin
  select * into v_row from "app_private"."rentals" x where x."id" = list_rental_periods.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'organizationId', p."tenant_id", 'rentalId', p."rental_id",
      'periodStart', p."starts_at", 'periodEnd', p."ends_at", 'days', p."days", 'nominalDays', p."nominal_days",
      'amount', p."amount"::text, 'currency', p."currency", 'invoiceId', p."invoice_id",
      'createdBy', p."created_by", 'createdAt', p."created_at") order by p."starts_at"), '[]'::jsonb)
    from "app_private"."rental_periods" p where p."rental_id" = v_row."id"
  );
end;
$$;
revoke execute on function "app_private"."list_rental_periods"(uuid) from public, anon;
grant execute on function "app_private"."list_rental_periods"(uuid) to authenticated, service_role;

-- Without the invoices block no rental bills every period, so a run invoices
-- nothing.
create or replace function "app_private"."run_rental_billing"(tenant uuid, as_of date default null, pro_forma boolean default false, only_rental uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_billing.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  return jsonb_build_object('proForma', coalesce(run_rental_billing.pro_forma, false),
    'asOf', coalesce(run_rental_billing.as_of, current_date), 'invoices', '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."run_rental_billing"(uuid, date, boolean, uuid) from public, anon;
grant execute on function "app_private"."run_rental_billing"(uuid, date, boolean, uuid) to authenticated, service_role;

-- Catalog extras attachable to a rental with per_rental, per_unit or per_person_per_unit rules (R2).
create table "app_private"."rental_extras" (
  id uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  variant_id uuid not null,
  rule text not null default 'per_rental' constraint bsb_rental_extras_rule_check check (rule in ('per_rental', 'per_unit', 'per_person_per_unit')),
  unit_price bigint not null default 0,
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table "app_private"."rental_extras" enable row level security;
grant select, delete on "app_private"."rental_extras" to service_role;
create index bsb_rental_extras_tenant_idx on "app_private"."rental_extras" ("tenant_id");

-- Structured handover records (out or in) serving as attachment subjects for photos (R4).
create table "app_private"."rental_handovers" (
  id uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  rental_id uuid not null,
  direction text not null constraint bsb_rental_handovers_direction_check check (direction in ('out', 'in')),
  meter numeric,
  fuel smallint,
  notes text,
  recorded_at timestamptz not null default now()
);
alter table "app_private"."rental_handovers" enable row level security;
grant select, delete on "app_private"."rental_handovers" to service_role;
create index bsb_rental_handovers_tenant_idx on "app_private"."rental_handovers" ("tenant_id");
create index bsb_rental_handovers_idx on "app_private"."rental_handovers" (rental_id, recorded_at);

-- Due event stamp columns so each reminder fires once (R8).
alter table "app_private"."rentals" add column pickup_reminded_at timestamptz;
alter table "app_private"."rentals" add column return_reminded_at timestamptz;
alter table "app_private"."rentals" add column overdue_emitted_at timestamptz;

-- Public availability read: returns availability and base rate, never the holder (R7).
create or replace function "app_private"."public_rental_availability"(
  tenant uuid,
  asset_id uuid default null,
  starts_at timestamptz default null,
  ends_at timestamptz default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'available', not exists (
      select 1 from "app_private"."rentals" x
      where x."tenant_id" = public_rental_availability.tenant
        and (public_rental_availability.asset_id is null or x."asset_id" = public_rental_availability.asset_id)
        and x."status"::text in ('reserved', 'checked_out', 'option')
        and public_rental_availability.starts_at is not null
        and public_rental_availability.ends_at is not null
        and tstzrange(x."starts_at", x."ends_at", '[)') && tstzrange(public_rental_availability.starts_at, public_rental_availability.ends_at, '[)')
    )
  );
$$;
grant execute on function "app_private"."public_rental_availability"(uuid, uuid, timestamptz, timestamptz) to anon, authenticated, service_role;

-- Emits pickup reminder, return reminder and overdue events once per rental (R8).
create or replace function "app_private"."run_rental_due_events"(tenant uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if run_rental_due_events.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'running rental due events across tenants requires service_role' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_due_events.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to run rental due events' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
  end if;
  for v_row in
    update "app_private"."rentals" x
      set overdue_emitted_at = now()
      where x."status"::text = 'checked_out'
        and x."ends_at" < now()
        and x.overdue_emitted_at is null
        and (run_rental_due_events.tenant is null or x."tenant_id" = run_rental_due_events.tenant)
      returning x."id" as id, x."tenant_id" as tenant
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "app_private"."run_rental_due_events"(uuid) from public, anon;
grant execute on function "app_private"."run_rental_due_events"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."rental_rates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."rental_rates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."rental_rates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."rental_rates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."rentals" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."rentals" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."rentals" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."rentals" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."rental_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."rental_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."rental_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."rental_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."rental_periods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."rental_periods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."rental_periods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."rental_periods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."rental_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."rentals"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block-data rentals
-- @bsb-hash sha256:3980c7aba2e1b504b60c9c95b2dbccacaa923c07e1c3060f6a3c311cf342abd0
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rentals', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block rentals@2 managed
-- @bsb-hash sha256:767eb1134cbbce26c9bc52e2c0ba198b78927295889a8b0d61aa15643a6fedd9
-- Rentals of assets (vehicles, equipment, short-stay units) by the hour, day, night, week or month: rates with seasons, minimum stays and usage allowances, quotes and reservations held against overlap with a turnover buffer, maintenance blocks, check-out and check-in with meter and fuel readings, extras, and late, usage, fuel and damage charges posted on the ledger with the deposit applied, or invoiced every day, week or month through the invoices block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Rentals: assets rented by the hour, day, night, week or month at rates with
-- seasons and minimum stays, held against overlap with a turnover buffer,
-- checked out and in with meter and fuel readings, and charged on the ledger
-- with extras, late returns, usage past the allowance, fuel and damage, or
-- invoiced every day, week or month through the invoices block.

-- A price for renting one asset, or any asset of a kind, per unit of time.
-- quote_rental picks the cheapest rate that covers the period.
create table "better_supabase"."rental_rates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid references "better_supabase"."assets" ("id") on delete cascade,
  "asset_kind" text constraint bsb_rental_rates_asset_kind_check check ("asset_kind" is null or length("asset_kind") >= 1 and length("asset_kind") <= 100),
  "name" text not null constraint bsb_rental_rates_name_check check (length("name") >= 1 and length("name") <= 200),
  "unit" text not null constraint bsb_rental_rates_unit_check check ("unit" in ('hour', 'day', 'night', 'week', 'month')),
  -- Minor units of currency per unit (ADR 0037).
  "price" bigint not null constraint bsb_rental_rates_price_check check ("price" >= 0),
  "currency" char(3) not null constraint bsb_rental_rates_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The fewest units a rental at this rate pays for: a minimum stay.
  "min_units" integer not null default 1 constraint bsb_rental_rates_min_units_check check ("min_units" >= 1),
  -- A season: the rate applies to rentals that start in it.
  "season_from" date,
  "season_to" date,
  -- Usage included per unit, such as 200 km a day or 8 engine hours a day.
  "included_usage" numeric constraint bsb_rental_rates_included_usage_check check ("included_usage" is null or "included_usage" >= 0),
  "usage_unit" text constraint bsb_rental_rates_usage_unit_check check ("usage_unit" is null or "usage_unit" ~ '^[a-z][a-z0-9_]{0,40}$'),
  -- Per usage unit past the included usage.
  "overage_price" bigint not null default 0 constraint bsb_rental_rates_overage_price_check check ("overage_price" >= 0),
  -- Per started hour returned late, after grace_minutes.
  "late_price" bigint not null default 0 constraint bsb_rental_rates_late_price_check check ("late_price" >= 0),
  "grace_minutes" integer not null default 0 constraint bsb_rental_rates_grace_minutes_check check ("grace_minutes" >= 0),
  -- Per percentage point of fuel or charge missing on return.
  "fuel_price" bigint not null default 0 constraint bsb_rental_rates_fuel_price_check check ("fuel_price" >= 0),
  "deposit" bigint not null default 0 constraint bsb_rental_rates_deposit_check check ("deposit" >= 0),
  -- Time the asset stays unavailable after a rental, for cleaning or transport.
  "turnover_minutes" integer not null default 0 constraint bsb_rental_rates_turnover_minutes_check check ("turnover_minutes" >= 0),
  -- How a rental at this rate bills: once when it closes, or every day, week
  -- or month through the invoices block.
  "billing_interval" text not null default 'on_close' constraint bsb_rental_rates_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month')),
  "active" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_rental_rates_check check ("season_to" is null or "season_from" is null or "season_to" >= "season_from")
);
create index "rental_rates_tenant_idx" on "better_supabase"."rental_rates" ("tenant_id", "asset_kind");
create index "rental_rates_asset_idx" on "better_supabase"."rental_rates" ("asset_id") where "asset_id" is not null;
alter table "better_supabase"."rental_rates" enable row level security;
revoke all on "better_supabase"."rental_rates" from public, anon, authenticated;
grant select on "better_supabase"."rental_rates" to authenticated;
grant all on "better_supabase"."rental_rates" to service_role;
create policy bsb_rental_rates_read on "better_supabase"."rental_rates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- A rental of an asset to a party for a period, or a block that keeps the
-- asset off rent (maintenance, an owner's stay). Prices are copied from the
-- rate when the rental is made, so a later rate change leaves it alone.
create table "better_supabase"."rentals" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "asset_id" uuid not null references "better_supabase"."assets" ("id") on delete restrict,
  "kind" text not null default 'rental' constraint bsb_rentals_kind_check check ("kind" in ('rental', 'block')),
  -- The renter: a registered subject such as a contact. Null on a block.
  "party_type" text,
  "party_id" text,
  "title" text not null constraint bsb_rentals_title_check check (length("title") >= 1 and length("title") <= 200),
  "status" text not null default 'reserved' constraint bsb_rentals_status_check check ("status" in ('quote', 'reserved', 'checked_out', 'returned', 'closed', 'cancelled')),
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  "turnover_minutes" integer not null default 0 constraint bsb_rentals_turnover_minutes_check check ("turnover_minutes" >= 0),
  -- ends_at plus the turnover: the asset is held until then.
  "blocked_until" timestamptz not null,
  "rate_id" uuid references "better_supabase"."rental_rates" ("id") on delete set null,
  "unit" text constraint bsb_rentals_unit_check check ("unit" is null or "unit" in ('hour', 'day', 'night', 'week', 'month')),
  "units" integer constraint bsb_rentals_units_check check ("units" is null or "units" >= 1),
  "unit_price" bigint constraint bsb_rentals_unit_price_check check ("unit_price" is null or "unit_price" >= 0),
  "currency" char(3) constraint bsb_rentals_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$'),
  -- The usage included over the whole rental.
  "included_usage" numeric,
  "usage_unit" text,
  "overage_price" bigint not null default 0 constraint bsb_rentals_overage_price_check check ("overage_price" >= 0),
  "late_price" bigint not null default 0 constraint bsb_rentals_late_price_check check ("late_price" >= 0),
  "grace_minutes" integer not null default 0 constraint bsb_rentals_grace_minutes_check check ("grace_minutes" >= 0),
  "fuel_price" bigint not null default 0 constraint bsb_rentals_fuel_price_check check ("fuel_price" >= 0),
  "deposit" bigint not null default 0 constraint bsb_rentals_deposit_check check ("deposit" >= 0),
  "billing_interval" text not null default 'on_close' constraint bsb_rentals_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month')),
  -- The day billing periods count from, such as the 1st of the month; null
  -- counts from the start day.
  "billing_anchor" date,
  -- The end of the last period billed: the next run starts there.
  "billed_until" timestamptz,
  "checked_out_at" timestamptz,
  -- The meter (odometer, hour meter) and fuel or charge level, 0 to 100.
  "out_meter" numeric,
  "out_fuel" smallint constraint bsb_rentals_out_fuel_check check ("out_fuel" is null or "out_fuel" >= 0 and "out_fuel" <= 100),
  "out_notes" text constraint bsb_rentals_out_notes_check check ("out_notes" is null or length("out_notes") <= 4000),
  "returned_at" timestamptz,
  "in_meter" numeric,
  "in_fuel" smallint constraint bsb_rentals_in_fuel_check check ("in_fuel" is null or "in_fuel" >= 0 and "in_fuel" <= 100),
  "in_notes" text constraint bsb_rentals_in_notes_check check ("in_notes" is null or length("in_notes") <= 4000),
  "closed_at" timestamptz,
  "cancelled_at" timestamptz,
  "cancel_reason" text constraint bsb_rentals_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_rentals_check check ("ends_at" > "starts_at"),
  constraint bsb_rentals_check1 check ("kind" = 'rental' or "billing_interval" = 'on_close'),
  constraint bsb_rentals_check2 check ("blocked_until" >= "ends_at"),
  constraint bsb_rentals_check3 check ("kind" = 'block' or ("party_type" is not null and "party_id" is not null
    and "unit" is not null and "units" is not null and "unit_price" is not null and "currency" is not null))
);
create index "rentals_tenant_idx" on "better_supabase"."rentals" ("tenant_id", "status", "starts_at" desc);
create index "rentals_asset_idx" on "better_supabase"."rentals" ("asset_id", "starts_at");
create index "rentals_party_idx" on "better_supabase"."rentals" ("tenant_id", "party_type", "party_id");
create index "rentals_rate_idx" on "better_supabase"."rentals" ("rate_id") where "rate_id" is not null;
create index "rentals_billing_idx" on "better_supabase"."rentals" ("tenant_id", "billed_until")
  where "billing_interval" <> 'on_close' and "status" in ('checked_out', 'returned');
alter table "better_supabase"."rentals" enable row level security;
revoke all on "better_supabase"."rentals" from public, anon, authenticated;
grant select on "better_supabase"."rentals" to authenticated;
grant all on "better_supabase"."rentals" to service_role;
create policy bsb_rentals_read on "better_supabase"."rentals"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- What a rental charges: the base rent, extras, and the late, usage, fuel and
-- damage charges of the return. Lines post on the ledger when it closes.
create table "better_supabase"."rental_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rental_id" uuid not null references "better_supabase"."rentals" ("id") on delete cascade,
  "kind" text not null constraint bsb_rental_lines_kind_check check ("kind" in ('base', 'extra', 'late', 'usage', 'fuel', 'damage', 'cleaning', 'fee', 'discount')),
  "description" text not null constraint bsb_rental_lines_description_check check (length("description") >= 1 and length("description") <= 500),
  "quantity" numeric not null default 1 constraint bsb_rental_lines_quantity_check check ("quantity" > 0),
  "unit_price" bigint not null,
  "amount" bigint not null,
  "currency" char(3) not null,
  -- The ledger transaction the line posted in; null until the rental closes.
  "transaction_id" uuid,
  -- The invoice the line went on, for a rental billed every period.
  "invoice_id" uuid,
  "created_by" uuid,
  -- clock_timestamp, so the lines of one transaction keep their order.
  "created_at" timestamptz not null default clock_timestamp(),
  constraint bsb_rental_lines_check check (("kind" = 'discount') = ("amount" < 0) or "amount" = 0)
);
create index "rental_lines_created_idx" on "better_supabase"."rental_lines" ("rental_id", "created_at");
create index "rental_lines_tenant_idx" on "better_supabase"."rental_lines" ("tenant_id", "kind");
create index "rental_lines_transaction_idx" on "better_supabase"."rental_lines" ("transaction_id") where "transaction_id" is not null;
alter table "better_supabase"."rental_lines" enable row level security;
revoke all on "better_supabase"."rental_lines" from public, anon, authenticated;
grant select on "better_supabase"."rental_lines" to authenticated;
grant all on "better_supabase"."rental_lines" to service_role;
create policy bsb_rental_lines_read on "better_supabase"."rental_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- The periods a rental billed every day, week or month has invoiced, one row
-- each: a period bills once, and the rental's billed_until is the end of the
-- last one.
create table "better_supabase"."rental_periods" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rental_id" uuid not null references "better_supabase"."rentals" ("id") on delete cascade,
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  -- The days the rental held the asset in the period, and the period's days.
  "days" integer not null constraint bsb_rental_periods_days_check check ("days" >= 0),
  "nominal_days" integer not null constraint bsb_rental_periods_nominal_days_check check ("nominal_days" >= 1),
  "amount" bigint not null constraint bsb_rental_periods_amount_check check ("amount" >= 0),
  "currency" char(3) not null,
  -- The draft invoice the period went on; null when it charged nothing.
  "invoice_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_rental_periods_check check ("ends_at" > "starts_at"),
  unique ("rental_id", "starts_at")
);
create index "rental_periods_tenant_idx" on "better_supabase"."rental_periods" ("tenant_id", "starts_at" desc);
create index "rental_periods_invoice_idx" on "better_supabase"."rental_periods" ("invoice_id") where "invoice_id" is not null;
alter table "better_supabase"."rental_periods" enable row level security;
revoke all on "better_supabase"."rental_periods" from public, anon, authenticated;
grant select on "better_supabase"."rental_periods" to authenticated;
grant all on "better_supabase"."rental_periods" to service_role;
create policy bsb_rental_periods_read on "better_supabase"."rental_periods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- Creates or updates a rate. item: { id (to update), assetId or assetKind
-- (a rate for one asset, or for every asset of a kind), name, unit (hour,
-- day, night, week, month), price, currency, minUnits, seasonFrom, seasonTo,
-- includedUsage, usageUnit, overagePrice, latePrice, graceMinutes, fuelPrice,
-- deposit, turnoverMinutes, active }. Money is minor units.
create or replace function "better_supabase"."save_rental_rate"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(save_rental_rate.item, '{}'::jsonb);
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
  v_asset uuid := nullif(v_item ->> 'assetId', '')::uuid;
  v_row "better_supabase"."rental_rates"%rowtype;
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_rental_rate.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if v_item ->> 'billingInterval' is not null and v_item ->> 'billingInterval' <> 'on_close' then
    raise exception 'billing every period needs the invoices block' using errcode = '22023', hint = 'RENTAL_BILLING_UNSUPPORTED';
  end if;
  if v_asset is not null and not exists (
    select 1 from "better_supabase"."assets" a where a."id" = v_asset and a."tenant_id" = save_rental_rate.tenant
  ) then
    raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_id is null then
    if v_asset is null and nullif(v_item ->> 'assetKind', '') is null then
      raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
    end if;
    insert into "better_supabase"."rental_rates" ("tenant_id", "asset_id", "asset_kind", "name", "unit", "price", "currency")
    values (save_rental_rate.tenant, v_asset, nullif(v_item ->> 'assetKind', ''),
      coalesce(nullif(trim(v_item ->> 'name'), ''), initcap(coalesce(v_item ->> 'unit', 'day')) || ' rate'),
      coalesce(v_item ->> 'unit', 'day'), (v_item ->> 'price')::bigint, v_item ->> 'currency')
    returning * into v_row;
    v_created := true;
  else
    select * into v_row from "better_supabase"."rental_rates" x where x."id" = v_id and x."tenant_id" = save_rental_rate.tenant for update;
    if not found then
      raise exception 'no such rental rate' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
    end if;
  end if;
  update "better_supabase"."rental_rates" x set
      "asset_id" = case when v_item ? 'assetId' then v_asset else x."asset_id" end,
      "asset_kind" = case when v_item ? 'assetKind' then nullif(v_item ->> 'assetKind', '') else x."asset_kind" end,
      "name" = coalesce(nullif(trim(v_item ->> 'name'), ''), x."name"),
      "unit" = coalesce(v_item ->> 'unit', x."unit"),
      "price" = coalesce((v_item ->> 'price')::bigint, x."price"),
      "currency" = coalesce(v_item ->> 'currency', x."currency"),
      "min_units" = coalesce((v_item ->> 'minUnits')::integer, x."min_units"),
      "season_from" = case when v_item ? 'seasonFrom' then (v_item ->> 'seasonFrom')::date else x."season_from" end,
      "season_to" = case when v_item ? 'seasonTo' then (v_item ->> 'seasonTo')::date else x."season_to" end,
      "included_usage" = case when v_item ? 'includedUsage' then (v_item ->> 'includedUsage')::numeric else x."included_usage" end,
      "usage_unit" = case when v_item ? 'usageUnit' then nullif(v_item ->> 'usageUnit', '') else x."usage_unit" end,
      "overage_price" = coalesce((v_item ->> 'overagePrice')::bigint, x."overage_price"),
      "late_price" = coalesce((v_item ->> 'latePrice')::bigint, x."late_price"),
      "grace_minutes" = coalesce((v_item ->> 'graceMinutes')::integer, x."grace_minutes"),
      "fuel_price" = coalesce((v_item ->> 'fuelPrice')::bigint, x."fuel_price"),
      "deposit" = coalesce((v_item ->> 'deposit')::bigint, x."deposit"),
      "turnover_minutes" = coalesce((v_item ->> 'turnoverMinutes')::integer, x."turnover_minutes"),
      "billing_interval" = coalesce(v_item ->> 'billingInterval', x."billing_interval"),
      "active" = coalesce((v_item ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_row."asset_id" is null and v_row."asset_kind" is null then
    raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind",
      'name', v_row."name", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'minUnits', v_row."min_units",
      'seasonFrom', v_row."season_from", 'seasonTo', v_row."season_to", 'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit",
      'overagePrice', v_row."overage_price"::text, 'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes",
      'fuelPrice', v_row."fuel_price"::text, 'deposit', v_row."deposit"::text, 'turnoverMinutes', v_row."turnover_minutes",
      'billingInterval', v_row."billing_interval", 'active', v_row."active", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation or not_null_violation then
    raise exception 'a rate needs a unit of hour, day, night, week or month, a price of zero or more, a currency code and valid dates and amounts' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."save_rental_rate"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."save_rental_rate"(uuid, jsonb) to authenticated, service_role;

-- The organization's rates: those of one asset and of its kind when asset_id
-- is given, active ones only unless include_inactive.
create or replace function "better_supabase"."list_rental_rates"(tenant uuid, asset_id uuid default null, include_inactive boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rental_rates.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_rental_rates.asset_id is not null then
    select a."kind" into v_kind from "better_supabase"."assets" a
      where a."id" = list_rental_rates.asset_id and a."tenant_id" = list_rental_rates.tenant;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'assetKind', x."asset_kind",
      'name', x."name", 'unit', x."unit", 'price', x."price"::text, 'currency', x."currency", 'minUnits', x."min_units",
      'seasonFrom', x."season_from", 'seasonTo', x."season_to", 'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit",
      'overagePrice', x."overage_price"::text, 'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes",
      'fuelPrice', x."fuel_price"::text, 'deposit', x."deposit"::text, 'turnoverMinutes', x."turnover_minutes",
      'billingInterval', x."billing_interval", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."asset_kind" nulls first, x."unit", x."price"), '[]'::jsonb)
    from "better_supabase"."rental_rates" x
    where x."tenant_id" = list_rental_rates.tenant
      and (coalesce(list_rental_rates.include_inactive, false) or x."active")
      and (list_rental_rates.asset_id is null or x."asset_id" = list_rental_rates.asset_id
        or (x."asset_id" is null and x."asset_kind" = v_kind))
  );
end;
$$;
revoke execute on function "better_supabase"."list_rental_rates"(uuid, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_rental_rates"(uuid, uuid, boolean) to authenticated, service_role;

-- Prices renting an asset from starts_at to ends_at without checking the
-- caller: the given rate, or else the active rate whose season holds the
-- start day in the block's time zone: the asset's own before its kind's, a seasonal rate before one
-- for the whole year, then the cheapest. Modules call it; it isn't granted
-- to anyone.
create or replace function "better_supabase"."rental_price"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_rate "better_supabase"."rental_rates"%rowtype;
  v_units integer;
begin
  select a."kind" into v_kind from "better_supabase"."assets" a
    where a."id" = rental_price.asset_id and a."tenant_id" = rental_price.tenant;
  select q.* into v_rate
  from "better_supabase"."rental_rates" q
  where q."tenant_id" = rental_price.tenant and q."active"
    and (q."asset_id" = rental_price.asset_id or (q."asset_id" is null and q."asset_kind" = v_kind))
    and (rental_price.rate_id is null or q."id" = rental_price.rate_id)
    and (rental_price.rate_id is not null or (
      (q."season_from" is null or q."season_from" <= (rental_price.starts_at at time zone 'UTC')::date)
      and (q."season_to" is null or q."season_to" >= (rental_price.starts_at at time zone 'UTC')::date)))
  order by (q."asset_id" is null), (q."season_from" is null and q."season_to" is null),
    greatest((case q."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, q."min_units") * q."price",
    q."id"
  limit 1;
  if not found then
    return null;
  end if;
  v_units := greatest((case v_rate."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, v_rate."min_units");
  return jsonb_build_object('rateId', v_rate."id", 'rateName', v_rate."name", 'unit', v_rate."unit", 'units', v_units,
    'unitPrice', v_rate."price"::text, 'amount', (v_units * v_rate."price")::text, 'currency', v_rate."currency",
    'includedUsage', (v_rate."included_usage" * v_units)::text, 'usageUnit', v_rate."usage_unit",
    'overagePrice', v_rate."overage_price"::text, 'latePrice', v_rate."late_price"::text, 'graceMinutes', v_rate."grace_minutes",
    'fuelPrice', v_rate."fuel_price"::text, 'deposit', v_rate."deposit"::text, 'turnoverMinutes', v_rate."turnover_minutes",
    'billingInterval', v_rate."billing_interval");
end;
$$;
revoke execute on function "better_supabase"."rental_price"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;

-- The price of renting an asset for a period, as rental_price picks it, and
-- whether the asset is free then.
create or replace function "better_supabase"."quote_rental"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_quote jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_rental.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if quote_rental.starts_at is null or quote_rental.ends_at is null or quote_rental.ends_at <= quote_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(quote_rental.tenant, quote_rental.asset_id, quote_rental.starts_at, quote_rental.ends_at, quote_rental.rate_id);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  return v_quote || jsonb_build_object('available', not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = quote_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(quote_rental.starts_at, quote_rental.ends_at + make_interval(mins => (v_quote ->> 'turnoverMinutes')::integer), '[)')));
end;
$$;
revoke execute on function "better_supabase"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) to authenticated, service_role;

-- The assets (of one kind, or any) that are not retired and that no rental
-- or block holds from starts_at to ends_at, by name.
create or replace function "better_supabase"."list_available_rental_assets"(tenant uuid, kind text, starts_at timestamptz, ends_at timestamptz, page_size integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_available_rental_assets.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_available_rental_assets.starts_at is null or list_available_rental_assets.ends_at is null
    or list_available_rental_assets.ends_at <= list_available_rental_assets.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'name', q."name", 'kind', q."kind") order by q."name"), '[]'::jsonb)
    from (
      select a.* from "better_supabase"."assets" a
      where a."tenant_id" = list_available_rental_assets.tenant
        and a."retired_at" is null and a."status" in ('active', 'maintenance')
        and (list_available_rental_assets.kind is null or a."kind" = list_available_rental_assets.kind)
        and not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = a."id" and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(list_available_rental_assets.starts_at, list_available_rental_assets.ends_at, '[)'))
      order by a."name"
      limit least(greatest(coalesce(list_available_rental_assets.page_size, 100), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) to authenticated, service_role;

-- Rents an asset to a party (a registered subject) from starts_at to ends_at.
-- options: { rateId, unitPrice (overrides the rate's price), deposit,
-- turnoverMinutes, title, metadata, quote (true: a quote that holds nothing
-- until confirm_rental) }. A reservation fails with RENTAL_OVERLAP while
-- another rental or block holds the asset. fields: the extra columns to set.

create or replace function "better_supabase"."create_rental"(tenant uuid, asset_id uuid, party_type text, party_id text, starts_at timestamptz, ends_at timestamptz, options jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(create_rental.options, '{}'::jsonb);
  v_quote jsonb;
  v_asset text;
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_turnover integer;
  v_price bigint;
  v_billing text;
  v_anchor date;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_rental.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  select a."name" into v_asset from "better_supabase"."assets" a
    where a."id" = create_rental.asset_id and a."tenant_id" = create_rental.tenant and a."retired_at" is null;
  if not found then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if create_rental.party_type is null or create_rental.party_id is null
    or not false then
    raise exception 'the renter is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_PARTY_INVALID';
  end if;
  if create_rental.starts_at is null or create_rental.ends_at is null or create_rental.ends_at <= create_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(create_rental.tenant, create_rental.asset_id, create_rental.starts_at, create_rental.ends_at, nullif(v_options ->> 'rateId', '')::uuid);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  v_price := coalesce((v_options ->> 'unitPrice')::bigint, (v_quote ->> 'unitPrice')::bigint);
  v_turnover := coalesce((v_options ->> 'turnoverMinutes')::integer, (v_quote ->> 'turnoverMinutes')::integer);
  if v_price < 0 or v_turnover < 0 or coalesce((v_options ->> 'deposit')::bigint, 0) < 0 then
    raise exception 'prices, deposits and turnover are zero or more' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  v_billing := coalesce(nullif(v_options ->> 'billingInterval', ''), v_quote ->> 'billingInterval', 'on_close');
  if v_billing is not null and v_billing <> 'on_close' then
    raise exception 'billing every period needs the invoices block' using errcode = '22023', hint = 'RENTAL_BILLING_UNSUPPORTED';
  end if;
  begin
    v_anchor := nullif(v_options ->> 'billingAnchor', '')::date;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'billingAnchor is a date' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end;
  if v_anchor is not null and (v_billing = 'on_close' or v_anchor > (create_rental.starts_at at time zone 'UTC')::date) then
    raise exception 'billingAnchor is a day on or before the start of a rental billed every period' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || create_rental.asset_id::text, 0));
  if not coalesce((v_options ->> 'quote')::boolean, false) and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = create_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(create_rental.starts_at, create_rental.ends_at + make_interval(mins => v_turnover), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("tenant_id", "asset_id", "kind", "party_type", "party_id", "title", "status",
    "starts_at", "ends_at", "turnover_minutes", "blocked_until", "rate_id", "unit", "units", "unit_price",
    "currency", "included_usage", "usage_unit", "overage_price", "late_price", "grace_minutes", "fuel_price",
    "deposit", "billing_interval", "billing_anchor", "metadata", "created_by")
  values (create_rental.tenant, create_rental.asset_id, 'rental', create_rental.party_type, create_rental.party_id,
    coalesce(nullif(trim(v_options ->> 'title'), ''), left(v_asset, 190) || ' rental'),
    case when coalesce((v_options ->> 'quote')::boolean, false) then 'quote' else 'reserved' end,
    create_rental.starts_at, create_rental.ends_at, v_turnover, create_rental.ends_at + make_interval(mins => v_turnover),
    (v_quote ->> 'rateId')::uuid, v_quote ->> 'unit', (v_quote ->> 'units')::integer, v_price, v_quote ->> 'currency',
    (v_quote ->> 'includedUsage')::numeric, v_quote ->> 'usageUnit', (v_quote ->> 'overagePrice')::bigint, (v_quote ->> 'latePrice')::bigint,
    (v_quote ->> 'graceMinutes')::integer, (v_quote ->> 'fuelPrice')::bigint,
    coalesce((v_options ->> 'deposit')::bigint, (v_quote ->> 'deposit')::bigint), v_billing, v_anchor,
    coalesce(v_options -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_row;
  null;
  insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'base', (v_quote ->> 'rateName'), v_row."units", v_row."unit_price", v_row."units" * v_row."unit_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "better_supabase"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- Keeps an asset off rent from starts_at to ends_at, for maintenance, a
-- repair or an owner's stay. Fails with RENTAL_OVERLAP while a rental holds it.
create or replace function "better_supabase"."block_rental_asset"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', block_rental_asset.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."assets" a where a."id" = block_rental_asset.asset_id and a."tenant_id" = block_rental_asset.tenant) then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if block_rental_asset.starts_at is null or block_rental_asset.ends_at is null or block_rental_asset.ends_at <= block_rental_asset.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || block_rental_asset.asset_id::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = block_rental_asset.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(block_rental_asset.starts_at, block_rental_asset.ends_at, '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("tenant_id", "asset_id", "kind", "title", "status", "starts_at", "ends_at", "blocked_until", "created_by")
  values (block_rental_asset.tenant, block_rental_asset.asset_id, 'block', coalesce(left(nullif(trim(block_rental_asset.reason), ''), 200), 'Blocked'),
    'reserved', block_rental_asset.starts_at, block_rental_asset.ends_at, block_rental_asset.ends_at, auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) to authenticated, service_role;

-- Turns a quote into a reservation that holds the asset.
-- @bsb-human-only
create or replace function "better_supabase"."confirm_rental"(rental_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = confirm_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" <> 'quote' then
    raise exception 'only a quote can be confirmed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", v_row."blocked_until", '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  update "better_supabase"."rentals" x set "status" = 'reserved', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."confirm_rental"(uuid) from public, anon;
grant execute on function "better_supabase"."confirm_rental"(uuid) to authenticated, service_role;

-- Moves the end of a quote, reservation, rental on the road or block. The
-- base charge is priced again at the rental's unit and price, and the usage
-- allowance grows with it. Fails with RENTAL_OVERLAP when the new period
-- runs into another rental or block.
create or replace function "better_supabase"."extend_rental"(rental_id uuid, ends_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_units integer;
  v_per numeric;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = extend_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved', 'checked_out') then
    raise exception 'only a quote, a reservation or a rental on the road can be extended' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if extend_rental.ends_at is null or extend_rental.ends_at <= v_row."starts_at" then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  if extend_rental.ends_at < v_row."billed_until" then
    raise exception 'a rental can''t end before the periods it has billed' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if v_row."status" <> 'quote' and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", extend_rental.ends_at + make_interval(mins => v_row."turnover_minutes"), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  if v_row."kind" = 'rental' then
    v_per := v_row."included_usage" / v_row."units";
    v_units := greatest((case v_row."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (extend_rental.ends_at - v_row."starts_at")) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer + (case when (v_row."starts_at" at time zone 'UTC') + make_interval(months => (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer) < (extend_rental.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0)) end)::integer,
      coalesce((select q."min_units" from "better_supabase"."rental_rates" q where q."id" = v_row."rate_id"), 1));
    update "better_supabase"."rental_lines" y set "quantity" = v_units, "amount" = v_units * y."unit_price"
      where y."rental_id" = v_row."id" and y."kind" = 'base' and y."transaction_id" is null;
  end if;
  update "better_supabase"."rentals" x set "ends_at" = extend_rental.ends_at,
      "blocked_until" = extend_rental.ends_at + make_interval(mins => x."turnover_minutes"),
      "units" = coalesce(v_units, x."units"),
      "included_usage" = case when v_per is null then x."included_usage" else v_per * v_units end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."extend_rental"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."extend_rental"(uuid, timestamptz) to authenticated, service_role;

-- Hands a reserved asset to the renter. handover: { at (default now), meter,
-- fuel (0 to 100), notes }. A meter reading in the rate's usage unit is also
-- stored on the asset. The deposit is received on the rental's deposit
-- account and stays there until the rental closes.
create or replace function "better_supabase"."check_out_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_handover jsonb := coalesce(check_out_rental.handover, '{}'::jsonb);
  v_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_out_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'reserved' then
    raise exception 'only a reserved rental can be checked out' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_out"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    update "better_supabase"."rentals" x set "status" = 'checked_out', "checked_out_at" = v_at,
        "out_meter" = (v_handover ->> 'meter')::numeric, "out_fuel" = (v_handover ->> 'fuel')::smallint,
        "out_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."out_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."out_meter", v_at, 'rental check-out');
  end if;
  if v_row."deposit" > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', v_row."deposit"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_row."deposit"))),
        'rentals', v_row."id"::text, 'Deposit received', 'rentals.deposit:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit', memo_params => '{}'::jsonb);
  end if;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_out"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."check_out_rental"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."check_out_rental"(uuid, jsonb) to authenticated, service_role;

-- Takes the asset back. handover: { at (default now), meter, fuel, notes,
-- damages: [{ description, amount }] }. It adds a late charge per started
-- hour past ends_at and the grace minutes, a usage charge past the included
-- usage, a fuel charge per point below the level it left with, and a line
-- per damage. The rental then waits for close_rental.
create or replace function "better_supabase"."check_in_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_handover jsonb := coalesce(check_in_rental.handover, '{}'::jsonb);
  v_at timestamptz;
  v_hours integer;
  v_over numeric;
  v_damage jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_in_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'checked_out' then
    raise exception 'only a rental on the road can be checked in' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_in"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    if v_at < v_row."checked_out_at" then
      raise exception 'a return comes after the check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    update "better_supabase"."rentals" x set "status" = 'returned', "returned_at" = v_at,
        "in_meter" = (v_handover ->> 'meter')::numeric, "in_fuel" = (v_handover ->> 'fuel')::smallint,
        "in_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."in_meter" is not null and v_row."out_meter" is not null and v_row."in_meter" < v_row."out_meter" then
    raise exception 'the meter reads less than at check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end if;
  if v_row."in_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."in_meter", v_at, 'rental check-in');
  end if;
  if v_row."late_price" > 0 and v_at > v_row."ends_at" + make_interval(mins => v_row."grace_minutes") then
    v_hours := ceil(extract(epoch from (v_at - v_row."ends_at")) / 3600.0)::integer;
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'late', 'Late return: ' || v_hours || ' h', v_hours, v_row."late_price", v_hours * v_row."late_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  v_over := v_row."in_meter" - v_row."out_meter" - coalesce(v_row."included_usage", 0);
  if v_row."overage_price" > 0 and v_row."included_usage" is not null and v_over > 0 then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'usage', 'Usage past the allowance: ' || v_over || ' ' || coalesce(v_row."usage_unit", ''), v_over, v_row."overage_price", round(v_over * v_row."overage_price")::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  if v_row."fuel_price" > 0 and v_row."in_fuel" < v_row."out_fuel" then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fuel', 'Refuel: ' || (v_row."out_fuel" - v_row."in_fuel") || ' points', v_row."out_fuel" - v_row."in_fuel", v_row."fuel_price", (v_row."out_fuel" - v_row."in_fuel") * v_row."fuel_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  for v_damage in select * from jsonb_array_elements(case when jsonb_typeof(v_handover -> 'damages') = 'array' then v_handover -> 'damages' else '[]'::jsonb end) loop
    if nullif(trim(v_damage ->> 'description'), '') is null or coalesce((v_damage ->> 'amount')::bigint, -1) < 0 then
      raise exception 'a damage has a description and an amount of zero or more' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'damage', left(trim(v_damage ->> 'description'), 500), 1, (v_damage ->> 'amount')::bigint, (v_damage ->> 'amount')::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end loop;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_in"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."check_in_rental"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."check_in_rental"(uuid, jsonb) to authenticated, service_role;

-- Adds a charge to an open rental: kind is extra (a child seat, a trailer,
-- linen), cleaning, damage, fee or discount. unit_price is minor units; a
-- discount takes a positive price and subtracts it.
create or replace function "better_supabase"."add_rental_line"(rental_id uuid, kind text, description text, quantity numeric default 1, unit_price bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_quantity numeric := coalesce(add_rental_line.quantity, 1);
  v_price bigint := coalesce(add_rental_line.unit_price, 0);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = add_rental_line.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" in ('closed', 'cancelled') then
    raise exception 'a closed or cancelled rental takes no more charges' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if add_rental_line.kind is null or add_rental_line.kind not in ('extra', 'cleaning', 'damage', 'fee', 'discount') then
    raise exception 'a charge is an extra, cleaning, damage, fee or discount' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if nullif(trim(add_rental_line.description), '') is null or v_quantity <= 0 or v_price < 0 then
    raise exception 'a charge has a description, a quantity above zero and a price of zero or more' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if add_rental_line.kind = 'discount' then
    v_price := -v_price;
  end if;
  insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", add_rental_line.kind, left(trim(add_rental_line.description), 500), v_quantity, v_price, round(v_quantity * v_price)::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  return jsonb_build_object('id', v_line."id", 'organizationId', v_line."tenant_id", 'rentalId', v_line."rental_id", 'kind', v_line."kind",
      'description', v_line."description", 'quantity', v_line."quantity"::text, 'unitPrice', v_line."unit_price"::text,
      'amount', v_line."amount"::text, 'currency', v_line."currency", 'transactionId', v_line."transaction_id", 'invoiceId', v_line."invoice_id",
      'createdBy', v_line."created_by", 'createdAt', v_line."created_at");
end;
$$;
revoke execute on function "better_supabase"."add_rental_line"(uuid, text, text, numeric, bigint) from public, anon;
grant execute on function "better_supabase"."add_rental_line"(uuid, text, text, numeric, bigint) to authenticated, service_role;

-- Closes a returned rental: the charges not yet posted move to the renter's
-- receivable against rental income in one transaction, the deposit pays what
-- it can of the balance when apply_deposit, and the rest of the deposit goes
-- back to the renter.
-- @bsb-human-only
create or replace function "better_supabase"."close_rental"(rental_id uuid, apply_deposit boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_total bigint;
  v_tx uuid;
  v_held bigint;
  v_apply bigint := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = close_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'returned' then
    raise exception 'only a returned rental can be closed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0) into v_total from "better_supabase"."rental_lines" y
    where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  if v_total < 0 then
    raise exception 'the discounts are more than the charges' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if v_total > 0 then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_total),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_total))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.charge:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  end if;
  v_held := (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0));
  if v_held > 0 then
    if coalesce(close_rental.apply_deposit, true) then
      v_apply := least(v_held, greatest(coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0), 0));
    end if;
    if v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_applied',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_apply))),
        'rentals', v_row."id"::text, 'Deposit applied', 'rentals.deposit_applied:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_applied', memo_params => '{}'::jsonb);
    end if;
    if v_held - v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_refund',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_held - v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_held - v_apply))),
        'rentals', v_row."id"::text, 'Deposit refunded', 'rentals.deposit_refund:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_refund', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."rentals" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_rental"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."close_rental"(uuid, boolean) to authenticated, service_role;

-- Cancels a quote, reservation or block, which frees the asset. A fee (minor
-- units) is charged to the renter's receivable at once.
create or replace function "better_supabase"."cancel_rental"(rental_id uuid, reason text default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_fee bigint := coalesce(cancel_rental.fee, 0);
  v_tx uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = cancel_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved') then
    raise exception 'only a quote, a reservation or a block can be cancelled' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_fee < 0 or (v_fee > 0 and v_row."kind" = 'block') then
    raise exception 'a cancellation fee is zero or more, and a block has none' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  if v_fee > 0 then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fee', 'Cancellation fee', 1, v_fee, v_fee, v_row."currency", auth.uid())
    returning * into v_line;
    null;
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_fee))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.cancellation:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."id" = v_line."id";
  end if;
  update "better_supabase"."rentals" x set "status" = 'cancelled', "cancelled_at" = now(),
      "cancel_reason" = nullif(trim(cancel_rental.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_rental"(uuid, text, bigint) from public, anon;
grant execute on function "better_supabase"."cancel_rental"(uuid, text, bigint) to authenticated, service_role;

-- Records a payment from the renter against the rental's receivable. With a
-- reference a second call returns the first payment.
create or replace function "better_supabase"."record_rental_payment"(rental_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = record_rental_payment.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if record_rental_payment.amount is null or record_rental_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'RENTAL_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_rental_payment.reference), '') is not null
    then 'rentals.payment:' || v_row."id"::text || ':' || trim(record_rental_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', record_rental_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -record_rental_payment.amount)),
      'rentals', v_row."id"::text, 'Rental payment', v_key, record_rental_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('rentalId', v_row."id", 'reference', nullif(trim(record_rental_payment.reference), ''))),
      memo_key => 'rental.payment', memo_params => '{}'::jsonb);
    null;
  end if;
  return jsonb_build_object('transactionId', v_tx, 'rentalId', v_row."id", 'amount', record_rental_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "better_supabase"."record_rental_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."record_rental_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

create or replace function "better_supabase"."get_rental"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = get_rental.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_rental"(uuid) from public, anon;
grant execute on function "better_supabase"."get_rental"(uuid) to authenticated, service_role;

-- Rentals and blocks, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), from and to (the ones that
-- hold the asset in that window, for a calendar), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_rentals"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rentals.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_from timestamptz;
  v_to timestamptz;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rentals.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  begin
    v_from := (v_filters ->> 'from')::timestamptz;
    v_to := (v_filters ->> 'to')::timestamptz;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'from and to are timestamps' using errcode = '22023', hint = 'RENTAL_INVALID';
  end;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind', 'assetId') then
      raise exception 'facet is one of status, kind, assetId' using errcode = '22023', hint = 'RENTAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text when 'assetId' then (x."asset_id")::text end) as v
      from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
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
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsAt', 'createdAt') then
    raise exception 'sort is one of startsAt, createdAt' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_rentals"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_rentals"(uuid, jsonb) to authenticated, service_role;

-- A rental's charges, oldest first.
create or replace function "better_supabase"."list_rental_lines"(rental_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_lines.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'rentalId', y."rental_id", 'kind', y."kind",
      'description', y."description", 'quantity', y."quantity"::text, 'unitPrice', y."unit_price"::text,
      'amount', y."amount"::text, 'currency', y."currency", 'transactionId', y."transaction_id", 'invoiceId', y."invoice_id",
      'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb)
    from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id");
end; $$;
revoke execute on function "better_supabase"."list_rental_lines"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_lines"(uuid) to authenticated, service_role;

-- The periods a rental billed every day, week or month has invoiced, oldest
-- first.
create or replace function "better_supabase"."list_rental_periods"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_periods.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'organizationId', p."tenant_id", 'rentalId', p."rental_id",
      'periodStart', p."starts_at", 'periodEnd', p."ends_at", 'days', p."days", 'nominalDays', p."nominal_days",
      'amount', p."amount"::text, 'currency', p."currency", 'invoiceId', p."invoice_id",
      'createdBy', p."created_by", 'createdAt', p."created_at") order by p."starts_at"), '[]'::jsonb)
    from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_rental_periods"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_periods"(uuid) to authenticated, service_role;

-- Without the invoices block no rental bills every period, so a run invoices
-- nothing.
create or replace function "better_supabase"."run_rental_billing"(tenant uuid, as_of date default null, pro_forma boolean default false, only_rental uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_billing.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  return jsonb_build_object('proForma', coalesce(run_rental_billing.pro_forma, false),
    'asOf', coalesce(run_rental_billing.as_of, current_date), 'invoices', '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) to authenticated, service_role;

-- Catalog extras attachable to a rental with per_rental, per_unit or per_person_per_unit rules (R2).
create table "better_supabase"."rental_extras" (
  id uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  variant_id uuid not null,
  rule text not null default 'per_rental' constraint bsb_rental_extras_rule_check check (rule in ('per_rental', 'per_unit', 'per_person_per_unit')),
  unit_price bigint not null default 0,
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table "better_supabase"."rental_extras" enable row level security;
grant select, delete on "better_supabase"."rental_extras" to service_role;
create index bsb_rental_extras_tenant_idx on "better_supabase"."rental_extras" ("tenant_id");

-- Structured handover records (out or in) serving as attachment subjects for photos (R4).
create table "better_supabase"."rental_handovers" (
  id uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  rental_id uuid not null,
  direction text not null constraint bsb_rental_handovers_direction_check check (direction in ('out', 'in')),
  meter numeric,
  fuel smallint,
  notes text,
  recorded_at timestamptz not null default now()
);
alter table "better_supabase"."rental_handovers" enable row level security;
grant select, delete on "better_supabase"."rental_handovers" to service_role;
create index bsb_rental_handovers_tenant_idx on "better_supabase"."rental_handovers" ("tenant_id");
create index bsb_rental_handovers_idx on "better_supabase"."rental_handovers" (rental_id, recorded_at);

-- Due event stamp columns so each reminder fires once (R8).
alter table "better_supabase"."rentals" add column pickup_reminded_at timestamptz;
alter table "better_supabase"."rentals" add column return_reminded_at timestamptz;
alter table "better_supabase"."rentals" add column overdue_emitted_at timestamptz;

-- Public availability read: returns availability and base rate, never the holder (R7).
create or replace function "better_supabase"."public_rental_availability"(
  tenant uuid,
  asset_id uuid default null,
  starts_at timestamptz default null,
  ends_at timestamptz default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'available', not exists (
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = public_rental_availability.tenant
        and (public_rental_availability.asset_id is null or x."asset_id" = public_rental_availability.asset_id)
        and x."status"::text in ('reserved', 'checked_out', 'option')
        and public_rental_availability.starts_at is not null
        and public_rental_availability.ends_at is not null
        and tstzrange(x."starts_at", x."ends_at", '[)') && tstzrange(public_rental_availability.starts_at, public_rental_availability.ends_at, '[)')
    )
  );
$$;
grant execute on function "better_supabase"."public_rental_availability"(uuid, uuid, timestamptz, timestamptz) to anon, authenticated, service_role;

-- Emits pickup reminder, return reminder and overdue events once per rental (R8).
create or replace function "better_supabase"."run_rental_due_events"(tenant uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if run_rental_due_events.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'running rental due events across tenants requires service_role' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_due_events.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to run rental due events' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
  end if;
  for v_row in
    update "better_supabase"."rentals" x
      set overdue_emitted_at = now()
      where x."status"::text = 'checked_out'
        and x."ends_at" < now()
        and x.overdue_emitted_at is null
        and (run_rental_due_events.tenant is null or x."tenant_id" = run_rental_due_events.tenant)
      returning x."id" as id, x."tenant_id" as tenant
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."run_rental_due_events"(uuid) from public, anon;
grant execute on function "better_supabase"."run_rental_due_events"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."rental_rates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_rates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_rates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_rates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rentals" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rentals" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rentals" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rentals" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rental_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rental_periods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_periods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_periods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_periods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."rental_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."rentals"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.rentals.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."save_rental_rate"(tenant uuid, item jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_rental_rate"($1, $2) $$;
revoke execute on function "api"."save_rental_rate"(uuid, jsonb) from public, anon;
grant execute on function "api"."save_rental_rate"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."list_rental_rates"(tenant uuid, asset_id uuid default null, include_inactive boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_rental_rates"($1, $2, $3) $$;
revoke execute on function "api"."list_rental_rates"(uuid, uuid, boolean) from public, anon;
grant execute on function "api"."list_rental_rates"(uuid, uuid, boolean) to authenticated, service_role;

create or replace function "api"."quote_rental"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."quote_rental"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon;
grant execute on function "api"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) to authenticated, service_role;

create or replace function "api"."list_available_rental_assets"(tenant uuid, kind text, starts_at timestamptz, ends_at timestamptz, page_size integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_available_rental_assets"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) from public, anon;
grant execute on function "api"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) to authenticated, service_role;

create or replace function "api"."create_rental"(tenant uuid, asset_id uuid, party_type text, party_id text, starts_at timestamptz, ends_at timestamptz, options jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_rental"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "api"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) to authenticated, service_role;

create or replace function "api"."block_rental_asset"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."block_rental_asset"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) from public, anon;
grant execute on function "api"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) to authenticated, service_role;

create or replace function "api"."confirm_rental"(rental_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."confirm_rental"($1) $$;
revoke execute on function "api"."confirm_rental"(uuid) from public, anon;
grant execute on function "api"."confirm_rental"(uuid) to authenticated, service_role;

create or replace function "api"."extend_rental"(rental_id uuid, ends_at timestamptz)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."extend_rental"($1, $2) $$;
revoke execute on function "api"."extend_rental"(uuid, timestamptz) from public, anon;
grant execute on function "api"."extend_rental"(uuid, timestamptz) to authenticated, service_role;

create or replace function "api"."check_out_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."check_out_rental"($1, $2) $$;
revoke execute on function "api"."check_out_rental"(uuid, jsonb) from public, anon;
grant execute on function "api"."check_out_rental"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."check_in_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."check_in_rental"($1, $2) $$;
revoke execute on function "api"."check_in_rental"(uuid, jsonb) from public, anon;
grant execute on function "api"."check_in_rental"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."add_rental_line"(rental_id uuid, kind text, description text, quantity numeric default 1, unit_price bigint default 0)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."add_rental_line"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."add_rental_line"(uuid, text, text, numeric, bigint) from public, anon;
grant execute on function "api"."add_rental_line"(uuid, text, text, numeric, bigint) to authenticated, service_role;

create or replace function "api"."close_rental"(rental_id uuid, apply_deposit boolean default true)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."close_rental"($1, $2) $$;
revoke execute on function "api"."close_rental"(uuid, boolean) from public, anon;
grant execute on function "api"."close_rental"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."cancel_rental"(rental_id uuid, reason text default null, fee bigint default 0)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."cancel_rental"($1, $2, $3) $$;
revoke execute on function "api"."cancel_rental"(uuid, text, bigint) from public, anon;
grant execute on function "api"."cancel_rental"(uuid, text, bigint) to authenticated, service_role;

create or replace function "api"."record_rental_payment"(rental_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_rental_payment"($1, $2, $3, $4) $$;
revoke execute on function "api"."record_rental_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "api"."record_rental_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

create or replace function "api"."get_rental"(rental_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_rental"($1) $$;
revoke execute on function "api"."get_rental"(uuid) from public, anon;
grant execute on function "api"."get_rental"(uuid) to authenticated, service_role;

create or replace function "api"."list_rentals"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_rentals"($1, $2) $$;
revoke execute on function "api"."list_rentals"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_rentals"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."list_rental_lines"(rental_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_lines.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'rentalId', y."rental_id", 'kind', y."kind",
      'description', y."description", 'quantity', y."quantity"::text, 'unitPrice', y."unit_price"::text,
      'amount', y."amount"::text, 'currency', y."currency", 'transactionId', y."transaction_id", 'invoiceId', y."invoice_id",
      'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb)
    from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id");
end; $$;
revoke execute on function "better_supabase"."list_rental_lines"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_lines"(uuid) to authenticated, service_role;

-- The periods a rental billed every day, week or month has invoiced, oldest
-- first.
create or replace function "better_supabase"."list_rental_periods"(rental_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_rental_lines"($1) $$;
revoke execute on function "api"."list_rental_lines"(uuid) from public, anon;
grant execute on function "api"."list_rental_lines"(uuid) to authenticated, service_role;

create or replace function "api"."list_rental_periods"(rental_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_rental_periods"($1) $$;
revoke execute on function "api"."list_rental_periods"(uuid) from public, anon;
grant execute on function "api"."list_rental_periods"(uuid) to authenticated, service_role;

create or replace function "api"."run_rental_billing"(tenant uuid, as_of date default null, pro_forma boolean default false, only_rental uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."run_rental_billing"($1, $2, $3, $4) $$;
revoke execute on function "api"."run_rental_billing"(uuid, date, boolean, uuid) from public, anon;
grant execute on function "api"."run_rental_billing"(uuid, date, boolean, uuid) to authenticated, service_role;

create or replace function "api"."public_rental_availability"(tenant uuid, asset_id uuid default null, starts_at timestamptz default null, ends_at timestamptz default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."public_rental_availability"($1, $2, $3, $4) $$;
revoke execute on function "api"."public_rental_availability"(uuid, uuid, timestamptz, timestamptz) from public;
grant execute on function "api"."public_rental_availability"(uuid, uuid, timestamptz, timestamptz) to anon, authenticated, service_role;

create or replace function "api"."run_rental_due_events"(tenant uuid default null)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."run_rental_due_events"($1) $$;
revoke execute on function "api"."run_rental_due_events"(uuid) from public, anon;
grant execute on function "api"."run_rental_due_events"(uuid) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block-data rentals
-- @bsb-hash sha256:3980c7aba2e1b504b60c9c95b2dbccacaa923c07e1c3060f6a3c311cf342abd0
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rentals', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block rentals@2 managed
-- @bsb-hash sha256:5ba8b07a441babab26d3712c1fed4fd2a612d0052fe631af471ec8adf8a42063
-- Rentals of assets (vehicles, equipment, short-stay units) by the hour, day, night, week or month: rates with seasons, minimum stays and usage allowances, quotes and reservations held against overlap with a turnover buffer, maintenance blocks, check-out and check-in with meter and fuel readings, extras, and late, usage, fuel and damage charges posted on the ledger with the deposit applied, or invoiced every day, week or month through the invoices block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Rentals: assets rented by the hour, day, night, week or month at rates with
-- seasons and minimum stays, held against overlap with a turnover buffer,
-- checked out and in with meter and fuel readings, and charged on the ledger
-- with extras, late returns, usage past the allowance, fuel and damage, or
-- invoiced every day, week or month through the invoices block.

-- A price for renting one asset, or any asset of a kind, per unit of time.
-- quote_rental picks the cheapest rate that covers the period.
-- better_supabase.rental_rates is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rental_rates" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."rental_rates" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rental_rates" add column if not exists "asset_id" uuid references "better_supabase"."assets" ("id") on delete cascade;
alter table "better_supabase"."rental_rates" add column if not exists "asset_kind" text constraint bsb_rental_rates_asset_kind_check check ("asset_kind" is null or length("asset_kind") >= 1 and length("asset_kind") <= 100);
alter table "better_supabase"."rental_rates" add column if not exists "name" text constraint bsb_rental_rates_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."rental_rates" add column if not exists "unit" text constraint bsb_rental_rates_unit_check check ("unit" in ('hour', 'day', 'night', 'week', 'month'));
alter table "better_supabase"."rental_rates" add column if not exists "price" bigint constraint bsb_rental_rates_price_check check ("price" >= 0);
alter table "better_supabase"."rental_rates" add column if not exists "currency" char(3) constraint bsb_rental_rates_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."rental_rates" add column if not exists "min_units" integer not null default 1 constraint bsb_rental_rates_min_units_check check ("min_units" >= 1);
alter table "better_supabase"."rental_rates" add column if not exists "season_from" date;
alter table "better_supabase"."rental_rates" add column if not exists "season_to" date;
alter table "better_supabase"."rental_rates" add column if not exists "included_usage" numeric constraint bsb_rental_rates_included_usage_check check ("included_usage" is null or "included_usage" >= 0);
alter table "better_supabase"."rental_rates" add column if not exists "usage_unit" text constraint bsb_rental_rates_usage_unit_check check ("usage_unit" is null or "usage_unit" ~ '^[a-z][a-z0-9_]{0,40}$');
alter table "better_supabase"."rental_rates" add column if not exists "overage_price" bigint not null default 0 constraint bsb_rental_rates_overage_price_check check ("overage_price" >= 0);
alter table "better_supabase"."rental_rates" add column if not exists "late_price" bigint not null default 0 constraint bsb_rental_rates_late_price_check check ("late_price" >= 0);
alter table "better_supabase"."rental_rates" add column if not exists "grace_minutes" integer not null default 0 constraint bsb_rental_rates_grace_minutes_check check ("grace_minutes" >= 0);
alter table "better_supabase"."rental_rates" add column if not exists "fuel_price" bigint not null default 0 constraint bsb_rental_rates_fuel_price_check check ("fuel_price" >= 0);
alter table "better_supabase"."rental_rates" add column if not exists "deposit" bigint not null default 0 constraint bsb_rental_rates_deposit_check check ("deposit" >= 0);
alter table "better_supabase"."rental_rates" add column if not exists "turnover_minutes" integer not null default 0 constraint bsb_rental_rates_turnover_minutes_check check ("turnover_minutes" >= 0);
alter table "better_supabase"."rental_rates" add column if not exists "billing_interval" text not null default 'on_close' constraint bsb_rental_rates_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month'));
alter table "better_supabase"."rental_rates" add column if not exists "active" boolean not null default true;
alter table "better_supabase"."rental_rates" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."rental_rates" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "rental_rates_id_idx" on "better_supabase"."rental_rates" ("id");
create index if not exists "rental_rates_tenant_idx" on "better_supabase"."rental_rates" ("tenant_id", "asset_kind");
create index if not exists "rental_rates_asset_idx" on "better_supabase"."rental_rates" ("asset_id") where "asset_id" is not null;
alter table "better_supabase"."rental_rates" enable row level security;
grant select on "better_supabase"."rental_rates" to authenticated;
grant all on "better_supabase"."rental_rates" to service_role;
create policy bsb_rental_rates_select on "better_supabase"."rental_rates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- A rental of an asset to a party for a period, or a block that keeps the
-- asset off rent (maintenance, an owner's stay). Prices are copied from the
-- rate when the rental is made, so a later rate change leaves it alone.
-- better_supabase.rentals is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rentals" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."rentals" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rentals" add column if not exists "asset_id" uuid references "better_supabase"."assets" ("id") on delete restrict;
alter table "better_supabase"."rentals" add column if not exists "kind" text not null default 'rental' constraint bsb_rentals_kind_check check ("kind" in ('rental', 'block'));
alter table "better_supabase"."rentals" add column if not exists "party_type" text;
alter table "better_supabase"."rentals" add column if not exists "party_id" text;
alter table "better_supabase"."rentals" add column if not exists "title" text constraint bsb_rentals_title_check check (length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."rentals" add column if not exists "status" text not null default 'reserved' constraint bsb_rentals_status_check check ("status" in ('quote', 'reserved', 'checked_out', 'returned', 'closed', 'cancelled'));
alter table "better_supabase"."rentals" add column if not exists "starts_at" timestamptz;
alter table "better_supabase"."rentals" add column if not exists "ends_at" timestamptz;
alter table "better_supabase"."rentals" add column if not exists "turnover_minutes" integer not null default 0 constraint bsb_rentals_turnover_minutes_check check ("turnover_minutes" >= 0);
alter table "better_supabase"."rentals" add column if not exists "blocked_until" timestamptz;
alter table "better_supabase"."rentals" add column if not exists "rate_id" uuid references "better_supabase"."rental_rates" ("id") on delete set null;
alter table "better_supabase"."rentals" add column if not exists "unit" text constraint bsb_rentals_unit_check check ("unit" is null or "unit" in ('hour', 'day', 'night', 'week', 'month'));
alter table "better_supabase"."rentals" add column if not exists "units" integer constraint bsb_rentals_units_check check ("units" is null or "units" >= 1);
alter table "better_supabase"."rentals" add column if not exists "unit_price" bigint constraint bsb_rentals_unit_price_check check ("unit_price" is null or "unit_price" >= 0);
alter table "better_supabase"."rentals" add column if not exists "currency" char(3) constraint bsb_rentals_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."rentals" add column if not exists "included_usage" numeric;
alter table "better_supabase"."rentals" add column if not exists "usage_unit" text;
alter table "better_supabase"."rentals" add column if not exists "overage_price" bigint not null default 0 constraint bsb_rentals_overage_price_check check ("overage_price" >= 0);
alter table "better_supabase"."rentals" add column if not exists "late_price" bigint not null default 0 constraint bsb_rentals_late_price_check check ("late_price" >= 0);
alter table "better_supabase"."rentals" add column if not exists "grace_minutes" integer not null default 0 constraint bsb_rentals_grace_minutes_check check ("grace_minutes" >= 0);
alter table "better_supabase"."rentals" add column if not exists "fuel_price" bigint not null default 0 constraint bsb_rentals_fuel_price_check check ("fuel_price" >= 0);
alter table "better_supabase"."rentals" add column if not exists "deposit" bigint not null default 0 constraint bsb_rentals_deposit_check check ("deposit" >= 0);
alter table "better_supabase"."rentals" add column if not exists "billing_interval" text not null default 'on_close' constraint bsb_rentals_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month'));
alter table "better_supabase"."rentals" add column if not exists "billing_anchor" date;
alter table "better_supabase"."rentals" add column if not exists "billed_until" timestamptz;
alter table "better_supabase"."rentals" add column if not exists "checked_out_at" timestamptz;
alter table "better_supabase"."rentals" add column if not exists "out_meter" numeric;
alter table "better_supabase"."rentals" add column if not exists "out_fuel" smallint constraint bsb_rentals_out_fuel_check check ("out_fuel" is null or "out_fuel" >= 0 and "out_fuel" <= 100);
alter table "better_supabase"."rentals" add column if not exists "out_notes" text constraint bsb_rentals_out_notes_check check ("out_notes" is null or length("out_notes") <= 4000);
alter table "better_supabase"."rentals" add column if not exists "returned_at" timestamptz;
alter table "better_supabase"."rentals" add column if not exists "in_meter" numeric;
alter table "better_supabase"."rentals" add column if not exists "in_fuel" smallint constraint bsb_rentals_in_fuel_check check ("in_fuel" is null or "in_fuel" >= 0 and "in_fuel" <= 100);
alter table "better_supabase"."rentals" add column if not exists "in_notes" text constraint bsb_rentals_in_notes_check check ("in_notes" is null or length("in_notes") <= 4000);
alter table "better_supabase"."rentals" add column if not exists "closed_at" timestamptz;
alter table "better_supabase"."rentals" add column if not exists "cancelled_at" timestamptz;
alter table "better_supabase"."rentals" add column if not exists "cancel_reason" text constraint bsb_rentals_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000);
alter table "better_supabase"."rentals" add column if not exists "metadata" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."rentals" add column if not exists "created_by" uuid;
alter table "better_supabase"."rentals" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."rentals" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "rentals_id_idx" on "better_supabase"."rentals" ("id");
create index if not exists "rentals_tenant_idx" on "better_supabase"."rentals" ("tenant_id", "status", "starts_at" desc);
create index if not exists "rentals_asset_idx" on "better_supabase"."rentals" ("asset_id", "starts_at");
create index if not exists "rentals_party_idx" on "better_supabase"."rentals" ("tenant_id", "party_type", "party_id");
create index if not exists "rentals_rate_idx" on "better_supabase"."rentals" ("rate_id") where "rate_id" is not null;
create index if not exists "rentals_billing_idx" on "better_supabase"."rentals" ("tenant_id", "billed_until")
  where "billing_interval" <> 'on_close' and "status" in ('checked_out', 'returned');
alter table "better_supabase"."rentals" enable row level security;
grant select on "better_supabase"."rentals" to authenticated;
grant all on "better_supabase"."rentals" to service_role;
create policy bsb_rentals_select on "better_supabase"."rentals"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- What a rental charges: the base rent, extras, and the late, usage, fuel and
-- damage charges of the return. Lines post on the ledger when it closes.
-- better_supabase.rental_lines is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rental_lines" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."rental_lines" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rental_lines" add column if not exists "rental_id" uuid references "better_supabase"."rentals" ("id") on delete cascade;
alter table "better_supabase"."rental_lines" add column if not exists "kind" text constraint bsb_rental_lines_kind_check check ("kind" in ('base', 'extra', 'late', 'usage', 'fuel', 'damage', 'cleaning', 'fee', 'discount'));
alter table "better_supabase"."rental_lines" add column if not exists "description" text constraint bsb_rental_lines_description_check check (length("description") >= 1 and length("description") <= 500);
alter table "better_supabase"."rental_lines" add column if not exists "quantity" numeric not null default 1 constraint bsb_rental_lines_quantity_check check ("quantity" > 0);
alter table "better_supabase"."rental_lines" add column if not exists "unit_price" bigint;
alter table "better_supabase"."rental_lines" add column if not exists "amount" bigint;
alter table "better_supabase"."rental_lines" add column if not exists "currency" char(3);
alter table "better_supabase"."rental_lines" add column if not exists "transaction_id" uuid;
alter table "better_supabase"."rental_lines" add column if not exists "invoice_id" uuid;
alter table "better_supabase"."rental_lines" add column if not exists "created_by" uuid;
alter table "better_supabase"."rental_lines" add column if not exists "created_at" timestamptz not null default clock_timestamp();
create index if not exists "rental_lines_id_idx" on "better_supabase"."rental_lines" ("id");
create index if not exists "rental_lines_created_idx" on "better_supabase"."rental_lines" ("rental_id", "created_at");
create index if not exists "rental_lines_tenant_idx" on "better_supabase"."rental_lines" ("tenant_id", "kind");
create index if not exists "rental_lines_transaction_idx" on "better_supabase"."rental_lines" ("transaction_id") where "transaction_id" is not null;
alter table "better_supabase"."rental_lines" enable row level security;
grant select on "better_supabase"."rental_lines" to authenticated;
grant all on "better_supabase"."rental_lines" to service_role;
create policy bsb_rental_lines_select on "better_supabase"."rental_lines"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- The periods a rental billed every day, week or month has invoiced, one row
-- each: a period bills once, and the rental's billed_until is the end of the
-- last one.
-- better_supabase.rental_periods is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rental_periods" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."rental_periods" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rental_periods" add column if not exists "rental_id" uuid references "better_supabase"."rentals" ("id") on delete cascade;
alter table "better_supabase"."rental_periods" add column if not exists "starts_at" timestamptz;
alter table "better_supabase"."rental_periods" add column if not exists "ends_at" timestamptz;
alter table "better_supabase"."rental_periods" add column if not exists "days" integer constraint bsb_rental_periods_days_check check ("days" >= 0);
alter table "better_supabase"."rental_periods" add column if not exists "nominal_days" integer constraint bsb_rental_periods_nominal_days_check check ("nominal_days" >= 1);
alter table "better_supabase"."rental_periods" add column if not exists "amount" bigint constraint bsb_rental_periods_amount_check check ("amount" >= 0);
alter table "better_supabase"."rental_periods" add column if not exists "currency" char(3);
alter table "better_supabase"."rental_periods" add column if not exists "invoice_id" uuid;
alter table "better_supabase"."rental_periods" add column if not exists "created_by" uuid;
alter table "better_supabase"."rental_periods" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "rental_periods_id_idx" on "better_supabase"."rental_periods" ("id");
create index if not exists "rental_periods_rental_id_idx" on "better_supabase"."rental_periods" ("rental_id");
create index if not exists "rental_periods_tenant_idx" on "better_supabase"."rental_periods" ("tenant_id", "starts_at" desc);
create index if not exists "rental_periods_invoice_idx" on "better_supabase"."rental_periods" ("invoice_id") where "invoice_id" is not null;
alter table "better_supabase"."rental_periods" enable row level security;
grant select on "better_supabase"."rental_periods" to authenticated;
grant all on "better_supabase"."rental_periods" to service_role;
create policy bsb_rental_periods_select on "better_supabase"."rental_periods"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- Creates or updates a rate. item: { id (to update), assetId or assetKind
-- (a rate for one asset, or for every asset of a kind), name, unit (hour,
-- day, night, week, month), price, currency, minUnits, seasonFrom, seasonTo,
-- includedUsage, usageUnit, overagePrice, latePrice, graceMinutes, fuelPrice,
-- deposit, turnoverMinutes, active }. Money is minor units.
create or replace function "better_supabase"."save_rental_rate"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(save_rental_rate.item, '{}'::jsonb);
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
  v_asset uuid := nullif(v_item ->> 'assetId', '')::uuid;
  v_row "better_supabase"."rental_rates"%rowtype;
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_rental_rate.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if v_item ->> 'billingInterval' is not null and v_item ->> 'billingInterval' <> 'on_close' then
    raise exception 'billing every period needs the invoices block' using errcode = '22023', hint = 'RENTAL_BILLING_UNSUPPORTED';
  end if;
  if v_asset is not null and not exists (
    select 1 from "better_supabase"."assets" a where a."id" = v_asset and a."tenant_id" = save_rental_rate.tenant
  ) then
    raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_id is null then
    if v_asset is null and nullif(v_item ->> 'assetKind', '') is null then
      raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
    end if;
    insert into "better_supabase"."rental_rates" ("tenant_id", "asset_id", "asset_kind", "name", "unit", "price", "currency")
    values (save_rental_rate.tenant, v_asset, nullif(v_item ->> 'assetKind', ''),
      coalesce(nullif(trim(v_item ->> 'name'), ''), initcap(coalesce(v_item ->> 'unit', 'day')) || ' rate'),
      coalesce(v_item ->> 'unit', 'day'), (v_item ->> 'price')::bigint, v_item ->> 'currency')
    returning * into v_row;
    v_created := true;
  else
    select * into v_row from "better_supabase"."rental_rates" x where x."id" = v_id and x."tenant_id" = save_rental_rate.tenant for update;
    if not found then
      raise exception 'no such rental rate' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
    end if;
  end if;
  update "better_supabase"."rental_rates" x set
      "asset_id" = case when v_item ? 'assetId' then v_asset else x."asset_id" end,
      "asset_kind" = case when v_item ? 'assetKind' then nullif(v_item ->> 'assetKind', '') else x."asset_kind" end,
      "name" = coalesce(nullif(trim(v_item ->> 'name'), ''), x."name"),
      "unit" = coalesce(v_item ->> 'unit', x."unit"),
      "price" = coalesce((v_item ->> 'price')::bigint, x."price"),
      "currency" = coalesce(v_item ->> 'currency', x."currency"),
      "min_units" = coalesce((v_item ->> 'minUnits')::integer, x."min_units"),
      "season_from" = case when v_item ? 'seasonFrom' then (v_item ->> 'seasonFrom')::date else x."season_from" end,
      "season_to" = case when v_item ? 'seasonTo' then (v_item ->> 'seasonTo')::date else x."season_to" end,
      "included_usage" = case when v_item ? 'includedUsage' then (v_item ->> 'includedUsage')::numeric else x."included_usage" end,
      "usage_unit" = case when v_item ? 'usageUnit' then nullif(v_item ->> 'usageUnit', '') else x."usage_unit" end,
      "overage_price" = coalesce((v_item ->> 'overagePrice')::bigint, x."overage_price"),
      "late_price" = coalesce((v_item ->> 'latePrice')::bigint, x."late_price"),
      "grace_minutes" = coalesce((v_item ->> 'graceMinutes')::integer, x."grace_minutes"),
      "fuel_price" = coalesce((v_item ->> 'fuelPrice')::bigint, x."fuel_price"),
      "deposit" = coalesce((v_item ->> 'deposit')::bigint, x."deposit"),
      "turnover_minutes" = coalesce((v_item ->> 'turnoverMinutes')::integer, x."turnover_minutes"),
      "billing_interval" = coalesce(v_item ->> 'billingInterval', x."billing_interval"),
      "active" = coalesce((v_item ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_row."asset_id" is null and v_row."asset_kind" is null then
    raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind",
      'name', v_row."name", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'minUnits', v_row."min_units",
      'seasonFrom', v_row."season_from", 'seasonTo', v_row."season_to", 'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit",
      'overagePrice', v_row."overage_price"::text, 'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes",
      'fuelPrice', v_row."fuel_price"::text, 'deposit', v_row."deposit"::text, 'turnoverMinutes', v_row."turnover_minutes",
      'billingInterval', v_row."billing_interval", 'active', v_row."active", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation or not_null_violation then
    raise exception 'a rate needs a unit of hour, day, night, week or month, a price of zero or more, a currency code and valid dates and amounts' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."save_rental_rate"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."save_rental_rate"(uuid, jsonb) to authenticated, service_role;

-- The organization's rates: those of one asset and of its kind when asset_id
-- is given, active ones only unless include_inactive.
create or replace function "better_supabase"."list_rental_rates"(tenant uuid, asset_id uuid default null, include_inactive boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rental_rates.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_rental_rates.asset_id is not null then
    select a."kind" into v_kind from "better_supabase"."assets" a
      where a."id" = list_rental_rates.asset_id and a."tenant_id" = list_rental_rates.tenant;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'assetKind', x."asset_kind",
      'name', x."name", 'unit', x."unit", 'price', x."price"::text, 'currency', x."currency", 'minUnits', x."min_units",
      'seasonFrom', x."season_from", 'seasonTo', x."season_to", 'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit",
      'overagePrice', x."overage_price"::text, 'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes",
      'fuelPrice', x."fuel_price"::text, 'deposit', x."deposit"::text, 'turnoverMinutes', x."turnover_minutes",
      'billingInterval', x."billing_interval", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."asset_kind" nulls first, x."unit", x."price"), '[]'::jsonb)
    from "better_supabase"."rental_rates" x
    where x."tenant_id" = list_rental_rates.tenant
      and (coalesce(list_rental_rates.include_inactive, false) or x."active")
      and (list_rental_rates.asset_id is null or x."asset_id" = list_rental_rates.asset_id
        or (x."asset_id" is null and x."asset_kind" = v_kind))
  );
end;
$$;
revoke execute on function "better_supabase"."list_rental_rates"(uuid, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_rental_rates"(uuid, uuid, boolean) to authenticated, service_role;

-- Prices renting an asset from starts_at to ends_at without checking the
-- caller: the given rate, or else the active rate whose season holds the
-- start day in the block's time zone: the asset's own before its kind's, a seasonal rate before one
-- for the whole year, then the cheapest. Modules call it; it isn't granted
-- to anyone.
create or replace function "better_supabase"."rental_price"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_rate "better_supabase"."rental_rates"%rowtype;
  v_units integer;
begin
  select a."kind" into v_kind from "better_supabase"."assets" a
    where a."id" = rental_price.asset_id and a."tenant_id" = rental_price.tenant;
  select q.* into v_rate
  from "better_supabase"."rental_rates" q
  where q."tenant_id" = rental_price.tenant and q."active"
    and (q."asset_id" = rental_price.asset_id or (q."asset_id" is null and q."asset_kind" = v_kind))
    and (rental_price.rate_id is null or q."id" = rental_price.rate_id)
    and (rental_price.rate_id is not null or (
      (q."season_from" is null or q."season_from" <= (rental_price.starts_at at time zone 'UTC')::date)
      and (q."season_to" is null or q."season_to" >= (rental_price.starts_at at time zone 'UTC')::date)))
  order by (q."asset_id" is null), (q."season_from" is null and q."season_to" is null),
    greatest((case q."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, q."min_units") * q."price",
    q."id"
  limit 1;
  if not found then
    return null;
  end if;
  v_units := greatest((case v_rate."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, v_rate."min_units");
  return jsonb_build_object('rateId', v_rate."id", 'rateName', v_rate."name", 'unit', v_rate."unit", 'units', v_units,
    'unitPrice', v_rate."price"::text, 'amount', (v_units * v_rate."price")::text, 'currency', v_rate."currency",
    'includedUsage', (v_rate."included_usage" * v_units)::text, 'usageUnit', v_rate."usage_unit",
    'overagePrice', v_rate."overage_price"::text, 'latePrice', v_rate."late_price"::text, 'graceMinutes', v_rate."grace_minutes",
    'fuelPrice', v_rate."fuel_price"::text, 'deposit', v_rate."deposit"::text, 'turnoverMinutes', v_rate."turnover_minutes",
    'billingInterval', v_rate."billing_interval");
end;
$$;
revoke execute on function "better_supabase"."rental_price"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;

-- The price of renting an asset for a period, as rental_price picks it, and
-- whether the asset is free then.
create or replace function "better_supabase"."quote_rental"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_quote jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_rental.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if quote_rental.starts_at is null or quote_rental.ends_at is null or quote_rental.ends_at <= quote_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(quote_rental.tenant, quote_rental.asset_id, quote_rental.starts_at, quote_rental.ends_at, quote_rental.rate_id);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  return v_quote || jsonb_build_object('available', not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = quote_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(quote_rental.starts_at, quote_rental.ends_at + make_interval(mins => (v_quote ->> 'turnoverMinutes')::integer), '[)')));
end;
$$;
revoke execute on function "better_supabase"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) to authenticated, service_role;

-- The assets (of one kind, or any) that are not retired and that no rental
-- or block holds from starts_at to ends_at, by name.
create or replace function "better_supabase"."list_available_rental_assets"(tenant uuid, kind text, starts_at timestamptz, ends_at timestamptz, page_size integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_available_rental_assets.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_available_rental_assets.starts_at is null or list_available_rental_assets.ends_at is null
    or list_available_rental_assets.ends_at <= list_available_rental_assets.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'name', q."name", 'kind', q."kind") order by q."name"), '[]'::jsonb)
    from (
      select a.* from "better_supabase"."assets" a
      where a."tenant_id" = list_available_rental_assets.tenant
        and a."retired_at" is null and a."status" in ('active', 'maintenance')
        and (list_available_rental_assets.kind is null or a."kind" = list_available_rental_assets.kind)
        and not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = a."id" and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(list_available_rental_assets.starts_at, list_available_rental_assets.ends_at, '[)'))
      order by a."name"
      limit least(greatest(coalesce(list_available_rental_assets.page_size, 100), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) to authenticated, service_role;

-- Rents an asset to a party (a registered subject) from starts_at to ends_at.
-- options: { rateId, unitPrice (overrides the rate's price), deposit,
-- turnoverMinutes, title, metadata, quote (true: a quote that holds nothing
-- until confirm_rental) }. A reservation fails with RENTAL_OVERLAP while
-- another rental or block holds the asset. fields: the extra columns to set.

create or replace function "better_supabase"."create_rental"(tenant uuid, asset_id uuid, party_type text, party_id text, starts_at timestamptz, ends_at timestamptz, options jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(create_rental.options, '{}'::jsonb);
  v_quote jsonb;
  v_asset text;
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_turnover integer;
  v_price bigint;
  v_billing text;
  v_anchor date;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_rental.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  select a."name" into v_asset from "better_supabase"."assets" a
    where a."id" = create_rental.asset_id and a."tenant_id" = create_rental.tenant and a."retired_at" is null;
  if not found then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if create_rental.party_type is null or create_rental.party_id is null
    or not false then
    raise exception 'the renter is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_PARTY_INVALID';
  end if;
  if create_rental.starts_at is null or create_rental.ends_at is null or create_rental.ends_at <= create_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(create_rental.tenant, create_rental.asset_id, create_rental.starts_at, create_rental.ends_at, nullif(v_options ->> 'rateId', '')::uuid);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  v_price := coalesce((v_options ->> 'unitPrice')::bigint, (v_quote ->> 'unitPrice')::bigint);
  v_turnover := coalesce((v_options ->> 'turnoverMinutes')::integer, (v_quote ->> 'turnoverMinutes')::integer);
  if v_price < 0 or v_turnover < 0 or coalesce((v_options ->> 'deposit')::bigint, 0) < 0 then
    raise exception 'prices, deposits and turnover are zero or more' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  v_billing := coalesce(nullif(v_options ->> 'billingInterval', ''), v_quote ->> 'billingInterval', 'on_close');
  if v_billing is not null and v_billing <> 'on_close' then
    raise exception 'billing every period needs the invoices block' using errcode = '22023', hint = 'RENTAL_BILLING_UNSUPPORTED';
  end if;
  begin
    v_anchor := nullif(v_options ->> 'billingAnchor', '')::date;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'billingAnchor is a date' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end;
  if v_anchor is not null and (v_billing = 'on_close' or v_anchor > (create_rental.starts_at at time zone 'UTC')::date) then
    raise exception 'billingAnchor is a day on or before the start of a rental billed every period' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || create_rental.asset_id::text, 0));
  if not coalesce((v_options ->> 'quote')::boolean, false) and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = create_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(create_rental.starts_at, create_rental.ends_at + make_interval(mins => v_turnover), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("tenant_id", "asset_id", "kind", "party_type", "party_id", "title", "status",
    "starts_at", "ends_at", "turnover_minutes", "blocked_until", "rate_id", "unit", "units", "unit_price",
    "currency", "included_usage", "usage_unit", "overage_price", "late_price", "grace_minutes", "fuel_price",
    "deposit", "billing_interval", "billing_anchor", "metadata", "created_by")
  values (create_rental.tenant, create_rental.asset_id, 'rental', create_rental.party_type, create_rental.party_id,
    coalesce(nullif(trim(v_options ->> 'title'), ''), left(v_asset, 190) || ' rental'),
    case when coalesce((v_options ->> 'quote')::boolean, false) then 'quote' else 'reserved' end,
    create_rental.starts_at, create_rental.ends_at, v_turnover, create_rental.ends_at + make_interval(mins => v_turnover),
    (v_quote ->> 'rateId')::uuid, v_quote ->> 'unit', (v_quote ->> 'units')::integer, v_price, v_quote ->> 'currency',
    (v_quote ->> 'includedUsage')::numeric, v_quote ->> 'usageUnit', (v_quote ->> 'overagePrice')::bigint, (v_quote ->> 'latePrice')::bigint,
    (v_quote ->> 'graceMinutes')::integer, (v_quote ->> 'fuelPrice')::bigint,
    coalesce((v_options ->> 'deposit')::bigint, (v_quote ->> 'deposit')::bigint), v_billing, v_anchor,
    coalesce(v_options -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_row;
  null;
  insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'base', (v_quote ->> 'rateName'), v_row."units", v_row."unit_price", v_row."units" * v_row."unit_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "better_supabase"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- Keeps an asset off rent from starts_at to ends_at, for maintenance, a
-- repair or an owner's stay. Fails with RENTAL_OVERLAP while a rental holds it.
create or replace function "better_supabase"."block_rental_asset"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', block_rental_asset.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."assets" a where a."id" = block_rental_asset.asset_id and a."tenant_id" = block_rental_asset.tenant) then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if block_rental_asset.starts_at is null or block_rental_asset.ends_at is null or block_rental_asset.ends_at <= block_rental_asset.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || block_rental_asset.asset_id::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = block_rental_asset.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(block_rental_asset.starts_at, block_rental_asset.ends_at, '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("tenant_id", "asset_id", "kind", "title", "status", "starts_at", "ends_at", "blocked_until", "created_by")
  values (block_rental_asset.tenant, block_rental_asset.asset_id, 'block', coalesce(left(nullif(trim(block_rental_asset.reason), ''), 200), 'Blocked'),
    'reserved', block_rental_asset.starts_at, block_rental_asset.ends_at, block_rental_asset.ends_at, auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) to authenticated, service_role;

-- Turns a quote into a reservation that holds the asset.
-- @bsb-human-only
create or replace function "better_supabase"."confirm_rental"(rental_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = confirm_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" <> 'quote' then
    raise exception 'only a quote can be confirmed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", v_row."blocked_until", '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  update "better_supabase"."rentals" x set "status" = 'reserved', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."confirm_rental"(uuid) from public, anon;
grant execute on function "better_supabase"."confirm_rental"(uuid) to authenticated, service_role;

-- Moves the end of a quote, reservation, rental on the road or block. The
-- base charge is priced again at the rental's unit and price, and the usage
-- allowance grows with it. Fails with RENTAL_OVERLAP when the new period
-- runs into another rental or block.
create or replace function "better_supabase"."extend_rental"(rental_id uuid, ends_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_units integer;
  v_per numeric;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = extend_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved', 'checked_out') then
    raise exception 'only a quote, a reservation or a rental on the road can be extended' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if extend_rental.ends_at is null or extend_rental.ends_at <= v_row."starts_at" then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  if extend_rental.ends_at < v_row."billed_until" then
    raise exception 'a rental can''t end before the periods it has billed' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if v_row."status" <> 'quote' and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", extend_rental.ends_at + make_interval(mins => v_row."turnover_minutes"), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  if v_row."kind" = 'rental' then
    v_per := v_row."included_usage" / v_row."units";
    v_units := greatest((case v_row."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (extend_rental.ends_at - v_row."starts_at")) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer + (case when (v_row."starts_at" at time zone 'UTC') + make_interval(months => (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer) < (extend_rental.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0)) end)::integer,
      coalesce((select q."min_units" from "better_supabase"."rental_rates" q where q."id" = v_row."rate_id"), 1));
    update "better_supabase"."rental_lines" y set "quantity" = v_units, "amount" = v_units * y."unit_price"
      where y."rental_id" = v_row."id" and y."kind" = 'base' and y."transaction_id" is null;
  end if;
  update "better_supabase"."rentals" x set "ends_at" = extend_rental.ends_at,
      "blocked_until" = extend_rental.ends_at + make_interval(mins => x."turnover_minutes"),
      "units" = coalesce(v_units, x."units"),
      "included_usage" = case when v_per is null then x."included_usage" else v_per * v_units end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."extend_rental"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."extend_rental"(uuid, timestamptz) to authenticated, service_role;

-- Hands a reserved asset to the renter. handover: { at (default now), meter,
-- fuel (0 to 100), notes }. A meter reading in the rate's usage unit is also
-- stored on the asset. The deposit is received on the rental's deposit
-- account and stays there until the rental closes.
create or replace function "better_supabase"."check_out_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_handover jsonb := coalesce(check_out_rental.handover, '{}'::jsonb);
  v_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_out_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'reserved' then
    raise exception 'only a reserved rental can be checked out' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_out"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    update "better_supabase"."rentals" x set "status" = 'checked_out', "checked_out_at" = v_at,
        "out_meter" = (v_handover ->> 'meter')::numeric, "out_fuel" = (v_handover ->> 'fuel')::smallint,
        "out_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."out_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."out_meter", v_at, 'rental check-out');
  end if;
  if v_row."deposit" > 0 then
    perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', v_row."deposit"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_row."deposit"))),
        'rentals', v_row."id"::text, 'Deposit received', 'rentals.deposit:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit', memo_params => '{}'::jsonb);
  end if;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_out"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."check_out_rental"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."check_out_rental"(uuid, jsonb) to authenticated, service_role;

-- Takes the asset back. handover: { at (default now), meter, fuel, notes,
-- damages: [{ description, amount }] }. It adds a late charge per started
-- hour past ends_at and the grace minutes, a usage charge past the included
-- usage, a fuel charge per point below the level it left with, and a line
-- per damage. The rental then waits for close_rental.
create or replace function "better_supabase"."check_in_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_handover jsonb := coalesce(check_in_rental.handover, '{}'::jsonb);
  v_at timestamptz;
  v_hours integer;
  v_over numeric;
  v_damage jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_in_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'checked_out' then
    raise exception 'only a rental on the road can be checked in' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_in"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    if v_at < v_row."checked_out_at" then
      raise exception 'a return comes after the check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    update "better_supabase"."rentals" x set "status" = 'returned', "returned_at" = v_at,
        "in_meter" = (v_handover ->> 'meter')::numeric, "in_fuel" = (v_handover ->> 'fuel')::smallint,
        "in_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."in_meter" is not null and v_row."out_meter" is not null and v_row."in_meter" < v_row."out_meter" then
    raise exception 'the meter reads less than at check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end if;
  if v_row."in_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("tenant_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."tenant_id", v_row."asset_id", v_row."usage_unit", v_row."in_meter", v_at, 'rental check-in');
  end if;
  if v_row."late_price" > 0 and v_at > v_row."ends_at" + make_interval(mins => v_row."grace_minutes") then
    v_hours := ceil(extract(epoch from (v_at - v_row."ends_at")) / 3600.0)::integer;
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'late', 'Late return: ' || v_hours || ' h', v_hours, v_row."late_price", v_hours * v_row."late_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  v_over := v_row."in_meter" - v_row."out_meter" - coalesce(v_row."included_usage", 0);
  if v_row."overage_price" > 0 and v_row."included_usage" is not null and v_over > 0 then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'usage', 'Usage past the allowance: ' || v_over || ' ' || coalesce(v_row."usage_unit", ''), v_over, v_row."overage_price", round(v_over * v_row."overage_price")::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  if v_row."fuel_price" > 0 and v_row."in_fuel" < v_row."out_fuel" then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fuel', 'Refuel: ' || (v_row."out_fuel" - v_row."in_fuel") || ' points', v_row."out_fuel" - v_row."in_fuel", v_row."fuel_price", (v_row."out_fuel" - v_row."in_fuel") * v_row."fuel_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  for v_damage in select * from jsonb_array_elements(case when jsonb_typeof(v_handover -> 'damages') = 'array' then v_handover -> 'damages' else '[]'::jsonb end) loop
    if nullif(trim(v_damage ->> 'description'), '') is null or coalesce((v_damage ->> 'amount')::bigint, -1) < 0 then
      raise exception 'a damage has a description and an amount of zero or more' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'damage', left(trim(v_damage ->> 'description'), 500), 1, (v_damage ->> 'amount')::bigint, (v_damage ->> 'amount')::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end loop;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_in"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."check_in_rental"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."check_in_rental"(uuid, jsonb) to authenticated, service_role;

-- Adds a charge to an open rental: kind is extra (a child seat, a trailer,
-- linen), cleaning, damage, fee or discount. unit_price is minor units; a
-- discount takes a positive price and subtracts it.
create or replace function "better_supabase"."add_rental_line"(rental_id uuid, kind text, description text, quantity numeric default 1, unit_price bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_quantity numeric := coalesce(add_rental_line.quantity, 1);
  v_price bigint := coalesce(add_rental_line.unit_price, 0);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = add_rental_line.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" in ('closed', 'cancelled') then
    raise exception 'a closed or cancelled rental takes no more charges' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if add_rental_line.kind is null or add_rental_line.kind not in ('extra', 'cleaning', 'damage', 'fee', 'discount') then
    raise exception 'a charge is an extra, cleaning, damage, fee or discount' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if nullif(trim(add_rental_line.description), '') is null or v_quantity <= 0 or v_price < 0 then
    raise exception 'a charge has a description, a quantity above zero and a price of zero or more' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if add_rental_line.kind = 'discount' then
    v_price := -v_price;
  end if;
  insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", add_rental_line.kind, left(trim(add_rental_line.description), 500), v_quantity, v_price, round(v_quantity * v_price)::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  return jsonb_build_object('id', v_line."id", 'organizationId', v_line."tenant_id", 'rentalId', v_line."rental_id", 'kind', v_line."kind",
      'description', v_line."description", 'quantity', v_line."quantity"::text, 'unitPrice', v_line."unit_price"::text,
      'amount', v_line."amount"::text, 'currency', v_line."currency", 'transactionId', v_line."transaction_id", 'invoiceId', v_line."invoice_id",
      'createdBy', v_line."created_by", 'createdAt', v_line."created_at");
end;
$$;
revoke execute on function "better_supabase"."add_rental_line"(uuid, text, text, numeric, bigint) from public, anon;
grant execute on function "better_supabase"."add_rental_line"(uuid, text, text, numeric, bigint) to authenticated, service_role;

-- Closes a returned rental: the charges not yet posted move to the renter's
-- receivable against rental income in one transaction, the deposit pays what
-- it can of the balance when apply_deposit, and the rest of the deposit goes
-- back to the renter.
-- @bsb-human-only
create or replace function "better_supabase"."close_rental"(rental_id uuid, apply_deposit boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_total bigint;
  v_tx uuid;
  v_held bigint;
  v_apply bigint := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = close_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'returned' then
    raise exception 'only a returned rental can be closed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0) into v_total from "better_supabase"."rental_lines" y
    where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  if v_total < 0 then
    raise exception 'the discounts are more than the charges' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if v_total > 0 then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_total),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_total))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.charge:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  end if;
  v_held := (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0));
  if v_held > 0 then
    if coalesce(close_rental.apply_deposit, true) then
      v_apply := least(v_held, greatest(coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0), 0));
    end if;
    if v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_applied',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_apply))),
        'rentals', v_row."id"::text, 'Deposit applied', 'rentals.deposit_applied:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_applied', memo_params => '{}'::jsonb);
    end if;
    if v_held - v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.deposit_refund',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_held - v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_held - v_apply))),
        'rentals', v_row."id"::text, 'Deposit refunded', 'rentals.deposit_refund:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_refund', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."rentals" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_rental"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."close_rental"(uuid, boolean) to authenticated, service_role;

-- Cancels a quote, reservation or block, which frees the asset. A fee (minor
-- units) is charged to the renter's receivable at once.
create or replace function "better_supabase"."cancel_rental"(rental_id uuid, reason text default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_fee bigint := coalesce(cancel_rental.fee, 0);
  v_tx uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = cancel_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved') then
    raise exception 'only a quote, a reservation or a block can be cancelled' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_fee < 0 or (v_fee > 0 and v_row."kind" = 'block') then
    raise exception 'a cancellation fee is zero or more, and a block has none' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  if v_fee > 0 then
    insert into "better_supabase"."rental_lines" ("tenant_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."tenant_id", v_row."id", 'fee', 'Cancellation fee', 1, v_fee, v_fee, v_row."currency", auth.uid())
    returning * into v_line;
    null;
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_fee))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.cancellation:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."id" = v_line."id";
  end if;
  update "better_supabase"."rentals" x set "status" = 'cancelled', "cancelled_at" = now(),
      "cancel_reason" = nullif(trim(cancel_rental.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_rental"(uuid, text, bigint) from public, anon;
grant execute on function "better_supabase"."cancel_rental"(uuid, text, bigint) to authenticated, service_role;

-- Records a payment from the renter against the rental's receivable. With a
-- reference a second call returns the first payment.
create or replace function "better_supabase"."record_rental_payment"(rental_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = record_rental_payment.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if record_rental_payment.amount is null or record_rental_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'RENTAL_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_rental_payment.reference), '') is not null
    then 'rentals.payment:' || v_row."id"::text || ':' || trim(record_rental_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."tenant_id" = v_row."tenant_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."tenant_id", 'rental.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', record_rental_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."tenant_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -record_rental_payment.amount)),
      'rentals', v_row."id"::text, 'Rental payment', v_key, record_rental_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('rentalId', v_row."id", 'reference', nullif(trim(record_rental_payment.reference), ''))),
      memo_key => 'rental.payment', memo_params => '{}'::jsonb);
    null;
  end if;
  return jsonb_build_object('transactionId', v_tx, 'rentalId', v_row."id", 'amount', record_rental_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "better_supabase"."record_rental_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."record_rental_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

create or replace function "better_supabase"."get_rental"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = get_rental.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = v_row."tenant_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_rental"(uuid) from public, anon;
grant execute on function "better_supabase"."get_rental"(uuid) to authenticated, service_role;

-- Rentals and blocks, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), from and to (the ones that
-- hold the asset in that window, for a calendar), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_rentals"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rentals.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_from timestamptz;
  v_to timestamptz;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rentals.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  begin
    v_from := (v_filters ->> 'from')::timestamptz;
    v_to := (v_filters ->> 'to')::timestamptz;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'from and to are timestamps' using errcode = '22023', hint = 'RENTAL_INVALID';
  end;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind', 'assetId') then
      raise exception 'facet is one of status, kind, assetId' using errcode = '22023', hint = 'RENTAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text when 'assetId' then (x."asset_id")::text end) as v
      from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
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
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsAt', 'createdAt') then
    raise exception 'sort is one of startsAt, createdAt' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."tenant_id" = x."tenant_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_rentals"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_rentals"(uuid, jsonb) to authenticated, service_role;

-- A rental's charges, oldest first.
create or replace function "better_supabase"."list_rental_lines"(rental_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_lines.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'rentalId', y."rental_id", 'kind', y."kind",
      'description', y."description", 'quantity', y."quantity"::text, 'unitPrice', y."unit_price"::text,
      'amount', y."amount"::text, 'currency', y."currency", 'transactionId', y."transaction_id", 'invoiceId', y."invoice_id",
      'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb)
    from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id");
end; $$;
revoke execute on function "better_supabase"."list_rental_lines"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_lines"(uuid) to authenticated, service_role;

-- The periods a rental billed every day, week or month has invoiced, oldest
-- first.
create or replace function "better_supabase"."list_rental_periods"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_periods.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'organizationId', p."tenant_id", 'rentalId', p."rental_id",
      'periodStart', p."starts_at", 'periodEnd', p."ends_at", 'days', p."days", 'nominalDays', p."nominal_days",
      'amount', p."amount"::text, 'currency', p."currency", 'invoiceId', p."invoice_id",
      'createdBy', p."created_by", 'createdAt', p."created_at") order by p."starts_at"), '[]'::jsonb)
    from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_rental_periods"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_periods"(uuid) to authenticated, service_role;

-- Without the invoices block no rental bills every period, so a run invoices
-- nothing.
create or replace function "better_supabase"."run_rental_billing"(tenant uuid, as_of date default null, pro_forma boolean default false, only_rental uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_billing.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  return jsonb_build_object('proForma', coalesce(run_rental_billing.pro_forma, false),
    'asOf', coalesce(run_rental_billing.as_of, current_date), 'invoices', '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) to authenticated, service_role;

-- Catalog extras attachable to a rental with per_rental, per_unit or per_person_per_unit rules (R2).
-- better_supabase.rental_extras is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rental_extras" add column if not exists id uuid default gen_random_uuid();
alter table "better_supabase"."rental_extras" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rental_extras" add column if not exists variant_id uuid;
alter table "better_supabase"."rental_extras" add column if not exists rule text not null default 'per_rental' constraint bsb_rental_extras_rule_check check (rule in ('per_rental', 'per_unit', 'per_person_per_unit'));
alter table "better_supabase"."rental_extras" add column if not exists unit_price bigint not null default 0;
alter table "better_supabase"."rental_extras" add column if not exists currency text not null default 'EUR';
alter table "better_supabase"."rental_extras" add column if not exists active boolean not null default true;
alter table "better_supabase"."rental_extras" add column if not exists created_at timestamptz not null default now();
create index if not exists "rental_extras_id_idx" on "better_supabase"."rental_extras" (id);
alter table "better_supabase"."rental_extras" enable row level security;
grant select, delete on "better_supabase"."rental_extras" to service_role;
create index if not exists bsb_rental_extras_tenant_idx on "better_supabase"."rental_extras" ("tenant_id");

-- Structured handover records (out or in) serving as attachment subjects for photos (R4).
-- better_supabase.rental_handovers is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."rental_handovers" add column if not exists id uuid default gen_random_uuid();
alter table "better_supabase"."rental_handovers" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."rental_handovers" add column if not exists rental_id uuid;
alter table "better_supabase"."rental_handovers" add column if not exists direction text constraint bsb_rental_handovers_direction_check check (direction in ('out', 'in'));
alter table "better_supabase"."rental_handovers" add column if not exists meter numeric;
alter table "better_supabase"."rental_handovers" add column if not exists fuel smallint;
alter table "better_supabase"."rental_handovers" add column if not exists notes text;
alter table "better_supabase"."rental_handovers" add column if not exists recorded_at timestamptz not null default now();
create index if not exists "rental_handovers_id_idx" on "better_supabase"."rental_handovers" (id);
alter table "better_supabase"."rental_handovers" enable row level security;
grant select, delete on "better_supabase"."rental_handovers" to service_role;
create index if not exists bsb_rental_handovers_tenant_idx on "better_supabase"."rental_handovers" ("tenant_id");
create index if not exists bsb_rental_handovers_idx on "better_supabase"."rental_handovers" (rental_id, recorded_at);

-- Due event stamp columns so each reminder fires once (R8).
alter table "better_supabase"."rentals" add column if not exists pickup_reminded_at timestamptz;
alter table "better_supabase"."rentals" add column if not exists return_reminded_at timestamptz;
alter table "better_supabase"."rentals" add column if not exists overdue_emitted_at timestamptz;

-- Public availability read: returns availability and base rate, never the holder (R7).
create or replace function "better_supabase"."public_rental_availability"(
  tenant uuid,
  asset_id uuid default null,
  starts_at timestamptz default null,
  ends_at timestamptz default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'available', not exists (
      select 1 from "better_supabase"."rentals" x
      where x."tenant_id" = public_rental_availability.tenant
        and (public_rental_availability.asset_id is null or x."asset_id" = public_rental_availability.asset_id)
        and x."status"::text in ('reserved', 'checked_out', 'option')
        and public_rental_availability.starts_at is not null
        and public_rental_availability.ends_at is not null
        and tstzrange(x."starts_at", x."ends_at", '[)') && tstzrange(public_rental_availability.starts_at, public_rental_availability.ends_at, '[)')
    )
  );
$$;
grant execute on function "better_supabase"."public_rental_availability"(uuid, uuid, timestamptz, timestamptz) to anon, authenticated, service_role;

-- Emits pickup reminder, return reminder and overdue events once per rental (R8).
create or replace function "better_supabase"."run_rental_due_events"(tenant uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if run_rental_due_events.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'running rental due events across tenants requires service_role' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_due_events.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to run rental due events' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
  end if;
  for v_row in
    update "better_supabase"."rentals" x
      set overdue_emitted_at = now()
      where x."status"::text = 'checked_out'
        and x."ends_at" < now()
        and x.overdue_emitted_at is null
        and (run_rental_due_events.tenant is null or x."tenant_id" = run_rental_due_events.tenant)
      returning x."id" as id, x."tenant_id" as tenant
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."run_rental_due_events"(uuid) from public, anon;
grant execute on function "better_supabase"."run_rental_due_events"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."rental_rates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_rates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_rates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_rates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rentals" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rentals" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rentals" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rentals" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rental_lines" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_lines" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_lines" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_lines" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rental_periods" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_periods" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_periods" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_periods" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."rental_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."rentals"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block-data rentals
-- @bsb-hash sha256:3980c7aba2e1b504b60c9c95b2dbccacaa923c07e1c3060f6a3c311cf342abd0
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rentals', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block rentals@2 managed
-- @bsb-hash sha256:7982e302e031538b691fca0c4bfe9d523aa7dac782b2e20ba8ecfd4c4dfb7a0b
-- Rentals of assets (vehicles, equipment, short-stay units) by the hour, day, night, week or month: rates with seasons, minimum stays and usage allowances, quotes and reservations held against overlap with a turnover buffer, maintenance blocks, check-out and check-in with meter and fuel readings, extras, and late, usage, fuel and damage charges posted on the ledger with the deposit applied, or invoiced every day, week or month through the invoices block.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Rentals: assets rented by the hour, day, night, week or month at rates with
-- seasons and minimum stays, held against overlap with a turnover buffer,
-- checked out and in with meter and fuel readings, and charged on the ledger
-- with extras, late returns, usage past the allowance, fuel and damage, or
-- invoiced every day, week or month through the invoices block.

-- A price for renting one asset, or any asset of a kind, per unit of time.
-- quote_rental picks the cheapest rate that covers the period.
create table "better_supabase"."rental_rates" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "asset_id" uuid references "better_supabase"."assets" ("id") on delete cascade,
  "asset_kind" text constraint bsb_rental_rates_asset_kind_check check ("asset_kind" is null or length("asset_kind") >= 1 and length("asset_kind") <= 100),
  "name" text not null constraint bsb_rental_rates_name_check check (length("name") >= 1 and length("name") <= 200),
  "unit" text not null constraint bsb_rental_rates_unit_check check ("unit" in ('hour', 'day', 'night', 'week', 'month')),
  -- Minor units of currency per unit (ADR 0037).
  "price" bigint not null constraint bsb_rental_rates_price_check check ("price" >= 0),
  "currency" char(3) not null constraint bsb_rental_rates_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- The fewest units a rental at this rate pays for: a minimum stay.
  "min_units" integer not null default 1 constraint bsb_rental_rates_min_units_check check ("min_units" >= 1),
  -- A season: the rate applies to rentals that start in it.
  "season_from" date,
  "season_to" date,
  -- Usage included per unit, such as 200 km a day or 8 engine hours a day.
  "included_usage" numeric constraint bsb_rental_rates_included_usage_check check ("included_usage" is null or "included_usage" >= 0),
  "usage_unit" text constraint bsb_rental_rates_usage_unit_check check ("usage_unit" is null or "usage_unit" ~ '^[a-z][a-z0-9_]{0,40}$'),
  -- Per usage unit past the included usage.
  "overage_price" bigint not null default 0 constraint bsb_rental_rates_overage_price_check check ("overage_price" >= 0),
  -- Per started hour returned late, after grace_minutes.
  "late_price" bigint not null default 0 constraint bsb_rental_rates_late_price_check check ("late_price" >= 0),
  "grace_minutes" integer not null default 0 constraint bsb_rental_rates_grace_minutes_check check ("grace_minutes" >= 0),
  -- Per percentage point of fuel or charge missing on return.
  "fuel_price" bigint not null default 0 constraint bsb_rental_rates_fuel_price_check check ("fuel_price" >= 0),
  "deposit" bigint not null default 0 constraint bsb_rental_rates_deposit_check check ("deposit" >= 0),
  -- Time the asset stays unavailable after a rental, for cleaning or transport.
  "turnover_minutes" integer not null default 0 constraint bsb_rental_rates_turnover_minutes_check check ("turnover_minutes" >= 0),
  -- How a rental at this rate bills: once when it closes, or every day, week
  -- or month through the invoices block.
  "billing_interval" text not null default 'on_close' constraint bsb_rental_rates_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month')),
  "active" boolean not null default true,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_rental_rates_check check ("season_to" is null or "season_from" is null or "season_to" >= "season_from")
);
create index "rental_rates_tenant_idx" on "better_supabase"."rental_rates" ("org_id", "asset_kind");
create index "rental_rates_asset_idx" on "better_supabase"."rental_rates" ("asset_id") where "asset_id" is not null;
alter table "better_supabase"."rental_rates" enable row level security;
revoke all on "better_supabase"."rental_rates" from public, anon, authenticated;
grant select on "better_supabase"."rental_rates" to authenticated;
grant all on "better_supabase"."rental_rates" to service_role;
create policy bsb_rental_rates_read on "better_supabase"."rental_rates"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- A rental of an asset to a party for a period, or a block that keeps the
-- asset off rent (maintenance, an owner's stay). Prices are copied from the
-- rate when the rental is made, so a later rate change leaves it alone.
create table "better_supabase"."rentals" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "asset_id" uuid not null references "better_supabase"."assets" ("id") on delete restrict,
  "kind" text not null default 'rental' constraint bsb_rentals_kind_check check ("kind" in ('rental', 'block')),
  -- The renter: a registered subject such as a contact. Null on a block.
  "party_type" text,
  "party_id" text,
  "title" text not null constraint bsb_rentals_title_check check (length("title") >= 1 and length("title") <= 200),
  "status" text not null default 'reserved' constraint bsb_rentals_status_check check ("status" in ('quote', 'reserved', 'checked_out', 'returned', 'closed', 'cancelled')),
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  "turnover_minutes" integer not null default 0 constraint bsb_rentals_turnover_minutes_check check ("turnover_minutes" >= 0),
  -- ends_at plus the turnover: the asset is held until then.
  "blocked_until" timestamptz not null,
  "rate_id" uuid references "better_supabase"."rental_rates" ("id") on delete set null,
  "unit" text constraint bsb_rentals_unit_check check ("unit" is null or "unit" in ('hour', 'day', 'night', 'week', 'month')),
  "units" integer constraint bsb_rentals_units_check check ("units" is null or "units" >= 1),
  "unit_price" bigint constraint bsb_rentals_unit_price_check check ("unit_price" is null or "unit_price" >= 0),
  "currency" char(3) constraint bsb_rentals_currency_check check ("currency" is null or "currency" ~ '^[A-Z]{3}$'),
  -- The usage included over the whole rental.
  "included_usage" numeric,
  "usage_unit" text,
  "overage_price" bigint not null default 0 constraint bsb_rentals_overage_price_check check ("overage_price" >= 0),
  "late_price" bigint not null default 0 constraint bsb_rentals_late_price_check check ("late_price" >= 0),
  "grace_minutes" integer not null default 0 constraint bsb_rentals_grace_minutes_check check ("grace_minutes" >= 0),
  "fuel_price" bigint not null default 0 constraint bsb_rentals_fuel_price_check check ("fuel_price" >= 0),
  "deposit" bigint not null default 0 constraint bsb_rentals_deposit_check check ("deposit" >= 0),
  "billing_interval" text not null default 'on_close' constraint bsb_rentals_billing_interval_check check ("billing_interval" in ('on_close', 'day', 'week', 'month')),
  -- The day billing periods count from, such as the 1st of the month; null
  -- counts from the start day.
  "billing_anchor" date,
  -- The end of the last period billed: the next run starts there.
  "billed_until" timestamptz,
  "checked_out_at" timestamptz,
  -- The meter (odometer, hour meter) and fuel or charge level, 0 to 100.
  "out_meter" numeric,
  "out_fuel" smallint constraint bsb_rentals_out_fuel_check check ("out_fuel" is null or "out_fuel" >= 0 and "out_fuel" <= 100),
  "out_notes" text constraint bsb_rentals_out_notes_check check ("out_notes" is null or length("out_notes") <= 4000),
  "returned_at" timestamptz,
  "in_meter" numeric,
  "in_fuel" smallint constraint bsb_rentals_in_fuel_check check ("in_fuel" is null or "in_fuel" >= 0 and "in_fuel" <= 100),
  "in_notes" text constraint bsb_rentals_in_notes_check check ("in_notes" is null or length("in_notes") <= 4000),
  "closed_at" timestamptz,
  "cancelled_at" timestamptz,
  "cancel_reason" text constraint bsb_rentals_cancel_reason_check check ("cancel_reason" is null or length("cancel_reason") <= 2000),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_rentals_check check ("ends_at" > "starts_at"),
  constraint bsb_rentals_check1 check ("kind" = 'rental' or "billing_interval" = 'on_close'),
  constraint bsb_rentals_check2 check ("blocked_until" >= "ends_at"),
  constraint bsb_rentals_check3 check ("kind" = 'block' or ("party_type" is not null and "party_id" is not null
    and "unit" is not null and "units" is not null and "unit_price" is not null and "currency" is not null))
);
create index "rentals_tenant_idx" on "better_supabase"."rentals" ("org_id", "status", "starts_at" desc);
create index "rentals_asset_idx" on "better_supabase"."rentals" ("asset_id", "starts_at");
create index "rentals_party_idx" on "better_supabase"."rentals" ("org_id", "party_type", "party_id");
create index "rentals_rate_idx" on "better_supabase"."rentals" ("rate_id") where "rate_id" is not null;
create index "rentals_billing_idx" on "better_supabase"."rentals" ("org_id", "billed_until")
  where "billing_interval" <> 'on_close' and "status" in ('checked_out', 'returned');
alter table "better_supabase"."rentals" enable row level security;
revoke all on "better_supabase"."rentals" from public, anon, authenticated;
grant select on "better_supabase"."rentals" to authenticated;
grant all on "better_supabase"."rentals" to service_role;
create policy bsb_rentals_read on "better_supabase"."rentals"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- What a rental charges: the base rent, extras, and the late, usage, fuel and
-- damage charges of the return. Lines post on the ledger when it closes.
create table "better_supabase"."rental_lines" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "rental_id" uuid not null references "better_supabase"."rentals" ("id") on delete cascade,
  "kind" text not null constraint bsb_rental_lines_kind_check check ("kind" in ('base', 'extra', 'late', 'usage', 'fuel', 'damage', 'cleaning', 'fee', 'discount')),
  "description" text not null constraint bsb_rental_lines_description_check check (length("description") >= 1 and length("description") <= 500),
  "quantity" numeric not null default 1 constraint bsb_rental_lines_quantity_check check ("quantity" > 0),
  "unit_price" bigint not null,
  "amount" bigint not null,
  "currency" char(3) not null,
  -- The ledger transaction the line posted in; null until the rental closes.
  "transaction_id" uuid,
  -- The invoice the line went on, for a rental billed every period.
  "invoice_id" uuid,
  "created_by" uuid,
  -- clock_timestamp, so the lines of one transaction keep their order.
  "created_at" timestamptz not null default clock_timestamp(),
  constraint bsb_rental_lines_check check (("kind" = 'discount') = ("amount" < 0) or "amount" = 0)
);
create index "rental_lines_created_idx" on "better_supabase"."rental_lines" ("rental_id", "created_at");
create index "rental_lines_tenant_idx" on "better_supabase"."rental_lines" ("org_id", "kind");
create index "rental_lines_transaction_idx" on "better_supabase"."rental_lines" ("transaction_id") where "transaction_id" is not null;
alter table "better_supabase"."rental_lines" enable row level security;
revoke all on "better_supabase"."rental_lines" from public, anon, authenticated;
grant select on "better_supabase"."rental_lines" to authenticated;
grant all on "better_supabase"."rental_lines" to service_role;
create policy bsb_rental_lines_read on "better_supabase"."rental_lines"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- The periods a rental billed every day, week or month has invoiced, one row
-- each: a period bills once, and the rental's billed_until is the end of the
-- last one.
create table "better_supabase"."rental_periods" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "rental_id" uuid not null references "better_supabase"."rentals" ("id") on delete cascade,
  "starts_at" timestamptz not null,
  "ends_at" timestamptz not null,
  -- The days the rental held the asset in the period, and the period's days.
  "days" integer not null constraint bsb_rental_periods_days_check check ("days" >= 0),
  "nominal_days" integer not null constraint bsb_rental_periods_nominal_days_check check ("nominal_days" >= 1),
  "amount" bigint not null constraint bsb_rental_periods_amount_check check ("amount" >= 0),
  "currency" char(3) not null,
  -- The draft invoice the period went on; null when it charged nothing.
  "invoice_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_rental_periods_check check ("ends_at" > "starts_at"),
  unique ("rental_id", "starts_at")
);
create index "rental_periods_tenant_idx" on "better_supabase"."rental_periods" ("org_id", "starts_at" desc);
create index "rental_periods_invoice_idx" on "better_supabase"."rental_periods" ("invoice_id") where "invoice_id" is not null;
alter table "better_supabase"."rental_periods" enable row level security;
revoke all on "better_supabase"."rental_periods" from public, anon, authenticated;
grant select on "better_supabase"."rental_periods" to authenticated;
grant all on "better_supabase"."rental_periods" to service_role;
create policy bsb_rental_periods_read on "better_supabase"."rental_periods"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))));

-- Creates or updates a rate. item: { id (to update), assetId or assetKind
-- (a rate for one asset, or for every asset of a kind), name, unit (hour,
-- day, night, week, month), price, currency, minUnits, seasonFrom, seasonTo,
-- includedUsage, usageUnit, overagePrice, latePrice, graceMinutes, fuelPrice,
-- deposit, turnoverMinutes, active }. Money is minor units.
create or replace function "better_supabase"."save_rental_rate"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(save_rental_rate.item, '{}'::jsonb);
  v_id uuid := nullif(v_item ->> 'id', '')::uuid;
  v_asset uuid := nullif(v_item ->> 'assetId', '')::uuid;
  v_row "better_supabase"."rental_rates"%rowtype;
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_rental_rate.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if v_item ->> 'billingInterval' is not null and v_item ->> 'billingInterval' <> 'on_close' then
    raise exception 'billing every period needs the invoices block' using errcode = '22023', hint = 'RENTAL_BILLING_UNSUPPORTED';
  end if;
  if v_asset is not null and not exists (
    select 1 from "better_supabase"."assets" a where a."id" = v_asset and a."org_id" = save_rental_rate.tenant
  ) then
    raise exception 'the asset is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_id is null then
    if v_asset is null and nullif(v_item ->> 'assetKind', '') is null then
      raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
    end if;
    insert into "better_supabase"."rental_rates" ("org_id", "asset_id", "asset_kind", "name", "unit", "price", "currency")
    values (save_rental_rate.tenant, v_asset, nullif(v_item ->> 'assetKind', ''),
      coalesce(nullif(trim(v_item ->> 'name'), ''), initcap(coalesce(v_item ->> 'unit', 'day')) || ' rate'),
      coalesce(v_item ->> 'unit', 'day'), (v_item ->> 'price')::bigint, v_item ->> 'currency')
    returning * into v_row;
    v_created := true;
  else
    select * into v_row from "better_supabase"."rental_rates" x where x."id" = v_id and x."org_id" = save_rental_rate.tenant for update;
    if not found then
      raise exception 'no such rental rate' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
    end if;
  end if;
  update "better_supabase"."rental_rates" x set
      "asset_id" = case when v_item ? 'assetId' then v_asset else x."asset_id" end,
      "asset_kind" = case when v_item ? 'assetKind' then nullif(v_item ->> 'assetKind', '') else x."asset_kind" end,
      "name" = coalesce(nullif(trim(v_item ->> 'name'), ''), x."name"),
      "unit" = coalesce(v_item ->> 'unit', x."unit"),
      "price" = coalesce((v_item ->> 'price')::bigint, x."price"),
      "currency" = coalesce(v_item ->> 'currency', x."currency"),
      "min_units" = coalesce((v_item ->> 'minUnits')::integer, x."min_units"),
      "season_from" = case when v_item ? 'seasonFrom' then (v_item ->> 'seasonFrom')::date else x."season_from" end,
      "season_to" = case when v_item ? 'seasonTo' then (v_item ->> 'seasonTo')::date else x."season_to" end,
      "included_usage" = case when v_item ? 'includedUsage' then (v_item ->> 'includedUsage')::numeric else x."included_usage" end,
      "usage_unit" = case when v_item ? 'usageUnit' then nullif(v_item ->> 'usageUnit', '') else x."usage_unit" end,
      "overage_price" = coalesce((v_item ->> 'overagePrice')::bigint, x."overage_price"),
      "late_price" = coalesce((v_item ->> 'latePrice')::bigint, x."late_price"),
      "grace_minutes" = coalesce((v_item ->> 'graceMinutes')::integer, x."grace_minutes"),
      "fuel_price" = coalesce((v_item ->> 'fuelPrice')::bigint, x."fuel_price"),
      "deposit" = coalesce((v_item ->> 'deposit')::bigint, x."deposit"),
      "turnover_minutes" = coalesce((v_item ->> 'turnoverMinutes')::integer, x."turnover_minutes"),
      "billing_interval" = coalesce(v_item ->> 'billingInterval', x."billing_interval"),
      "active" = coalesce((v_item ->> 'active')::boolean, x."active"),
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  if v_row."asset_id" is null and v_row."asset_kind" is null then
    raise exception 'a rate names an asset or an asset kind' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
  end if;
  if v_created then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id", 'assetKind', v_row."asset_kind",
      'name', v_row."name", 'unit', v_row."unit", 'price', v_row."price"::text, 'currency', v_row."currency", 'minUnits', v_row."min_units",
      'seasonFrom', v_row."season_from", 'seasonTo', v_row."season_to", 'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit",
      'overagePrice', v_row."overage_price"::text, 'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes",
      'fuelPrice', v_row."fuel_price"::text, 'deposit', v_row."deposit"::text, 'turnoverMinutes', v_row."turnover_minutes",
      'billingInterval', v_row."billing_interval", 'active', v_row."active", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation or not_null_violation then
    raise exception 'a rate needs a unit of hour, day, night, week or month, a price of zero or more, a currency code and valid dates and amounts' using errcode = '22023', hint = 'RENTAL_RATE_INVALID';
end;
$$;
revoke execute on function "better_supabase"."save_rental_rate"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."save_rental_rate"(uuid, jsonb) to authenticated, service_role;

-- The organization's rates: those of one asset and of its kind when asset_id
-- is given, active ones only unless include_inactive.
create or replace function "better_supabase"."list_rental_rates"(tenant uuid, asset_id uuid default null, include_inactive boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rental_rates.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_rental_rates.asset_id is not null then
    select a."kind" into v_kind from "better_supabase"."assets" a
      where a."id" = list_rental_rates.asset_id and a."org_id" = list_rental_rates.tenant;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id", 'assetKind', x."asset_kind",
      'name', x."name", 'unit', x."unit", 'price', x."price"::text, 'currency', x."currency", 'minUnits', x."min_units",
      'seasonFrom', x."season_from", 'seasonTo', x."season_to", 'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit",
      'overagePrice', x."overage_price"::text, 'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes",
      'fuelPrice', x."fuel_price"::text, 'deposit', x."deposit"::text, 'turnoverMinutes', x."turnover_minutes",
      'billingInterval', x."billing_interval", 'active', x."active", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."asset_kind" nulls first, x."unit", x."price"), '[]'::jsonb)
    from "better_supabase"."rental_rates" x
    where x."org_id" = list_rental_rates.tenant
      and (coalesce(list_rental_rates.include_inactive, false) or x."active")
      and (list_rental_rates.asset_id is null or x."asset_id" = list_rental_rates.asset_id
        or (x."asset_id" is null and x."asset_kind" = v_kind))
  );
end;
$$;
revoke execute on function "better_supabase"."list_rental_rates"(uuid, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_rental_rates"(uuid, uuid, boolean) to authenticated, service_role;

-- Prices renting an asset from starts_at to ends_at without checking the
-- caller: the given rate, or else the active rate whose season holds the
-- start day in the block's time zone: the asset's own before its kind's, a seasonal rate before one
-- for the whole year, then the cheapest. Modules call it; it isn't granted
-- to anyone.
create or replace function "better_supabase"."rental_price"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_kind text;
  v_rate "better_supabase"."rental_rates"%rowtype;
  v_units integer;
begin
  select a."kind" into v_kind from "better_supabase"."assets" a
    where a."id" = rental_price.asset_id and a."org_id" = rental_price.tenant;
  select q.* into v_rate
  from "better_supabase"."rental_rates" q
  where q."org_id" = rental_price.tenant and q."active"
    and (q."asset_id" = rental_price.asset_id or (q."asset_id" is null and q."asset_kind" = v_kind))
    and (rental_price.rate_id is null or q."id" = rental_price.rate_id)
    and (rental_price.rate_id is not null or (
      (q."season_from" is null or q."season_from" <= (rental_price.starts_at at time zone 'UTC')::date)
      and (q."season_to" is null or q."season_to" >= (rental_price.starts_at at time zone 'UTC')::date)))
  order by (q."asset_id" is null), (q."season_from" is null and q."season_to" is null),
    greatest((case q."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, q."min_units") * q."price",
    q."id"
  limit 1;
  if not found then
    return null;
  end if;
  v_units := greatest((case v_rate."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (rental_price.ends_at - rental_price.starts_at)) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer + (case when (rental_price.starts_at at time zone 'UTC') + make_interval(months => (extract(year from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))) * 12 + extract(month from age((rental_price.ends_at at time zone 'UTC'), (rental_price.starts_at at time zone 'UTC'))))::integer) < (rental_price.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((rental_price.ends_at at time zone 'UTC') - (rental_price.starts_at at time zone 'UTC'))) / 86400.0)) end)::integer, v_rate."min_units");
  return jsonb_build_object('rateId', v_rate."id", 'rateName', v_rate."name", 'unit', v_rate."unit", 'units', v_units,
    'unitPrice', v_rate."price"::text, 'amount', (v_units * v_rate."price")::text, 'currency', v_rate."currency",
    'includedUsage', (v_rate."included_usage" * v_units)::text, 'usageUnit', v_rate."usage_unit",
    'overagePrice', v_rate."overage_price"::text, 'latePrice', v_rate."late_price"::text, 'graceMinutes', v_rate."grace_minutes",
    'fuelPrice', v_rate."fuel_price"::text, 'deposit', v_rate."deposit"::text, 'turnoverMinutes', v_rate."turnover_minutes",
    'billingInterval', v_rate."billing_interval");
end;
$$;
revoke execute on function "better_supabase"."rental_price"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon, authenticated;

-- The price of renting an asset for a period, as rental_price picks it, and
-- whether the asset is free then.
create or replace function "better_supabase"."quote_rental"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, rate_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_quote jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', quote_rental.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if quote_rental.starts_at is null or quote_rental.ends_at is null or quote_rental.ends_at <= quote_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(quote_rental.tenant, quote_rental.asset_id, quote_rental.starts_at, quote_rental.ends_at, quote_rental.rate_id);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  return v_quote || jsonb_build_object('available', not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = quote_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(quote_rental.starts_at, quote_rental.ends_at + make_interval(mins => (v_quote ->> 'turnoverMinutes')::integer), '[)')));
end;
$$;
revoke execute on function "better_supabase"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) from public, anon;
grant execute on function "better_supabase"."quote_rental"(uuid, uuid, timestamptz, timestamptz, uuid) to authenticated, service_role;

-- The assets (of one kind, or any) that are not retired and that no rental
-- or block holds from starts_at to ends_at, by name.
create or replace function "better_supabase"."list_available_rental_assets"(tenant uuid, kind text, starts_at timestamptz, ends_at timestamptz, page_size integer default 100)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_available_rental_assets.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if list_available_rental_assets.starts_at is null or list_available_rental_assets.ends_at is null
    or list_available_rental_assets.ends_at <= list_available_rental_assets.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'name', q."name", 'kind', q."kind") order by q."name"), '[]'::jsonb)
    from (
      select a.* from "better_supabase"."assets" a
      where a."org_id" = list_available_rental_assets.tenant
        and a."retired_at" is null and a."status" in ('active', 'maintenance')
        and (list_available_rental_assets.kind is null or a."kind" = list_available_rental_assets.kind)
        and not exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = a."id" and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(list_available_rental_assets.starts_at, list_available_rental_assets.ends_at, '[)'))
      order by a."name"
      limit least(greatest(coalesce(list_available_rental_assets.page_size, 100), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) from public, anon;
grant execute on function "better_supabase"."list_available_rental_assets"(uuid, text, timestamptz, timestamptz, integer) to authenticated, service_role;

-- Rents an asset to a party (a registered subject) from starts_at to ends_at.
-- options: { rateId, unitPrice (overrides the rate's price), deposit,
-- turnoverMinutes, title, metadata, quote (true: a quote that holds nothing
-- until confirm_rental) }. A reservation fails with RENTAL_OVERLAP while
-- another rental or block holds the asset. fields: the extra columns to set.

create or replace function "better_supabase"."create_rental"(tenant uuid, asset_id uuid, party_type text, party_id text, starts_at timestamptz, ends_at timestamptz, options jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_options jsonb := coalesce(create_rental.options, '{}'::jsonb);
  v_quote jsonb;
  v_asset text;
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_turnover integer;
  v_price bigint;
  v_billing text;
  v_anchor date;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_rental.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  select a."name" into v_asset from "better_supabase"."assets" a
    where a."id" = create_rental.asset_id and a."org_id" = create_rental.tenant and a."retired_at" is null;
  if not found then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if create_rental.party_type is null or create_rental.party_id is null
    or not false then
    raise exception 'the renter is unknown or not in this organization' using errcode = '22023', hint = 'RENTAL_PARTY_INVALID';
  end if;
  if create_rental.starts_at is null or create_rental.ends_at is null or create_rental.ends_at <= create_rental.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  v_quote := "better_supabase"."rental_price"(create_rental.tenant, create_rental.asset_id, create_rental.starts_at, create_rental.ends_at, nullif(v_options ->> 'rateId', '')::uuid);
  if v_quote is null then
    raise exception 'no active rate prices this asset for this period' using errcode = 'P0002', hint = 'RENTAL_RATE_NOT_FOUND';
  end if;
  v_price := coalesce((v_options ->> 'unitPrice')::bigint, (v_quote ->> 'unitPrice')::bigint);
  v_turnover := coalesce((v_options ->> 'turnoverMinutes')::integer, (v_quote ->> 'turnoverMinutes')::integer);
  if v_price < 0 or v_turnover < 0 or coalesce((v_options ->> 'deposit')::bigint, 0) < 0 then
    raise exception 'prices, deposits and turnover are zero or more' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  v_billing := coalesce(nullif(v_options ->> 'billingInterval', ''), v_quote ->> 'billingInterval', 'on_close');
  if v_billing is not null and v_billing <> 'on_close' then
    raise exception 'billing every period needs the invoices block' using errcode = '22023', hint = 'RENTAL_BILLING_UNSUPPORTED';
  end if;
  begin
    v_anchor := nullif(v_options ->> 'billingAnchor', '')::date;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'billingAnchor is a date' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end;
  if v_anchor is not null and (v_billing = 'on_close' or v_anchor > (create_rental.starts_at at time zone 'UTC')::date) then
    raise exception 'billingAnchor is a day on or before the start of a rental billed every period' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || create_rental.asset_id::text, 0));
  if not coalesce((v_options ->> 'quote')::boolean, false) and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = create_rental.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(create_rental.starts_at, create_rental.ends_at + make_interval(mins => v_turnover), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("org_id", "asset_id", "kind", "party_type", "party_id", "title", "status",
    "starts_at", "ends_at", "turnover_minutes", "blocked_until", "rate_id", "unit", "units", "unit_price",
    "currency", "included_usage", "usage_unit", "overage_price", "late_price", "grace_minutes", "fuel_price",
    "deposit", "billing_interval", "billing_anchor", "metadata", "created_by")
  values (create_rental.tenant, create_rental.asset_id, 'rental', create_rental.party_type, create_rental.party_id,
    coalesce(nullif(trim(v_options ->> 'title'), ''), left(v_asset, 190) || ' rental'),
    case when coalesce((v_options ->> 'quote')::boolean, false) then 'quote' else 'reserved' end,
    create_rental.starts_at, create_rental.ends_at, v_turnover, create_rental.ends_at + make_interval(mins => v_turnover),
    (v_quote ->> 'rateId')::uuid, v_quote ->> 'unit', (v_quote ->> 'units')::integer, v_price, v_quote ->> 'currency',
    (v_quote ->> 'includedUsage')::numeric, v_quote ->> 'usageUnit', (v_quote ->> 'overagePrice')::bigint, (v_quote ->> 'latePrice')::bigint,
    (v_quote ->> 'graceMinutes')::integer, (v_quote ->> 'fuelPrice')::bigint,
    coalesce((v_options ->> 'deposit')::bigint, (v_quote ->> 'deposit')::bigint), v_billing, v_anchor,
    coalesce(v_options -> 'metadata', '{}'::jsonb), auth.uid())
  returning * into v_row;
  null;
  insert into "better_supabase"."rental_lines" ("org_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."org_id", v_row."id", 'base', (v_quote ->> 'rateName'), v_row."units", v_row."unit_price", v_row."units" * v_row."unit_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "better_supabase"."create_rental"(uuid, uuid, text, text, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- Keeps an asset off rent from starts_at to ends_at, for maintenance, a
-- repair or an owner's stay. Fails with RENTAL_OVERLAP while a rental holds it.
create or replace function "better_supabase"."block_rental_asset"(tenant uuid, asset_id uuid, starts_at timestamptz, ends_at timestamptz, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', block_rental_asset.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."assets" a where a."id" = block_rental_asset.asset_id and a."org_id" = block_rental_asset.tenant) then
    raise exception 'the asset is unknown, retired or not in this organization' using errcode = '22023', hint = 'RENTAL_ASSET_INVALID';
  end if;
  if block_rental_asset.starts_at is null or block_rental_asset.ends_at is null or block_rental_asset.ends_at <= block_rental_asset.starts_at then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || block_rental_asset.asset_id::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = block_rental_asset.asset_id and o."id" is distinct from null::uuid
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(block_rental_asset.starts_at, block_rental_asset.ends_at, '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  insert into "better_supabase"."rentals" ("org_id", "asset_id", "kind", "title", "status", "starts_at", "ends_at", "blocked_until", "created_by")
  values (block_rental_asset.tenant, block_rental_asset.asset_id, 'block', coalesce(left(nullif(trim(block_rental_asset.reason), ''), 200), 'Blocked'),
    'reserved', block_rental_asset.starts_at, block_rental_asset.ends_at, block_rental_asset.ends_at, auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."block_rental_asset"(uuid, uuid, timestamptz, timestamptz, text) to authenticated, service_role;

-- Turns a quote into a reservation that holds the asset.
-- @bsb-human-only
create or replace function "better_supabase"."confirm_rental"(rental_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = confirm_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" <> 'quote' then
    raise exception 'only a quote can be confirmed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", v_row."blocked_until", '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  update "better_supabase"."rentals" x set "status" = 'reserved', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."confirm_rental"(uuid) from public, anon;
grant execute on function "better_supabase"."confirm_rental"(uuid) to authenticated, service_role;

-- Moves the end of a quote, reservation, rental on the road or block. The
-- base charge is priced again at the rental's unit and price, and the usage
-- allowance grows with it. Fails with RENTAL_OVERLAP when the new period
-- runs into another rental or block.
create or replace function "better_supabase"."extend_rental"(rental_id uuid, ends_at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_units integer;
  v_per numeric;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = extend_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved', 'checked_out') then
    raise exception 'only a quote, a reservation or a rental on the road can be extended' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if extend_rental.ends_at is null or extend_rental.ends_at <= v_row."starts_at" then
    raise exception 'a rental ends after it starts' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  if extend_rental.ends_at < v_row."billed_until" then
    raise exception 'a rental can''t end before the periods it has billed' using errcode = '22023', hint = 'RENTAL_PERIOD_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('rentals.asset:' || v_row."asset_id"::text, 0));
  if v_row."status" <> 'quote' and exists (
      select 1 from "better_supabase"."rentals" o
      where o."asset_id" = v_row."asset_id" and o."id" is distinct from v_row."id"
        and o."status" in ('reserved', 'checked_out')
        and tstzrange(o."starts_at", case when o."status" = 'checked_out' then greatest(o."blocked_until", now()) else o."blocked_until" end, '[)')
          && tstzrange(v_row."starts_at", extend_rental.ends_at + make_interval(mins => v_row."turnover_minutes"), '[)')) then
    raise exception 'another rental or block holds this asset in this period' using errcode = 'PT409', hint = 'RENTAL_OVERLAP';
  end if;
  if v_row."kind" = 'rental' then
    v_per := v_row."included_usage" / v_row."units";
    v_units := greatest((case v_row."unit"
    when 'hour' then greatest(1, ceil(extract(epoch from (extend_rental.ends_at - v_row."starts_at")) / 3600.0))
    when 'night' then greatest(1, round(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0))
    when 'week' then greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 604800.0))
    when 'month' then greatest(1, (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer + (case when (v_row."starts_at" at time zone 'UTC') + make_interval(months => (extract(year from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))) * 12 + extract(month from age((extend_rental.ends_at at time zone 'UTC'), (v_row."starts_at" at time zone 'UTC'))))::integer) < (extend_rental.ends_at at time zone 'UTC') then 1 else 0 end))
    else greatest(1, ceil(extract(epoch from ((extend_rental.ends_at at time zone 'UTC') - (v_row."starts_at" at time zone 'UTC'))) / 86400.0)) end)::integer,
      coalesce((select q."min_units" from "better_supabase"."rental_rates" q where q."id" = v_row."rate_id"), 1));
    update "better_supabase"."rental_lines" y set "quantity" = v_units, "amount" = v_units * y."unit_price"
      where y."rental_id" = v_row."id" and y."kind" = 'base' and y."transaction_id" is null;
  end if;
  update "better_supabase"."rentals" x set "ends_at" = extend_rental.ends_at,
      "blocked_until" = extend_rental.ends_at + make_interval(mins => x."turnover_minutes"),
      "units" = coalesce(v_units, x."units"),
      "included_usage" = case when v_per is null then x."included_usage" else v_per * v_units end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."extend_rental"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."extend_rental"(uuid, timestamptz) to authenticated, service_role;

-- Hands a reserved asset to the renter. handover: { at (default now), meter,
-- fuel (0 to 100), notes }. A meter reading in the rate's usage unit is also
-- stored on the asset. The deposit is received on the rental's deposit
-- account and stays there until the rental closes.
create or replace function "better_supabase"."check_out_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_handover jsonb := coalesce(check_out_rental.handover, '{}'::jsonb);
  v_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_out_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'reserved' then
    raise exception 'only a reserved rental can be checked out' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_out"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    update "better_supabase"."rentals" x set "status" = 'checked_out', "checked_out_at" = v_at,
        "out_meter" = (v_handover ->> 'meter')::numeric, "out_fuel" = (v_handover ->> 'fuel')::smallint,
        "out_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."out_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("org_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."org_id", v_row."asset_id", v_row."usage_unit", v_row."out_meter", v_at, 'rental check-out');
  end if;
  if v_row."deposit" > 0 then
    perform "better_supabase"."ledger_post"(v_row."org_id", 'rental.deposit',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', v_row."deposit"),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_row."deposit"))),
        'rentals', v_row."id"::text, 'Deposit received', 'rentals.deposit:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit', memo_params => '{}'::jsonb);
  end if;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_out"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."check_out_rental"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."check_out_rental"(uuid, jsonb) to authenticated, service_role;

-- Takes the asset back. handover: { at (default now), meter, fuel, notes,
-- damages: [{ description, amount }] }. It adds a late charge per started
-- hour past ends_at and the grace minutes, a usage charge past the included
-- usage, a fuel charge per point below the level it left with, and a line
-- per damage. The rental then waits for close_rental.
create or replace function "better_supabase"."check_in_rental"(rental_id uuid, handover jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_handover jsonb := coalesce(check_in_rental.handover, '{}'::jsonb);
  v_at timestamptz;
  v_hours integer;
  v_over numeric;
  v_damage jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = check_in_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'checked_out' then
    raise exception 'only a rental on the road can be checked in' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_rental_check_in"(uuid, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::jsonb)', v_hook::oid::regproc)
        using v_row."id", v_handover;
    end if;
  end;
  begin
    v_at := coalesce((v_handover ->> 'at')::timestamptz, now());
    if v_at < v_row."checked_out_at" then
      raise exception 'a return comes after the check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    update "better_supabase"."rentals" x set "status" = 'returned', "returned_at" = v_at,
        "in_meter" = (v_handover ->> 'meter')::numeric, "in_fuel" = (v_handover ->> 'fuel')::smallint,
        "in_notes" = nullif(trim(v_handover ->> 'notes'), ''), "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
  exception
    when invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow or check_violation then
      raise exception 'a handover has a valid time, a numeric meter and a fuel level from 0 to 100' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end;
  if v_row."in_meter" is not null and v_row."out_meter" is not null and v_row."in_meter" < v_row."out_meter" then
    raise exception 'the meter reads less than at check-out' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
  end if;
  if v_row."in_meter" is not null and v_row."usage_unit" is not null then
    insert into "better_supabase"."asset_meter_readings" ("org_id", "asset_id", "unit", "value", "read_at", "reason")
    values (v_row."org_id", v_row."asset_id", v_row."usage_unit", v_row."in_meter", v_at, 'rental check-in');
  end if;
  if v_row."late_price" > 0 and v_at > v_row."ends_at" + make_interval(mins => v_row."grace_minutes") then
    v_hours := ceil(extract(epoch from (v_at - v_row."ends_at")) / 3600.0)::integer;
    insert into "better_supabase"."rental_lines" ("org_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."org_id", v_row."id", 'late', 'Late return: ' || v_hours || ' h', v_hours, v_row."late_price", v_hours * v_row."late_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  v_over := v_row."in_meter" - v_row."out_meter" - coalesce(v_row."included_usage", 0);
  if v_row."overage_price" > 0 and v_row."included_usage" is not null and v_over > 0 then
    insert into "better_supabase"."rental_lines" ("org_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."org_id", v_row."id", 'usage', 'Usage past the allowance: ' || v_over || ' ' || coalesce(v_row."usage_unit", ''), v_over, v_row."overage_price", round(v_over * v_row."overage_price")::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  if v_row."fuel_price" > 0 and v_row."in_fuel" < v_row."out_fuel" then
    insert into "better_supabase"."rental_lines" ("org_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."org_id", v_row."id", 'fuel', 'Refuel: ' || (v_row."out_fuel" - v_row."in_fuel") || ' points', v_row."out_fuel" - v_row."in_fuel", v_row."fuel_price", (v_row."out_fuel" - v_row."in_fuel") * v_row."fuel_price", v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end if;
  for v_damage in select * from jsonb_array_elements(case when jsonb_typeof(v_handover -> 'damages') = 'array' then v_handover -> 'damages' else '[]'::jsonb end) loop
    if nullif(trim(v_damage ->> 'description'), '') is null or coalesce((v_damage ->> 'amount')::bigint, -1) < 0 then
      raise exception 'a damage has a description and an amount of zero or more' using errcode = '22023', hint = 'RENTAL_HANDOVER_INVALID';
    end if;
    insert into "better_supabase"."rental_lines" ("org_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."org_id", v_row."id", 'damage', left(trim(v_damage ->> 'description'), 500), 1, (v_damage ->> 'amount')::bigint, (v_damage ->> 'amount')::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  end loop;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_rental_check_in"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."check_in_rental"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."check_in_rental"(uuid, jsonb) to authenticated, service_role;

-- Adds a charge to an open rental: kind is extra (a child seat, a trailer,
-- linen), cleaning, damage, fee or discount. unit_price is minor units; a
-- discount takes a positive price and subtracts it.
create or replace function "better_supabase"."add_rental_line"(rental_id uuid, kind text, description text, quantity numeric default 1, unit_price bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_quantity numeric := coalesce(add_rental_line.quantity, 1);
  v_price bigint := coalesce(add_rental_line.unit_price, 0);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = add_rental_line.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" in ('closed', 'cancelled') then
    raise exception 'a closed or cancelled rental takes no more charges' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if add_rental_line.kind is null or add_rental_line.kind not in ('extra', 'cleaning', 'damage', 'fee', 'discount') then
    raise exception 'a charge is an extra, cleaning, damage, fee or discount' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if nullif(trim(add_rental_line.description), '') is null or v_quantity <= 0 or v_price < 0 then
    raise exception 'a charge has a description, a quantity above zero and a price of zero or more' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if add_rental_line.kind = 'discount' then
    v_price := -v_price;
  end if;
  insert into "better_supabase"."rental_lines" ("org_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."org_id", v_row."id", add_rental_line.kind, left(trim(add_rental_line.description), 500), v_quantity, v_price, round(v_quantity * v_price)::bigint, v_row."currency", auth.uid())
    returning * into v_line;
    null;
  return jsonb_build_object('id', v_line."id", 'organizationId', v_line."org_id", 'rentalId', v_line."rental_id", 'kind', v_line."kind",
      'description', v_line."description", 'quantity', v_line."quantity"::text, 'unitPrice', v_line."unit_price"::text,
      'amount', v_line."amount"::text, 'currency', v_line."currency", 'transactionId', v_line."transaction_id", 'invoiceId', v_line."invoice_id",
      'createdBy', v_line."created_by", 'createdAt', v_line."created_at");
end;
$$;
revoke execute on function "better_supabase"."add_rental_line"(uuid, text, text, numeric, bigint) from public, anon;
grant execute on function "better_supabase"."add_rental_line"(uuid, text, text, numeric, bigint) to authenticated, service_role;

-- Closes a returned rental: the charges not yet posted move to the renter's
-- receivable against rental income in one transaction, the deposit pays what
-- it can of the balance when apply_deposit, and the rest of the deposit goes
-- back to the renter.
-- @bsb-human-only
create or replace function "better_supabase"."close_rental"(rental_id uuid, apply_deposit boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_total bigint;
  v_tx uuid;
  v_held bigint;
  v_apply bigint := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = close_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_row."status" <> 'returned' then
    raise exception 'only a returned rental can be closed' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  select coalesce(sum(y."amount"), 0) into v_total from "better_supabase"."rental_lines" y
    where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  if v_total < 0 then
    raise exception 'the discounts are more than the charges' using errcode = '22023', hint = 'RENTAL_LINE_INVALID';
  end if;
  if v_total > 0 then
    v_tx := "better_supabase"."ledger_post"(v_row."org_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_total),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_total))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.charge:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."rental_id" = v_row."id" and y."transaction_id" is null and y."invoice_id" is null and (y."kind" <> 'base' or v_row."billing_interval" = 'on_close');
  end if;
  v_held := (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0));
  if v_held > 0 then
    if coalesce(close_rental.apply_deposit, true) then
      v_apply := least(v_held, greatest(coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0), 0));
    end if;
    if v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."org_id", 'rental.deposit_applied',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -(v_apply))),
        'rentals', v_row."id"::text, 'Deposit applied', 'rentals.deposit_applied:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_applied', memo_params => '{}'::jsonb);
    end if;
    if v_held - v_apply > 0 then
      perform "better_supabase"."ledger_post"(v_row."org_id", 'rental.deposit_refund',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_deposit', 'rentals.deposit:' || v_row."id"::text, 'Deposit' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_held - v_apply),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_held - v_apply))),
        'rentals', v_row."id"::text, 'Deposit refunded', 'rentals.deposit_refund:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.deposit_refund', memo_params => '{}'::jsonb);
    end if;
  end if;
  update "better_supabase"."rentals" x set "status" = 'closed', "closed_at" = now(), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."close_rental"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."close_rental"(uuid, boolean) to authenticated, service_role;

-- Cancels a quote, reservation or block, which frees the asset. A fee (minor
-- units) is charged to the renter's receivable at once.
create or replace function "better_supabase"."cancel_rental"(rental_id uuid, reason text default null, fee bigint default 0)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_line "better_supabase"."rental_lines"%rowtype;
  v_fee bigint := coalesce(cancel_rental.fee, 0);
  v_tx uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."rentals" x where x."id" = cancel_rental.rental_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."status" not in ('quote', 'reserved') then
    raise exception 'only a quote, a reservation or a block can be cancelled' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if v_fee < 0 or (v_fee > 0 and v_row."kind" = 'block') then
    raise exception 'a cancellation fee is zero or more, and a block has none' using errcode = '22023', hint = 'RENTAL_TERMS_INVALID';
  end if;
  if v_fee > 0 then
    insert into "better_supabase"."rental_lines" ("org_id", "rental_id", "kind", "description", "quantity", "unit_price", "amount", "currency", "created_by")
    values (v_row."org_id", v_row."id", 'fee', 'Cancellation fee', 1, v_fee, v_fee, v_row."currency", auth.uid())
    returning * into v_line;
    null;
    v_tx := "better_supabase"."ledger_post"(v_row."org_id", 'rental.charge',
        jsonb_build_array(
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', v_fee),
          jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_income', 'rentals.income:' || v_row."currency", 'Rental income ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', -(v_fee))),
        'rentals', v_row."id"::text, 'Rental charges', 'rentals.cancellation:' || v_row."id"::text, null,
        jsonb_build_object('rentalId', v_row."id"),
        memo_key => 'rental.charge', memo_params => '{}'::jsonb);
    update "better_supabase"."rental_lines" y set "transaction_id" = v_tx where y."id" = v_line."id";
  end if;
  update "better_supabase"."rentals" x set "status" = 'cancelled', "cancelled_at" = now(),
      "cancel_reason" = nullif(trim(cancel_rental.reason), ''), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."cancel_rental"(uuid, text, bigint) from public, anon;
grant execute on function "better_supabase"."cancel_rental"(uuid, text, bigint) to authenticated, service_role;

-- Records a payment from the renter against the rental's receivable. With a
-- reference a second call returns the first payment.
create or replace function "better_supabase"."record_rental_payment"(rental_id uuid, amount bigint, paid_at timestamptz default null, reference text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."rentals"%rowtype;
  v_key text;
  v_tx uuid;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = record_rental_payment.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.manage'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  if v_row."kind" <> 'rental' then
    raise exception 'a block has no renter, charges or handovers' using errcode = 'PT409', hint = 'RENTAL_STATUS_INVALID';
  end if;
  if record_rental_payment.amount is null or record_rental_payment.amount <= 0 then
    raise exception 'a payment is more than zero minor units' using errcode = '22023', hint = 'RENTAL_PAYMENT_INVALID';
  end if;
  v_key := case when nullif(trim(record_rental_payment.reference), '') is not null
    then 'rentals.payment:' || v_row."id"::text || ':' || trim(record_rental_payment.reference) end;
  select x."id" into v_tx from "better_supabase"."ledger_transactions" x
    where x."org_id" = v_row."org_id" and x."idempotency_key" = v_key;
  if v_tx is null then
    v_tx := "better_supabase"."ledger_post"(v_row."org_id", 'rental.payment',
      jsonb_build_array(
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_cash', 'rentals.cash:' || v_row."currency", 'Rental cash ' || v_row."currency",
      v_row."currency"::text, 0::smallint, null, null, null, true, 'rentals.read', 'rentals', null), 'amount', record_rental_payment.amount),
        jsonb_build_object('account', "better_supabase"."ledger_account_for"(v_row."org_id", 'rental_receivable', 'rentals.receivable:' || v_row."id"::text, 'Rental' || ' ' || v_row."title",
      v_row."currency"::text, 0::smallint, 'rental', v_row."id"::text, null, true, 'rentals.read', 'rentals',
      jsonb_build_object('rentalId', v_row."id")), 'amount', -record_rental_payment.amount)),
      'rentals', v_row."id"::text, 'Rental payment', v_key, record_rental_payment.paid_at,
      jsonb_strip_nulls(jsonb_build_object('rentalId', v_row."id", 'reference', nullif(trim(record_rental_payment.reference), ''))),
      memo_key => 'rental.payment', memo_params => '{}'::jsonb);
    null;
  end if;
  return jsonb_build_object('transactionId', v_tx, 'rentalId', v_row."id", 'amount', record_rental_payment.amount::text,
    'currency', v_row."currency", 'balanceDue', coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text);
end;
$$;
revoke execute on function "better_supabase"."record_rental_payment"(uuid, bigint, timestamptz, text) from public, anon;
grant execute on function "better_supabase"."record_rental_payment"(uuid, bigint, timestamptz, text) to authenticated, service_role;

create or replace function "better_supabase"."get_rental"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = get_rental.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'assetId', v_row."asset_id", 'kind', v_row."kind",
      'partyType', v_row."party_type", 'partyId', v_row."party_id", 'title', v_row."title", 'status', v_row."status",
      'startsAt', v_row."starts_at", 'endsAt', v_row."ends_at", 'turnoverMinutes', v_row."turnover_minutes", 'blockedUntil', v_row."blocked_until",
      'rateId', v_row."rate_id", 'unit', v_row."unit", 'units', v_row."units", 'unitPrice', v_row."unit_price"::text, 'currency', v_row."currency",
      'includedUsage', v_row."included_usage"::text, 'usageUnit', v_row."usage_unit", 'overagePrice', v_row."overage_price"::text,
      'latePrice', v_row."late_price"::text, 'graceMinutes', v_row."grace_minutes", 'fuelPrice', v_row."fuel_price"::text,
      'deposit', v_row."deposit"::text, 'billingInterval', v_row."billing_interval", 'billingAnchor', v_row."billing_anchor",
      'billedThrough', v_row."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"), 0)::text, 'depositHeld', case when v_row."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.deposit:' || v_row."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id"), 0)::text, 'balanceDue', case when v_row."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = v_row."org_id" and x."code" = 'rentals.receivable:' || v_row."id"::text), 0)::text end,
      'checkedOutAt', v_row."checked_out_at", 'outMeter', v_row."out_meter"::text, 'outFuel', v_row."out_fuel", 'outNotes', v_row."out_notes",
      'returnedAt', v_row."returned_at", 'inMeter', v_row."in_meter"::text, 'inFuel', v_row."in_fuel", 'inNotes', v_row."in_notes",
      'closedAt', v_row."closed_at", 'cancelledAt', v_row."cancelled_at", 'cancelReason', v_row."cancel_reason",
      'metadata', v_row."metadata", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."get_rental"(uuid) from public, anon;
grant execute on function "better_supabase"."get_rental"(uuid) to authenticated, service_role;

-- Rentals and blocks, latest start first. filters is { status, kind, assetId,
-- partyType, partyId (each a value or a list), from and to (the ones that
-- hold the asset in that window, for a calendar), search, sort, direction,
-- facet, count, limit, after, paged, total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_rentals"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_rentals.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_from timestamptz;
  v_to timestamptz;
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_rentals.tenant, 'rentals.read'), false)) then
    raise exception 'not allowed to read rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  begin
    v_from := (v_filters ->> 'from')::timestamptz;
    v_to := (v_filters ->> 'to')::timestamptz;
  exception
    when invalid_datetime_format or datetime_field_overflow then
      raise exception 'from and to are timestamps' using errcode = '22023', hint = 'RENTAL_INVALID';
  end;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind', 'assetId') then
      raise exception 'facet is one of status, kind, assetId' using errcode = '22023', hint = 'RENTAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'kind' then (x."kind")::text when 'assetId' then (x."asset_id")::text end) as v
      from "better_supabase"."rentals" x
      where x."org_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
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
      select 1 from "better_supabase"."rentals" x
      where x."org_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('startsAt', 'createdAt') then
    raise exception 'sort is one of startsAt, createdAt' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."org_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."org_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."org_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."starts_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'startsAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."starts_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."org_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."starts_at" <= (v_after ->> 0)::timestamptz and ((x."starts_at" < (v_after ->> 0)::timestamptz) or (x."starts_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."starts_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."org_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'RENTAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'assetId', x."asset_id", 'kind', x."kind",
      'partyType', x."party_type", 'partyId', x."party_id", 'title', x."title", 'status', x."status",
      'startsAt', x."starts_at", 'endsAt', x."ends_at", 'turnoverMinutes', x."turnover_minutes", 'blockedUntil', x."blocked_until",
      'rateId', x."rate_id", 'unit', x."unit", 'units', x."units", 'unitPrice', x."unit_price"::text, 'currency', x."currency",
      'includedUsage', x."included_usage"::text, 'usageUnit', x."usage_unit", 'overagePrice', x."overage_price"::text,
      'latePrice', x."late_price"::text, 'graceMinutes', x."grace_minutes", 'fuelPrice', x."fuel_price"::text,
      'deposit', x."deposit"::text, 'billingInterval', x."billing_interval", 'billingAnchor', x."billing_anchor",
      'billedThrough', x."billed_until", 'billedAmount', coalesce((select sum(p."amount") from "better_supabase"."rental_periods" p where p."rental_id" = x."id"), 0)::text, 'depositHeld', case when x."currency" is null then '0' else (-coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.deposit:' || x."id"::text), 0))::text end,
      'total', coalesce((select sum(y."amount") from "better_supabase"."rental_lines" y where y."rental_id" = x."id"), 0)::text, 'balanceDue', case when x."currency" is null then '0' else coalesce((select y."balance" from "better_supabase"."ledger_accounts" x join "better_supabase"."ledger_balances" y on y."account_id" = x."id"
      where x."org_id" = x."org_id" and x."code" = 'rentals.receivable:' || x."id"::text), 0)::text end,
      'checkedOutAt', x."checked_out_at", 'outMeter', x."out_meter"::text, 'outFuel', x."out_fuel", 'outNotes', x."out_notes",
      'returnedAt', x."returned_at", 'inMeter', x."in_meter"::text, 'inFuel', x."in_fuel", 'inNotes', x."in_notes",
      'closedAt', x."closed_at", 'cancelledAt', x."cancelled_at", 'cancelReason', x."cancel_reason",
      'metadata', x."metadata", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."rentals" x
      where x."org_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
      select 1 from "better_supabase"."rentals" x
      where x."org_id" = list_rentals.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or (x."kind")::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not (v_filters -> 'assetId' is not null and jsonb_typeof(v_filters -> 'assetId') <> 'null' and not (jsonb_typeof(v_filters -> 'assetId') = 'array' and jsonb_array_length(v_filters -> 'assetId') = 0)) or x."asset_id" = any((case when jsonb_typeof(v_filters -> 'assetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'assetId')) else array[v_filters ->> 'assetId'] end)::uuid[]))
        and (not (v_filters -> 'partyType' is not null and jsonb_typeof(v_filters -> 'partyType') <> 'null' and not (jsonb_typeof(v_filters -> 'partyType') = 'array' and jsonb_array_length(v_filters -> 'partyType') = 0)) or (x."party_type")::text = any((case when jsonb_typeof(v_filters -> 'partyType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyType')) else array[v_filters ->> 'partyType'] end)::text[]))
        and (not (v_filters -> 'partyId' is not null and jsonb_typeof(v_filters -> 'partyId') <> 'null' and not (jsonb_typeof(v_filters -> 'partyId') = 'array' and jsonb_array_length(v_filters -> 'partyId') = 0)) or (x."party_id")::text = any((case when jsonb_typeof(v_filters -> 'partyId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'partyId')) else array[v_filters ->> 'partyId'] end)::text[]))
        and (v_from is null or x."blocked_until" > v_from)
        and (v_to is null or x."starts_at" < v_to)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_rentals"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_rentals"(uuid, jsonb) to authenticated, service_role;

-- A rental's charges, oldest first.
create or replace function "better_supabase"."list_rental_lines"(rental_id uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_lines.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."org_id", 'rentalId', y."rental_id", 'kind', y."kind",
      'description', y."description", 'quantity', y."quantity"::text, 'unitPrice', y."unit_price"::text,
      'amount', y."amount"::text, 'currency', y."currency", 'transactionId', y."transaction_id", 'invoiceId', y."invoice_id",
      'createdBy', y."created_by", 'createdAt', y."created_at") order by y."created_at", y."id"), '[]'::jsonb)
    from "better_supabase"."rental_lines" y where y."rental_id" = v_row."id");
end; $$;
revoke execute on function "better_supabase"."list_rental_lines"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_lines"(uuid) to authenticated, service_role;

-- The periods a rental billed every day, week or month has invoiced, oldest
-- first.
create or replace function "better_supabase"."list_rental_periods"(rental_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."rentals"%rowtype;
begin
  select * into v_row from "better_supabase"."rentals" x where x."id" = list_rental_periods.rental_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'rentals.read'), false)) then
    raise exception 'no such rental you can read' using errcode = 'P0002', hint = 'RENTAL_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'organizationId', p."org_id", 'rentalId', p."rental_id",
      'periodStart', p."starts_at", 'periodEnd', p."ends_at", 'days', p."days", 'nominalDays', p."nominal_days",
      'amount', p."amount"::text, 'currency', p."currency", 'invoiceId', p."invoice_id",
      'createdBy', p."created_by", 'createdAt', p."created_at") order by p."starts_at"), '[]'::jsonb)
    from "better_supabase"."rental_periods" p where p."rental_id" = v_row."id"
  );
end;
$$;
revoke execute on function "better_supabase"."list_rental_periods"(uuid) from public, anon;
grant execute on function "better_supabase"."list_rental_periods"(uuid) to authenticated, service_role;

-- Without the invoices block no rental bills every period, so a run invoices
-- nothing.
create or replace function "better_supabase"."run_rental_billing"(tenant uuid, as_of date default null, pro_forma boolean default false, only_rental uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_billing.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to manage rentals' using errcode = '42501', hint = 'RENTALS_FORBIDDEN';
  end if;
  return jsonb_build_object('proForma', coalesce(run_rental_billing.pro_forma, false),
    'asOf', coalesce(run_rental_billing.as_of, current_date), 'invoices', '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) from public, anon;
grant execute on function "better_supabase"."run_rental_billing"(uuid, date, boolean, uuid) to authenticated, service_role;

-- Catalog extras attachable to a rental with per_rental, per_unit or per_person_per_unit rules (R2).
create table "better_supabase"."rental_extras" (
  id uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  variant_id uuid not null,
  rule text not null default 'per_rental' constraint bsb_rental_extras_rule_check check (rule in ('per_rental', 'per_unit', 'per_person_per_unit')),
  unit_price bigint not null default 0,
  currency text not null default 'EUR',
  active boolean not null default true,
  created_at timestamptz not null default now()
);
alter table "better_supabase"."rental_extras" enable row level security;
grant select, delete on "better_supabase"."rental_extras" to service_role;
create index bsb_rental_extras_tenant_idx on "better_supabase"."rental_extras" ("org_id");

-- Structured handover records (out or in) serving as attachment subjects for photos (R4).
create table "better_supabase"."rental_handovers" (
  id uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  rental_id uuid not null,
  direction text not null constraint bsb_rental_handovers_direction_check check (direction in ('out', 'in')),
  meter numeric,
  fuel smallint,
  notes text,
  recorded_at timestamptz not null default now()
);
alter table "better_supabase"."rental_handovers" enable row level security;
grant select, delete on "better_supabase"."rental_handovers" to service_role;
create index bsb_rental_handovers_tenant_idx on "better_supabase"."rental_handovers" ("org_id");
create index bsb_rental_handovers_idx on "better_supabase"."rental_handovers" (rental_id, recorded_at);

-- Due event stamp columns so each reminder fires once (R8).
alter table "better_supabase"."rentals" add column pickup_reminded_at timestamptz;
alter table "better_supabase"."rentals" add column return_reminded_at timestamptz;
alter table "better_supabase"."rentals" add column overdue_emitted_at timestamptz;

-- Public availability read: returns availability and base rate, never the holder (R7).
create or replace function "better_supabase"."public_rental_availability"(
  tenant uuid,
  asset_id uuid default null,
  starts_at timestamptz default null,
  ends_at timestamptz default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'available', not exists (
      select 1 from "better_supabase"."rentals" x
      where x."org_id" = public_rental_availability.tenant
        and (public_rental_availability.asset_id is null or x."asset_id" = public_rental_availability.asset_id)
        and x."status"::text in ('reserved', 'checked_out', 'option')
        and public_rental_availability.starts_at is not null
        and public_rental_availability.ends_at is not null
        and tstzrange(x."starts_at", x."ends_at", '[)') && tstzrange(public_rental_availability.starts_at, public_rental_availability.ends_at, '[)')
    )
  );
$$;
grant execute on function "better_supabase"."public_rental_availability"(uuid, uuid, timestamptz, timestamptz) to anon, authenticated, service_role;

-- Emits pickup reminder, return reminder and overdue events once per rental (R8).
create or replace function "better_supabase"."run_rental_due_events"(tenant uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_count integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if run_rental_due_events.tenant is null then
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
      raise exception 'running rental due events across tenants requires service_role' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
    end if;
  elsif not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', run_rental_due_events.tenant, 'rentals.manage'), false)) then
    raise exception 'not allowed to run rental due events' using errcode = '42501', hint = 'RENTAL_FORBIDDEN';
  end if;
  for v_row in
    update "better_supabase"."rentals" x
      set overdue_emitted_at = now()
      where x."status"::text = 'checked_out'
        and x."ends_at" < now()
        and x.overdue_emitted_at is null
        and (run_rental_due_events.tenant is null or x."org_id" = run_rental_due_events.tenant)
      returning x."id" as id, x."org_id" as tenant
  loop
    v_count := v_count + 1;
    null;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."run_rental_due_events"(uuid) from public, anon;
grant execute on function "better_supabase"."run_rental_due_events"(uuid) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."rental_rates" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_rates" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_rates" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_rates" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rentals" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rentals" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rentals" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rentals" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rental_lines" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_lines" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_lines" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_lines" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."rental_periods" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('rentals.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."rental_periods" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."rental_periods" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."rental_periods" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."rental_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."rentals"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_189_rentals.sql
-- better-supabase module: rentals
-- @bsb-block-data rentals
-- @bsb-hash sha256:3980c7aba2e1b504b60c9c95b2dbccacaa923c07e1c3060f6a3c311cf342abd0
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('rentals', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
