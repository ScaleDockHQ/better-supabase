-- ==== alone: schema supabase/schemas/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block credits@1 managed
-- @bsb-hash sha256:71862196ba876f3dccc888fb9c0e3867c658e37d8e9530d4401b24c2ce832034
-- A credit balance per tenant: plan allowances that reset each period, top-up packs with or without an expiry and manual adjustments, spent expiring first by usage on metered actions at a rate card's price, with estimates before an action, a balance broken down by grant and meter, a history, low-balance notices and quota_exceeded when the balance is short.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Credits per tenant: grants from a plan allowance, top-up packs and manual
-- adjustments, spent expiring first by usage recorded on metered actions at
-- the rate card's price, with estimates, a balance and low-balance notices.

-- One row per tenant that has used credits: the low-balance threshold and
-- when the last low-balance notice went out. Debits lock this row, so two
-- calls cannot both spend the last credits.
create table "better_supabase"."credit_accounts" (
  "tenant_id" uuid primary key,
  "low_threshold" numeric constraint bsb_credit_accounts_low_threshold_check check ("low_threshold" is null or "low_threshold" >= 0),
  "low_notified_at" timestamptz,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."credit_accounts" enable row level security;
revoke all on "better_supabase"."credit_accounts" from public, anon, authenticated;
grant select on "better_supabase"."credit_accounts" to authenticated;
grant all on "better_supabase"."credit_accounts" to service_role;
create policy bsb_credit_accounts_read on "better_supabase"."credit_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- Credits a tenant holds: a plan's allowance for one period, a top-up pack
-- or a manual adjustment. The balance is the remaining of the active grants
-- that have not expired; debits take the grant that expires first.
create table "better_supabase"."credit_grants" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_credit_grants_kind_check check ("kind" in ('allowance', 'top_up', 'adjustment')),
  "amount" numeric not null constraint bsb_credit_grants_amount_check check ("amount" > 0),
  "remaining" numeric not null constraint bsb_credit_grants_remaining_check check ("remaining" >= 0),
  "expires_at" timestamptz,
  "period_starts_at" timestamptz,
  "status" text not null default 'active' constraint bsb_credit_grants_status_check check ("status" in ('active', 'exhausted', 'expired', 'revoked')),
  "reason" text constraint bsb_credit_grants_reason_check check ("reason" is null or length("reason") <= 2000),
  "reference_type" text constraint bsb_credit_grants_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_credit_grants_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "request_key" text constraint bsb_credit_grants_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_credit_grants_check check ("remaining" <= "amount"),
  constraint bsb_credit_grants_check1 check (("kind" = 'allowance') = ("period_starts_at" is not null)),
  constraint bsb_credit_grants_check2 check ("kind" <> 'adjustment' or "reason" is not null)
);
create index "credit_grants_spend_idx" on "better_supabase"."credit_grants" ("tenant_id", "expires_at") where "status" = 'active';
create index "credit_grants_tenant_idx" on "better_supabase"."credit_grants" ("tenant_id", "created_at" desc);
create index "credit_grants_expiry_idx" on "better_supabase"."credit_grants" ("expires_at") where "status" = 'active' and "expires_at" is not null;
create unique index "credit_grants_period_key" on "better_supabase"."credit_grants" ("tenant_id", "period_starts_at") where "kind" = 'allowance';
create unique index "credit_grants_request_key" on "better_supabase"."credit_grants" ("tenant_id", "request_key") where "request_key" is not null;
alter table "better_supabase"."credit_grants" enable row level security;
revoke all on "better_supabase"."credit_grants" from public, anon, authenticated;
grant select on "better_supabase"."credit_grants" to authenticated;
grant all on "better_supabase"."credit_grants" to service_role;
create policy bsb_credit_grants_read on "better_supabase"."credit_grants"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The append-only history of a tenant's credits. amount is signed: a grant
-- adds, a consume, adjust, expire or revoke takes away. A debit that spans
-- several grants is one row, with the grants it took from in slices.
create table "better_supabase"."credit_transactions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_credit_transactions_kind_check check ("kind" in ('grant', 'consume', 'adjust', 'expire', 'revoke')),
  "amount" numeric not null,
  "uncovered" numeric not null default 0 constraint bsb_credit_transactions_uncovered_check check ("uncovered" >= 0),
  "grant_id" uuid references "better_supabase"."credit_grants" ("id") on delete cascade,
  "meter" text,
  "quantity" numeric,
  "slices" jsonb not null default '[]'::jsonb,
  "balance_after" numeric not null default 0,
  "reason" text constraint bsb_credit_transactions_reason_check check ("reason" is null or length("reason") <= 2000),
  "request_key" text constraint bsb_credit_transactions_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "actor_id" uuid,
  "created_at" timestamptz not null default clock_timestamp()
);
create index "credit_transactions_tenant_idx" on "better_supabase"."credit_transactions" ("tenant_id", "created_at" desc);
create index "credit_transactions_grant_idx" on "better_supabase"."credit_transactions" ("grant_id") where "grant_id" is not null;
create unique index "credit_transactions_request_key" on "better_supabase"."credit_transactions" ("tenant_id", "request_key") where "request_key" is not null;
alter table "better_supabase"."credit_transactions" enable row level security;
revoke all on "better_supabase"."credit_transactions" from public, anon, authenticated;
grant select on "better_supabase"."credit_transactions" to authenticated;
grant all on "better_supabase"."credit_transactions" to service_role;
create policy bsb_credit_transactions_read on "better_supabase"."credit_transactions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The rate card: what one use of a usage meter costs. credits are charged
-- per "per" units, so 1 credit per 1000 tokens is credits 1, per 1000.
-- Every signed-in user may read it, so an app can show prices up front.
create table "better_supabase"."credit_rates" (
  "meter" text primary key constraint bsb_credit_rates_meter_check check ("meter" ~ '^[a-z][a-z0-9_.:-]{0,99}$'),
  "credits" numeric not null constraint bsb_credit_rates_credits_check check ("credits" >= 0),
  "per" numeric not null default 1 constraint bsb_credit_rates_per_check check ("per" > 0),
  "unit" text constraint bsb_credit_rates_unit_check check ("unit" is null or length("unit") <= 40),
  "label" text constraint bsb_credit_rates_label_check check ("label" is null or length("label") <= 200),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."credit_rates" enable row level security;
revoke all on "better_supabase"."credit_rates" from public, anon, authenticated;
grant select on "better_supabase"."credit_rates" to authenticated;
grant all on "better_supabase"."credit_rates" to service_role;
create policy bsb_credit_rates_read on "better_supabase"."credit_rates"
  for select to authenticated
  using (true);

-- The credits each plan grants per period, or one tenant's own allowance.
-- plan '*' applies to every tenant; a tenant's row wins over its plans.
create table "better_supabase"."credit_allowances" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "plan" text not null constraint bsb_credit_allowances_plan_check check (length("plan") >= 1 and length("plan") <= 100),
  "amount" numeric not null constraint bsb_credit_allowances_amount_check check ("amount" > 0),
  "period" text not null default 'billing' constraint bsb_credit_allowances_period_check check ("period" in ('day', 'week', 'month', 'year', 'billing')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("tenant_id", "plan")
);
create index "credit_allowances_tenant_idx" on "better_supabase"."credit_allowances" ("tenant_id");
alter table "better_supabase"."credit_allowances" enable row level security;
revoke all on "better_supabase"."credit_allowances" from public, anon, authenticated;
grant all on "better_supabase"."credit_allowances" to service_role;

-- The tenant's account row, created on first use and locked for the rest of
-- the transaction, so debits on one tenant run one at a time. Internal.
create or replace function "better_supabase"."credit_lock"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into "better_supabase"."credit_accounts" ("tenant_id") values (credit_lock.tenant) on conflict do nothing;
  perform 1 from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_lock.tenant for update;
end;
$$;
revoke execute on function "better_supabase"."credit_lock"(uuid) from public, anon, authenticated;

-- The allowance that applies to tenant: its own row, else the largest of its
-- plans' rows (plan '*' for every tenant). No row without an allowance.
create or replace function "better_supabase"."credit_allowance_for"(tenant uuid)
returns table (amount numeric, period text)
language sql
stable
security definer
set search_path = ''
as $$
  select x."amount", x."period" from "better_supabase"."credit_allowances" x
  where x."tenant_id" = credit_allowance_for.tenant
     or (x."tenant_id" is null and (x."plan" = '*'))
  order by (x."tenant_id" is not null) desc, x."amount" desc
  limit 1
$$;
revoke execute on function "better_supabase"."credit_allowance_for"(uuid) from public, anon, authenticated;

-- The allowance of the current period that no grant holds yet: amount and
-- window. Reads show it as part of the balance before the first debit of the
-- period writes its grant. Internal.
create or replace function "better_supabase"."credit_pending_allowance"(tenant uuid)
returns table (amount numeric, starts_at timestamptz, ends_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select al.amount, win.starts_at, win.ends_at
  from "better_supabase"."credit_allowance_for"(credit_pending_allowance.tenant) al,
    lateral "better_supabase"."usage_window"(credit_pending_allowance.tenant, al.period) win
  where not exists (
    select 1 from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_pending_allowance.tenant and x."kind" = 'allowance' and x."period_starts_at" = win.starts_at
  )
$$;
revoke execute on function "better_supabase"."credit_pending_allowance"(uuid) from public, anon, authenticated;

-- What tenant can spend now, the pending allowance included. Internal.
create or replace function "better_supabase"."credit_available"(tenant uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_available.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))
    + coalesce((select p.amount from "better_supabase"."credit_pending_allowance"(credit_available.tenant) p), 0)
$$;
revoke execute on function "better_supabase"."credit_available"(uuid) from public, anon, authenticated;

-- Writes a grant with its transaction, ledger posting and event, and clears a
-- low-balance notice once the balance is back over the threshold. Internal.
create or replace function "better_supabase"."credit_grant_add"(
  tenant uuid,
  kind text,
  amount numeric,
  expires_at timestamptz,
  period_start timestamptz,
  reason text,
  reference_type text,
  reference_id text,
  request_key text,
  fields jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx uuid;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_grant_create"(uuid, text, numeric)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::numeric)', v_hook::oid::regproc)
        using credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount;
    end if;
  end;
  insert into "better_supabase"."credit_grants" ("tenant_id", "kind", "amount", "remaining", "expires_at", "period_starts_at", "reason",
    "reference_type", "reference_id", "request_key", "created_by")
  values (credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount, credit_grant_add.amount, credit_grant_add.expires_at,
    credit_grant_add.period_start, credit_grant_add.reason, credit_grant_add.reference_type, credit_grant_add.reference_id,
    credit_grant_add.request_key, auth.uid())
  returning * into v_grant;
  insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
  values (credit_grant_add.tenant, 'grant', credit_grant_add.amount, v_grant."id", (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_add.reason, auth.uid())
  returning "id" into v_tx;
  null;
  null;
  update "better_supabase"."credit_accounts" x set "low_notified_at" = null, "updated_at" = now()
    where x."tenant_id" = credit_grant_add.tenant and x."low_notified_at" is not null
      and (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) >= coalesce(x."low_threshold", 0);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_grant_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_grant."id";
    end if;
  end;
  return v_grant."id";
end;
$$;
revoke execute on function "better_supabase"."credit_grant_add"(uuid, text, numeric, timestamptz, timestamptz, text, text, text, text, jsonb) from public, anon, authenticated;

-- Ends an active grant as expired or revoked: what is left of it leaves the
-- balance with an expire or revoke transaction. Internal.
create or replace function "better_supabase"."credit_grant_close"(grant_id uuid, status text, reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_left numeric;
  v_tx uuid;
begin
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = credit_grant_close.grant_id for update;
  if not found or v_grant."status" <> 'active' then
    return;
  end if;
  v_left := v_grant."remaining";
  update "better_supabase"."credit_grants" x set "remaining" = 0, "status" = credit_grant_close.status
    where x."id" = v_grant."id"
    returning * into v_grant;
  if v_left > 0 then
    insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
    values (v_grant."tenant_id", case when credit_grant_close.status = 'expired' then 'expire' else 'revoke' end, -v_left, v_grant."id",
      (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = v_grant."tenant_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_close.reason, auth.uid())
    returning "id" into v_tx;
    null;
  end if;
  if credit_grant_close.status = 'expired' then
    null;
  else
    null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."credit_grant_close"(uuid, text, text) from public, anon, authenticated;

-- Brings tenant's grants up to date under its lock: expires grants past
-- their date and writes the allowance grant of the current period. Internal.
create or replace function "better_supabase"."credit_sync"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_grant uuid;
  v_pending record;
begin
  for v_grant in
    select x."id" from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_sync.tenant and x."status" = 'active' and x."expires_at" <= now()
    order by x."expires_at"
  loop
    perform "better_supabase"."credit_grant_close"(v_grant, 'expired', null);
  end loop;
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_sync.tenant);
  if found and v_pending.amount > 0 and v_pending.ends_at > now() then
    perform "better_supabase"."credit_grant_add"(credit_sync.tenant, 'allowance', v_pending.amount, v_pending.ends_at, v_pending.starts_at,
      null, null, null, null, null);
  end if;
end;
$$;
revoke execute on function "better_supabase"."credit_sync"(uuid) from public, anon, authenticated;

-- Notifies the tenant's credit managers once when the balance falls under
-- the threshold; a grant that lifts it back over clears the notice. Internal.
create or replace function "better_supabase"."credit_low_check"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_balance numeric;
  v_threshold numeric;
  v_now timestamptz := now();
  v_claims text;
begin
  select * into v_account from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_low_check.tenant;
  v_threshold := coalesce(v_account."low_threshold", 0);
  v_balance := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_low_check.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if v_threshold <= 0 or v_balance >= v_threshold or v_account."low_notified_at" is not null then
    return;
  end if;
  update "better_supabase"."credit_accounts" x set "low_notified_at" = v_now where x."tenant_id" = credit_low_check.tenant
    returning * into v_account;
  null;
  null;
end;
$$;
revoke execute on function "better_supabase"."credit_low_check"(uuid) from public, anon, authenticated;

-- Takes amount from tenant's grants, the one that expires first first, as
-- one transaction. The caller holds the lock and has synced. With enforce, a
-- balance short of amount raises quota_exceeded (SQLSTATE BSQ29) and takes
-- nothing; without, the rest is kept as uncovered. Internal.
create or replace function "better_supabase"."credit_debit"(
  tenant uuid,
  amount numeric,
  meter text,
  quantity numeric,
  kind text,
  reason text,
  request_key text,
  enforce boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_need numeric := credit_debit.amount;
  v_take numeric;
  v_avail numeric;
  v_slices jsonb := '[]'::jsonb;
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_reset timestamptz;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_account_consume"(uuid, numeric, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::numeric, $3::text)', v_hook::oid::regproc)
        using credit_debit.tenant, credit_debit.amount, credit_debit.meter;
    end if;
  end;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if credit_debit.enforce and v_avail < credit_debit.amount then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(credit_debit.tenant) al,
      lateral "better_supabase"."usage_window"(credit_debit.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', credit_debit.amount, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', coalesce(credit_debit.meter, 'credits'),
        'limit', v_avail,
        'required', credit_debit.amount,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  for v_grant in
    select * from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_debit.tenant and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" asc nulls last, x."created_at", x."id"
    for update
  loop
    exit when v_need <= 0;
    v_take := least(v_need, v_grant."remaining");
    update "better_supabase"."credit_grants" x set "remaining" = x."remaining" - v_take,
        "status" = case when x."remaining" - v_take = 0 then 'exhausted' else x."status" end
      where x."id" = v_grant."id";
    v_slices := v_slices || jsonb_build_object('grantId', v_grant."id", 'amount', v_take::text);
    v_need := v_need - v_take;
  end loop;
  insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "uncovered", "meter", "quantity", "slices",
    "balance_after", "reason", "request_key", "actor_id")
  values (credit_debit.tenant, credit_debit.kind, -(credit_debit.amount - v_need), v_need, credit_debit.meter, credit_debit.quantity, v_slices,
    (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_debit.reason, credit_debit.request_key, auth.uid())
  returning * into v_tx;
  null;
  null;
  perform "better_supabase"."credit_low_check"(credit_debit.tenant);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_account_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_tx."id";
    end if;
  end;
  return jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at");
end;
$$;
revoke execute on function "better_supabase"."credit_debit"(uuid, numeric, text, numeric, text, text, text, boolean) from public, anon, authenticated;

-- Prices actions ([{ meter, quantity }]) at the rate card: one line per
-- action, rounded up to the module's precision, and the total. A meter
-- without a rate costs nothing and has priced false. Internal.
create or replace function "better_supabase"."credit_price"(actions jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with line as (
    select e.n, e.value ->> 'meter' as action_meter, coalesce((e.value ->> 'quantity')::numeric, 1) as action_quantity,
      x."meter" as rate_meter, x."credits" as rate_credits, x."per" as rate_per, x."unit" as rate_unit, x."label" as rate_label
    from jsonb_array_elements(credit_price.actions) with ordinality as e(value, n)
    left join "better_supabase"."credit_rates" x on x."meter" = e.value ->> 'meter'
  ),
  priced as (
    select line.*, case when line.rate_meter is null then 0 else round(ceil((line.action_quantity * line.rate_credits / line.rate_per) * 100) / 100, 2) end as cost
    from line
  )
  select jsonb_build_object(
    'lines', coalesce(jsonb_agg(jsonb_build_object(
      'meter', p.action_meter, 'quantity', p.action_quantity::text,
      'unit', coalesce(p.rate_unit, "better_supabase"."usage_meters"() -> p.action_meter ->> 'unit'),
      'label', coalesce(p.rate_label, "better_supabase"."usage_meters"() -> p.action_meter ->> 'label'),
      'rate', p.rate_credits::text, 'per', p.rate_per::text, 'credits', p.cost::text, 'priced', p.rate_meter is not null
    ) order by p.n), '[]'::jsonb),
    'total', coalesce(sum(p.cost), 0)::text)
  from priced p
$$;
revoke execute on function "better_supabase"."credit_price"(jsonb) from public, anon, authenticated;

-- The balance of tenant: what can be spent now, the grants that hold it
-- (with the current period's allowance before its first use), the threshold,
-- and what each meter used in the current period. The period is the
-- allowance's, or the month without one. Needs credits.read.
create or replace function "better_supabase"."credit_balance"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_allowance record;
  v_window record;
  v_pending record;
  v_balance numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', credit_balance.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_account from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_balance.tenant;
  select * into v_allowance from "better_supabase"."credit_allowance_for"(credit_balance.tenant);
  select * into v_window from "better_supabase"."usage_window"(credit_balance.tenant, coalesce(v_allowance.period, 'month'));
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_balance.tenant);
  v_balance := "better_supabase"."credit_available"(credit_balance.tenant);
  return jsonb_build_object(
    'organizationId', credit_balance.tenant,
    'balance', v_balance::text,
    'threshold', coalesce(v_account."low_threshold", 0)::text,
    'low', coalesce(v_account."low_threshold", 0) > 0 and v_balance < coalesce(v_account."low_threshold", 0),
    'periodStart', v_window.starts_at,
    'periodEnd', v_window.ends_at,
    'allowance', case when v_allowance.amount is null then null else jsonb_build_object(
      'amount', v_allowance.amount::text,
      'period', v_allowance.period,
      'remaining', coalesce(v_pending.amount, (
        select sum(x."remaining") from "better_supabase"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'allowance' and x."period_starts_at" = v_window.starts_at
          and x."status" in ('active', 'exhausted')
      ), 0)::text) end,
    'grants', coalesce((
      select jsonb_agg(item order by sort_expires nulls last, sort_created)
      from (
        select jsonb_build_object('id', x."id", 'kind', x."kind", 'amount', x."amount"::text, 'remaining', x."remaining"::text,
            'expiresAt', x."expires_at", 'reason', x."reason", 'createdAt', x."created_at") as item,
          x."expires_at" as sort_expires, x."created_at" as sort_created
        from "better_supabase"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."status" = 'active' and x."remaining" > 0
          and (x."expires_at" is null or x."expires_at" > now())
        union all
        select jsonb_build_object('id', null, 'kind', 'allowance', 'amount', v_pending.amount::text, 'remaining', v_pending.amount::text,
            'expiresAt', v_pending.ends_at, 'reason', null, 'createdAt', v_pending.starts_at), v_pending.ends_at, v_pending.starts_at
        where v_pending.amount is not null
      ) held
    ), '[]'::jsonb),
    'meters', coalesce((
      select jsonb_agg(jsonb_build_object('meter', u.meter, 'quantity', u.quantity::text, 'credits', u.credits::text,
          'unit', coalesce(rc."unit", "better_supabase"."usage_meters"() -> u.meter ->> 'unit'),
          'label', coalesce(rc."label", "better_supabase"."usage_meters"() -> u.meter ->> 'label')) order by u.credits desc, u.meter)
      from (
        select x."meter" as meter, sum(x."quantity") as quantity, -sum(x."amount") as credits
        from "better_supabase"."credit_transactions" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'consume' and x."created_at" >= v_window.starts_at
        group by x."meter"
      ) u
      left join "better_supabase"."credit_rates" rc on rc."meter" = u.meter
    ), '[]'::jsonb),
    'used', coalesce((
      select -sum(x."amount") from "better_supabase"."credit_transactions" x
      where x."tenant_id" = credit_balance.tenant and x."kind" in ('consume', 'adjust') and x."created_at" >= v_window.starts_at
    ), 0)::text
  );
end;
$$;
revoke execute on function "better_supabase"."credit_balance"(uuid) from public, anon;
grant execute on function "better_supabase"."credit_balance"(uuid) to authenticated, service_role;

-- Prices actions ([{ meter, quantity }]) before running them: the lines and
-- total, the balance, what it would be after, and status: ok, low (after
-- falls under the low-balance threshold) or insufficient (more than the
-- balance). Needs credits.read.
create or replace function "better_supabase"."estimate_credits"(tenant uuid, actions jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_price jsonb;
  v_total numeric;
  v_balance numeric;
  v_threshold numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', estimate_credits.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_balance := "better_supabase"."credit_available"(estimate_credits.tenant);
  select x."low_threshold" into v_threshold from "better_supabase"."credit_accounts" x where x."tenant_id" = estimate_credits.tenant;
  v_threshold := coalesce(v_threshold, 0);
  return v_price || jsonb_build_object(
    'balance', v_balance::text,
    'after', greatest(v_balance - v_total, 0)::text,
    'shortfall', greatest(v_total - v_balance, 0)::text,
    'threshold', v_threshold::text,
    'status', case when v_total > v_balance then 'insufficient'
      when v_threshold > 0 and v_balance - v_total < v_threshold then 'low' else 'ok' end
  );
end;
$$;
revoke execute on function "better_supabase"."estimate_credits"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."estimate_credits"(uuid, jsonb) to authenticated, service_role;

-- Records actions ([{ meter, quantity }]) on their usage meters and pays for
-- them in credits, all or none. With enforce, a balance short of the total
-- raises quota_exceeded first and records nothing. idempotency_key is per
-- call: a repeat records and charges nothing. Needs usage.record.
create or replace function "better_supabase"."spend_credits"(
  tenant uuid,
  actions jsonb,
  idempotency_key text default null,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_price jsonb;
  v_total numeric;
  v_avail numeric;
  v_outcome jsonb;
  v_reset timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', spend_credits.tenant, 'usage.record'), false)) then
    raise exception 'not allowed to record usage in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(spend_credits.tenant);
  perform "better_supabase"."credit_sync"(spend_credits.tenant);
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if true and v_total > v_avail and not (idempotency_key is not null and exists (
    select 1 from "better_supabase"."usage_events" e
    where e."tenant_id" = spend_credits.tenant
      and e."idempotency_key" = spend_credits.idempotency_key || ':' || (actions -> 0 ->> 'meter')
  )) then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(spend_credits.tenant) al,
      lateral "better_supabase"."usage_window"(spend_credits.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', v_total, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', 'credits',
        'limit', v_avail,
        'required', v_total,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  v_outcome := "better_supabase"."record_usage_batch"(spend_credits.tenant, actions, idempotency_key, false, source, metadata, actor);
  return v_price || jsonb_build_object(
    'recorded', coalesce((v_outcome ->> 'recorded')::boolean, false),
    'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text
  );
end;
$$;
revoke execute on function "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) to authenticated, service_role;

-- Grants credits to tenant: item { kind: top_up or adjustment, amount,
-- expiresAt, reason (required for an adjustment), referenceType,
-- referenceId, requestKey (a repeat returns the first grant) }. For the
-- service role (a payment webhook, a job) or platform staff with
-- credits.grant.
create or replace function "better_supabase"."grant_credits"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_kind text := coalesce(nullif(item ->> 'kind', ''), 'top_up');
  v_amount numeric := (item ->> 'amount')::numeric;
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_reason text := nullif(trim(item ->> 'reason'), '');
  v_key text := nullif(item ->> 'requestKey', '');
  v_id uuid;
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff grant credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if v_key is not null then
    select * into v_grant from "better_supabase"."credit_grants" x where x."tenant_id" = grant_credits.tenant and x."request_key" = v_key;
    if found then
      return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
    end if;
  end if;
  if v_kind not in ('top_up', 'adjustment') then
    raise exception 'kind must be top_up or adjustment; allowances come from set_credit_allowance' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_amount is null or v_amount <= 0 then
    raise exception 'amount must be above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_kind = 'adjustment' and v_reason is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_expires is not null and v_expires <= now() then
    raise exception 'expiresAt must be in the future' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(grant_credits.tenant);
  perform "better_supabase"."credit_sync"(grant_credits.tenant);
  v_id := "better_supabase"."credit_grant_add"(grant_credits.tenant, v_kind, round(ceil((v_amount) * 100) / 100, 2), v_expires, null, v_reason,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), v_key);
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = v_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
    raise exception 'a grant needs an amount above zero and a valid expiresAt' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."grant_credits"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."grant_credits"(uuid, jsonb) to authenticated, service_role;

-- Corrects tenant's balance by amount with a reason: above zero grants an
-- adjustment, below zero takes credits away, expiring first, and never below
-- zero. request_key makes a repeat return the first result. Service role or
-- platform staff with credits.grant.
create or replace function "better_supabase"."adjust_credits"(tenant uuid, amount numeric, reason text, request_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff adjust credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if nullif(trim(adjust_credits.reason), '') is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount is null or adjust_credits.amount = 0 then
    raise exception 'amount must not be zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount > 0 then
    return "better_supabase"."grant_credits"(adjust_credits.tenant, jsonb_build_object('kind', 'adjustment', 'amount', adjust_credits.amount,
      'reason', adjust_credits.reason, 'requestKey', adjust_credits.request_key));
  end if;
  if adjust_credits.request_key is not null then
    select * into v_tx from "better_supabase"."credit_transactions" x where x."tenant_id" = adjust_credits.tenant and x."request_key" = adjust_credits.request_key;
    if found then
      return jsonb_build_object('transaction', jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at"), 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
    end if;
  end if;
  perform "better_supabase"."credit_lock"(adjust_credits.tenant);
  perform "better_supabase"."credit_sync"(adjust_credits.tenant);
  v_out := "better_supabase"."credit_debit"(adjust_credits.tenant, round(ceil((-adjust_credits.amount) * 100) / 100, 2), null, null, 'adjust', trim(adjust_credits.reason), adjust_credits.request_key, true);
  return jsonb_build_object('transaction', v_out, 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
end;
$$;
revoke execute on function "better_supabase"."adjust_credits"(uuid, numeric, text, text) from public, anon;
grant execute on function "better_supabase"."adjust_credits"(uuid, numeric, text, text) to authenticated, service_role;

-- Revokes a grant, such as a refunded top-up: what is left of it leaves the
-- balance. Service role or platform staff with credits.grant.
create or replace function "better_supabase"."revoke_credit_grant"(grant_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff revoke credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  if not found then
    raise exception 'no such credit grant' using errcode = 'P0002', hint = 'CREDITS_NOT_FOUND';
  end if;
  perform "better_supabase"."credit_lock"(v_grant."tenant_id");
  perform "better_supabase"."credit_grant_close"(v_grant."id", 'revoked', nullif(trim(revoke_credit_grant.reason), ''));
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(v_grant."tenant_id")::text);
end;
$$;
revoke execute on function "better_supabase"."revoke_credit_grant"(uuid, text) from public, anon;
grant execute on function "better_supabase"."revoke_credit_grant"(uuid, text) to authenticated, service_role;

-- The job that expires grants past their date, up to max_rows tenants a
-- run, and returns how many grants it expired. Reads already leave expired
-- grants out; the job writes their expire transactions and events.
create or replace function "better_supabase"."expire_credits"(max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_count integer := 0;
  v_before integer;
begin
  for v_tenant in
    select distinct x."tenant_id" from "better_supabase"."credit_grants" x
    where x."status" = 'active' and x."expires_at" <= now()
    limit greatest(coalesce(max_rows, 500), 1)
  loop
    select count(*) into v_before from "better_supabase"."credit_grants" x
      where x."tenant_id" = v_tenant and x."status" = 'active' and x."expires_at" <= now();
    perform "better_supabase"."credit_lock"(v_tenant);
    perform "better_supabase"."credit_sync"(v_tenant);
    v_count := v_count + v_before;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_credits"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."expire_credits"(integer) to service_role;

-- Tenant's grants, newest first: the active ones, or all with
-- include_closed. Needs credits.read.
create or replace function "better_supabase"."list_credit_grants"(tenant uuid, include_closed boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_grants.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'remaining', x."remaining"::text, 'expiresAt', x."expires_at", 'periodStart', x."period_starts_at", 'status', x."status",
      'reason', x."reason", 'referenceType', x."reference_type", 'referenceId', x."reference_id", 'createdBy', x."created_by",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from "better_supabase"."credit_grants" x
    where x."tenant_id" = list_credit_grants.tenant
      and (coalesce(list_credit_grants.include_closed, false) or x."status" = 'active')
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_grants"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_credit_grants"(uuid, boolean) to authenticated, service_role;

-- Tenant's credit history, newest first: grants, consumption, adjustments,
-- expiries and revocations, max_rows at a time (default 50, at most 500),
-- before a time for the next page. Needs credits.read.
create or replace function "better_supabase"."list_credit_transactions"(tenant uuid, max_rows integer default 50, before timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_transactions.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'uncovered', x."uncovered"::text, 'grantId', x."grant_id", 'meter', x."meter", 'quantity', x."quantity"::text,
      'slices', x."slices", 'balanceAfter', x."balance_after"::text, 'reason', x."reason", 'actorId', x."actor_id",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."credit_transactions" y
      where y."tenant_id" = list_credit_transactions.tenant
        and (list_credit_transactions.before is null or y."created_at" < list_credit_transactions.before)
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_credit_transactions.max_rows, 50), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_transactions"(uuid, integer, timestamptz) from public, anon;
grant execute on function "better_supabase"."list_credit_transactions"(uuid, integer, timestamptz) to authenticated, service_role;

-- Sets the balance under which tenant's credit managers are notified; null
-- goes back to the module's lowBalance option. Needs credits.manage.
create or replace function "better_supabase"."set_credit_threshold"(tenant uuid, threshold numeric, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_credit_threshold.tenant, 'credits.manage'), false)) then
    raise exception 'not allowed to manage credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_threshold.threshold < 0 then
    raise exception 'threshold must be zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_accounts" x where x."tenant_id" = set_credit_threshold.tenant for update;
  if set_credit_threshold.expected_version is not null and found and v_seen is distinct from set_credit_threshold.expected_version then
    raise exception 'the credit account changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_accounts" as x ("tenant_id", "low_threshold") values (set_credit_threshold.tenant, set_credit_threshold.threshold)
  on conflict ("tenant_id") do update set "low_threshold" = excluded."low_threshold", "low_notified_at" = null, "updated_at" = now()
  returning * into v_account;
  null;
  perform "better_supabase"."credit_low_check"(set_credit_threshold.tenant);
  return jsonb_build_object('organizationId', set_credit_threshold.tenant, 'threshold', coalesce(v_account."low_threshold", 0)::text,
    'balance', "better_supabase"."credit_available"(set_credit_threshold.tenant)::text, 'updatedAt', v_account."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_credit_threshold"(uuid, numeric, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_threshold"(uuid, numeric, timestamptz) to authenticated, service_role;


-- Sets what one use of meter costs: credits per "per" units (default 1),
-- with an optional unit and label for price lists. A meter outside the
-- usage meter catalog is refused when the catalog lists any. expected_version
-- is the rate's updatedAt as the caller read it: a rate changed since is
-- refused with STALE_WRITE. Service role or platform staff with credits.grant.
create or replace function "better_supabase"."set_credit_rate"(meter text, credits numeric, per numeric default 1, unit text default null, label text default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_new boolean;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_rate.credits is null or set_credit_rate.credits < 0 or coalesce(set_credit_rate.per, 1) <= 0 then
    raise exception 'credits must be zero or more and per above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if "better_supabase"."usage_meters"() <> '{}'::jsonb and not ("better_supabase"."usage_meters"() ? set_credit_rate.meter) then
    raise exception 'the meter is not in the usage meter catalog' using errcode = '22023', hint = 'CREDITS_METER_UNKNOWN';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_rates" x where x."meter" = set_credit_rate.meter for update;
  v_new := not found;
  if set_credit_rate.expected_version is not null and not v_new and v_seen is distinct from set_credit_rate.expected_version then
    raise exception 'the credit rate changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_rates" as x ("meter", "credits", "per", "unit", "label")
  values (set_credit_rate.meter, set_credit_rate.credits, coalesce(set_credit_rate.per, 1), set_credit_rate.unit, set_credit_rate.label)
  on conflict ("meter") do update set "credits" = excluded."credits", "per" = excluded."per",
    "unit" = excluded."unit", "label" = excluded."label", "updated_at" = now()
  returning * into v_rate;
  if v_new then
    null;
  else
    null;
  end if;
  return jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text,
      'unit', coalesce(v_rate."unit", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'unit'),
      'label', coalesce(v_rate."label", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'label'), 'updatedAt', v_rate."updated_at");
exception
  when check_violation then
    raise exception 'a meter is lowercase letters, digits and . _ : -, and a unit or label is short text' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) to authenticated, service_role;

-- Removes meter from the rate card: its usage costs nothing from then on.
-- Service role or platform staff with credits.grant.
create or replace function "better_supabase"."delete_credit_rate"(meter text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_rates" x where x."meter" = delete_credit_rate.meter returning * into v_rate;
  if v_rate."meter" is null then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_credit_rate"(text) from public, anon;
grant execute on function "better_supabase"."delete_credit_rate"(text) to authenticated, service_role;

-- The rate card, by meter, with each meter's unit and label. Every signed-in
-- user may read it.
create or replace function "better_supabase"."list_credit_rates"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('meter', x."meter", 'credits', x."credits"::text, 'per', x."per"::text,
      'unit', coalesce(x."unit", "better_supabase"."usage_meters"() -> x."meter" ->> 'unit'),
      'label', coalesce(x."label", "better_supabase"."usage_meters"() -> x."meter" ->> 'label'), 'updatedAt', x."updated_at") order by x."meter"), '[]'::jsonb) from "better_supabase"."credit_rates" x
$$;
revoke execute on function "better_supabase"."list_credit_rates"() from public, anon;
grant execute on function "better_supabase"."list_credit_rates"() to authenticated, service_role;

-- Sets the credits plan grants each period (day, week, month, year or
-- billing, the subscription's period), or with tenant set, that tenant's own
-- allowance (plan names it). A change applies from the next period.
-- expected_version is the allowance's updatedAt as the caller read it: one
-- changed since is refused with STALE_WRITE. Service role or platform staff
-- with credits.grant.
create or replace function "better_supabase"."set_credit_allowance"(tenant uuid, plan text, amount numeric, period text default 'billing', expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
  v_new boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_allowance.amount is null or set_credit_allowance.amount <= 0
    or coalesce(set_credit_allowance.period, 'billing') not in ('day', 'week', 'month', 'year', 'billing') then
    raise exception 'an allowance needs an amount above zero and a period of day, week, month, year or billing' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select * into v_row from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = set_credit_allowance.tenant or (x."tenant_id" is null and set_credit_allowance.tenant is null))
      and x."plan" = set_credit_allowance.plan
    for update;
  v_new := not found;
  if set_credit_allowance.expected_version is not null and not v_new
    and v_row."updated_at" is distinct from set_credit_allowance.expected_version then
    raise exception 'the credit allowance changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_new then
    insert into "better_supabase"."credit_allowances" ("tenant_id", "plan", "amount", "period")
    values (set_credit_allowance.tenant, set_credit_allowance.plan, set_credit_allowance.amount, coalesce(set_credit_allowance.period, 'billing'))
    returning * into v_row;
    null;
  else
    update "better_supabase"."credit_allowances" x set "amount" = set_credit_allowance.amount, "period" = coalesce(set_credit_allowance.period, 'billing'),
      "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text,
      'period', v_row."period", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when check_violation then
    raise exception 'a plan is 1 to 100 characters' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) to authenticated, service_role;

-- Removes an allowance; grants already made stay until they expire. Service
-- role or platform staff with credits.grant.
create or replace function "better_supabase"."delete_credit_allowance"(tenant uuid, plan text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = delete_credit_allowance.tenant or (x."tenant_id" is null and delete_credit_allowance.tenant is null))
      and x."plan" = delete_credit_allowance.plan
    returning * into v_row;
  if v_row."id" is null then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_credit_allowance"(uuid, text) from public, anon;
grant execute on function "better_supabase"."delete_credit_allowance"(uuid, text) to authenticated, service_role;

-- The allowances: every plan's and every tenant's, or with tenant set, the
-- plans' and that tenant's own. Service role or platform staff with
-- credits.grant.
create or replace function "better_supabase"."list_credit_allowances"(tenant uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff read credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'plan', x."plan", 'amount', x."amount"::text,
      'period', x."period", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."tenant_id" nulls first, x."plan")
    from "better_supabase"."credit_allowances" x
    where list_credit_allowances.tenant is null or x."tenant_id" is null or x."tenant_id" = list_credit_allowances.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_allowances"(uuid) from public, anon;
grant execute on function "better_supabase"."list_credit_allowances"(uuid) to authenticated, service_role;

-- Pays for usage in credits: an increase of a usage counter on a meter with
-- a rate debits what it costs, rounded up, from the tenant's grants.
create or replace function "better_supabase"."credit_usage_consume"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_delta numeric;
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_cost numeric;
begin
  v_delta := new."value" - case when tg_op = 'UPDATE' then old."value" else 0 end;
  if v_delta <= 0 then
    return null;
  end if;
  select * into v_rate from "better_supabase"."credit_rates" x where x."meter" = new."meter";
  if not found then
    return null;
  end if;
  v_cost := round(ceil(v_delta * v_rate."credits" / v_rate."per" * 100) / 100, 2);
  if v_cost <= 0 then
    return null;
  end if;
  perform "better_supabase"."credit_lock"(new."tenant_id");
  perform "better_supabase"."credit_sync"(new."tenant_id");
  perform "better_supabase"."credit_debit"(new."tenant_id", v_cost, new."meter", v_delta, 'consume', null, null, true);
  return null;
end;
$$;
revoke execute on function "better_supabase"."credit_usage_consume"() from public, anon, authenticated;
-- No column list: a trigger on a column blocks the usage block from changing that column's type.
-- The function returns early when the value did not grow.

create trigger "bsb_credit_usage_consume" after insert or update on "better_supabase"."usage_counters"
  for each row execute function "better_supabase"."credit_usage_consume"();

-- The credit_grant status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_credit_grant_status"()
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
  v_move := (case v_from || '>' || v_to when 'active>exhausted' then 'exhaust' when 'active>expired' then 'expire' when 'active>revoked' then 'revoke' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the credit grant can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_credit_grant_status"() from public, anon, authenticated;
create trigger "bsb_credit_grant_status_guard" after update on "better_supabase"."credit_grants"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_credit_grant_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."credit_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."credit_grants" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_grants" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_grants" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_grants" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."credit_transactions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_transactions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_transactions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_transactions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."credit_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."credit_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."credit_allowances"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What credits declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_credits"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"credits","level":4,"operations":{"read":"credits.read","manage":"credits.manage","grant":"credits.grant"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_credits"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_credits"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block-data credits
-- @bsb-hash sha256:b011fc86bc90099f21db6bd8afa3987cc97945e971640b2440ad890306c213ab
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('credits', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block credits@1 managed
-- @bsb-hash sha256:62a9a5ea70f407429426d6380f9c5ea3f46c0f36361b8020242041501ab787d9
-- A credit balance per tenant: plan allowances that reset each period, top-up packs with or without an expiry and manual adjustments, spent expiring first by usage on metered actions at a rate card's price, with estimates before an action, a balance broken down by grant and meter, a history, low-balance notices and quota_exceeded when the balance is short.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Credits per tenant: grants from a plan allowance, top-up packs and manual
-- adjustments, spent expiring first by usage recorded on metered actions at
-- the rate card's price, with estimates, a balance and low-balance notices.

-- One row per tenant that has used credits: the low-balance threshold and
-- when the last low-balance notice went out. Debits lock this row, so two
-- calls cannot both spend the last credits.
create table "better_supabase"."credit_accounts" (
  "tenant_id" uuid primary key,
  "low_threshold" numeric constraint bsb_credit_accounts_low_threshold_check check ("low_threshold" is null or "low_threshold" >= 0),
  "low_notified_at" timestamptz,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."credit_accounts" enable row level security;
revoke all on "better_supabase"."credit_accounts" from public, anon, authenticated;
grant select on "better_supabase"."credit_accounts" to authenticated;
grant all on "better_supabase"."credit_accounts" to service_role;
create policy bsb_credit_accounts_read on "better_supabase"."credit_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- Credits a tenant holds: a plan's allowance for one period, a top-up pack
-- or a manual adjustment. The balance is the remaining of the active grants
-- that have not expired; debits take the grant that expires first.
create table "better_supabase"."credit_grants" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_credit_grants_kind_check check ("kind" in ('allowance', 'top_up', 'adjustment')),
  "amount" numeric not null constraint bsb_credit_grants_amount_check check ("amount" > 0),
  "remaining" numeric not null constraint bsb_credit_grants_remaining_check check ("remaining" >= 0),
  "expires_at" timestamptz,
  "period_starts_at" timestamptz,
  "status" text not null default 'active' constraint bsb_credit_grants_status_check check ("status" in ('active', 'exhausted', 'expired', 'revoked')),
  "reason" text constraint bsb_credit_grants_reason_check check ("reason" is null or length("reason") <= 2000),
  "reference_type" text constraint bsb_credit_grants_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_credit_grants_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "request_key" text constraint bsb_credit_grants_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_credit_grants_check check ("remaining" <= "amount"),
  constraint bsb_credit_grants_check1 check (("kind" = 'allowance') = ("period_starts_at" is not null)),
  constraint bsb_credit_grants_check2 check ("kind" <> 'adjustment' or "reason" is not null)
);
create index "credit_grants_spend_idx" on "better_supabase"."credit_grants" ("tenant_id", "expires_at") where "status" = 'active';
create index "credit_grants_tenant_idx" on "better_supabase"."credit_grants" ("tenant_id", "created_at" desc);
create index "credit_grants_expiry_idx" on "better_supabase"."credit_grants" ("expires_at") where "status" = 'active' and "expires_at" is not null;
create unique index "credit_grants_period_key" on "better_supabase"."credit_grants" ("tenant_id", "period_starts_at") where "kind" = 'allowance';
create unique index "credit_grants_request_key" on "better_supabase"."credit_grants" ("tenant_id", "request_key") where "request_key" is not null;
alter table "better_supabase"."credit_grants" enable row level security;
revoke all on "better_supabase"."credit_grants" from public, anon, authenticated;
grant select on "better_supabase"."credit_grants" to authenticated;
grant all on "better_supabase"."credit_grants" to service_role;
create policy bsb_credit_grants_read on "better_supabase"."credit_grants"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The append-only history of a tenant's credits. amount is signed: a grant
-- adds, a consume, adjust, expire or revoke takes away. A debit that spans
-- several grants is one row, with the grants it took from in slices.
create table "better_supabase"."credit_transactions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_credit_transactions_kind_check check ("kind" in ('grant', 'consume', 'adjust', 'expire', 'revoke')),
  "amount" numeric not null,
  "uncovered" numeric not null default 0 constraint bsb_credit_transactions_uncovered_check check ("uncovered" >= 0),
  "grant_id" uuid references "better_supabase"."credit_grants" ("id") on delete cascade,
  "meter" text,
  "quantity" numeric,
  "slices" jsonb not null default '[]'::jsonb,
  "balance_after" numeric not null default 0,
  "reason" text constraint bsb_credit_transactions_reason_check check ("reason" is null or length("reason") <= 2000),
  "request_key" text constraint bsb_credit_transactions_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "actor_id" uuid,
  "created_at" timestamptz not null default clock_timestamp()
);
create index "credit_transactions_tenant_idx" on "better_supabase"."credit_transactions" ("tenant_id", "created_at" desc);
create index "credit_transactions_grant_idx" on "better_supabase"."credit_transactions" ("grant_id") where "grant_id" is not null;
create unique index "credit_transactions_request_key" on "better_supabase"."credit_transactions" ("tenant_id", "request_key") where "request_key" is not null;
alter table "better_supabase"."credit_transactions" enable row level security;
revoke all on "better_supabase"."credit_transactions" from public, anon, authenticated;
grant select on "better_supabase"."credit_transactions" to authenticated;
grant all on "better_supabase"."credit_transactions" to service_role;
create policy bsb_credit_transactions_read on "better_supabase"."credit_transactions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The rate card: what one use of a usage meter costs. credits are charged
-- per "per" units, so 1 credit per 1000 tokens is credits 1, per 1000.
-- Every signed-in user may read it, so an app can show prices up front.
create table "better_supabase"."credit_rates" (
  "meter" text primary key constraint bsb_credit_rates_meter_check check ("meter" ~ '^[a-z][a-z0-9_.:-]{0,99}$'),
  "credits" numeric not null constraint bsb_credit_rates_credits_check check ("credits" >= 0),
  "per" numeric not null default 1 constraint bsb_credit_rates_per_check check ("per" > 0),
  "unit" text constraint bsb_credit_rates_unit_check check ("unit" is null or length("unit") <= 40),
  "label" text constraint bsb_credit_rates_label_check check ("label" is null or length("label") <= 200),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."credit_rates" enable row level security;
revoke all on "better_supabase"."credit_rates" from public, anon, authenticated;
grant select on "better_supabase"."credit_rates" to authenticated;
grant all on "better_supabase"."credit_rates" to service_role;
create policy bsb_credit_rates_read on "better_supabase"."credit_rates"
  for select to authenticated
  using (true);

-- The credits each plan grants per period, or one tenant's own allowance.
-- plan '*' applies to every tenant; a tenant's row wins over its plans.
create table "better_supabase"."credit_allowances" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "plan" text not null constraint bsb_credit_allowances_plan_check check (length("plan") >= 1 and length("plan") <= 100),
  "amount" numeric not null constraint bsb_credit_allowances_amount_check check ("amount" > 0),
  "period" text not null default 'billing' constraint bsb_credit_allowances_period_check check ("period" in ('day', 'week', 'month', 'year', 'billing')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("tenant_id", "plan")
);
create index "credit_allowances_tenant_idx" on "better_supabase"."credit_allowances" ("tenant_id");
alter table "better_supabase"."credit_allowances" enable row level security;
revoke all on "better_supabase"."credit_allowances" from public, anon, authenticated;
grant all on "better_supabase"."credit_allowances" to service_role;

-- Posts a credit change on the ledger: the tenant's credit balance account
-- against the credits pool, in units at the module's precision. Internal.
create or replace function "better_supabase"."credit_post"(tenant uuid, transaction_id uuid, amount numeric)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if amount = 0 then
    return;
  end if;
  perform "better_supabase"."ledger_post"(credit_post.tenant, 'credits.changed',
    jsonb_build_array(
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(credit_post.tenant, 'credit_balance', 'credits:balance', 'Credits', 'credit', 2::smallint,
        null, null, null, false, 'credits.read', 'credits', null), 'amount', round(credit_post.amount * 100)::bigint),
      jsonb_build_object('account', "better_supabase"."ledger_account_for"(credit_post.tenant, 'credit_pool', 'credits:pool', 'Credits pool', 'credit', 2::smallint,
        null, null, null, true, 'credits.read', 'credits', null), 'amount', -round(credit_post.amount * 100)::bigint)),
    'credit_transactions', credit_post.transaction_id::text, null, 'credits:' || credit_post.transaction_id::text);
end;
$$;
revoke execute on function "better_supabase"."credit_post"(uuid, uuid, numeric) from public, anon, authenticated;

-- The tenant's account row, created on first use and locked for the rest of
-- the transaction, so debits on one tenant run one at a time. Internal.
create or replace function "better_supabase"."credit_lock"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into "better_supabase"."credit_accounts" ("tenant_id") values (credit_lock.tenant) on conflict do nothing;
  perform 1 from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_lock.tenant for update;
end;
$$;
revoke execute on function "better_supabase"."credit_lock"(uuid) from public, anon, authenticated;

-- The allowance that applies to tenant: its own row, else the largest of its
-- plans' rows (plan '*' for every tenant). No row without an allowance.
create or replace function "better_supabase"."credit_allowance_for"(tenant uuid)
returns table (amount numeric, period text)
language sql
stable
security definer
set search_path = ''
as $$
  select x."amount", x."period" from "better_supabase"."credit_allowances" x
  where x."tenant_id" = credit_allowance_for.tenant
     or (x."tenant_id" is null and (x."plan" = '*' or x."plan" = any (better_supabase.tenant_entitlements(tenant))))
  order by (x."tenant_id" is not null) desc, x."amount" desc
  limit 1
$$;
revoke execute on function "better_supabase"."credit_allowance_for"(uuid) from public, anon, authenticated;

-- The allowance of the current period that no grant holds yet: amount and
-- window. Reads show it as part of the balance before the first debit of the
-- period writes its grant. Internal.
create or replace function "better_supabase"."credit_pending_allowance"(tenant uuid)
returns table (amount numeric, starts_at timestamptz, ends_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select al.amount, win.starts_at, win.ends_at
  from "better_supabase"."credit_allowance_for"(credit_pending_allowance.tenant) al,
    lateral "better_supabase"."usage_window"(credit_pending_allowance.tenant, al.period) win
  where not exists (
    select 1 from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_pending_allowance.tenant and x."kind" = 'allowance' and x."period_starts_at" = win.starts_at
  )
$$;
revoke execute on function "better_supabase"."credit_pending_allowance"(uuid) from public, anon, authenticated;

-- What tenant can spend now, the pending allowance included. Internal.
create or replace function "better_supabase"."credit_available"(tenant uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_available.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))
    + coalesce((select p.amount from "better_supabase"."credit_pending_allowance"(credit_available.tenant) p), 0)
$$;
revoke execute on function "better_supabase"."credit_available"(uuid) from public, anon, authenticated;

-- Writes a grant with its transaction, ledger posting and event, and clears a
-- low-balance notice once the balance is back over the threshold. Internal.
create or replace function "better_supabase"."credit_grant_add"(
  tenant uuid,
  kind text,
  amount numeric,
  expires_at timestamptz,
  period_start timestamptz,
  reason text,
  reference_type text,
  reference_id text,
  request_key text,
  fields jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx uuid;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_grant_create"(uuid, text, numeric)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::numeric)', v_hook::oid::regproc)
        using credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount;
    end if;
  end;
  insert into "better_supabase"."credit_grants" ("tenant_id", "kind", "amount", "remaining", "expires_at", "period_starts_at", "reason",
    "reference_type", "reference_id", "request_key", "created_by")
  values (credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount, credit_grant_add.amount, credit_grant_add.expires_at,
    credit_grant_add.period_start, credit_grant_add.reason, credit_grant_add.reference_type, credit_grant_add.reference_id,
    credit_grant_add.request_key, auth.uid())
  returning * into v_grant;
  insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
  values (credit_grant_add.tenant, 'grant', credit_grant_add.amount, v_grant."id", (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_add.reason, auth.uid())
  returning "id" into v_tx;
  perform "better_supabase"."credit_post"(credit_grant_add.tenant, v_tx, credit_grant_add.amount);
  perform "better_supabase".emit_event('credit_grant.created', jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason"), 'credit-grants/' || v_grant."id"::text, (v_grant."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_grant.created',
    category => 'billing',
    target_type => 'credit_grant',
    record_id => v_grant."id"::text,
    summary => 'granted credits',
    tenant => (v_grant."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason")
  );
  update "better_supabase"."credit_accounts" x set "low_notified_at" = null, "updated_at" = now()
    where x."tenant_id" = credit_grant_add.tenant and x."low_notified_at" is not null
      and (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) >= coalesce(x."low_threshold", 0);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_grant_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_grant."id";
    end if;
  end;
  return v_grant."id";
end;
$$;
revoke execute on function "better_supabase"."credit_grant_add"(uuid, text, numeric, timestamptz, timestamptz, text, text, text, text, jsonb) from public, anon, authenticated;

-- Ends an active grant as expired or revoked: what is left of it leaves the
-- balance with an expire or revoke transaction. Internal.
create or replace function "better_supabase"."credit_grant_close"(grant_id uuid, status text, reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_left numeric;
  v_tx uuid;
begin
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = credit_grant_close.grant_id for update;
  if not found or v_grant."status" <> 'active' then
    return;
  end if;
  v_left := v_grant."remaining";
  update "better_supabase"."credit_grants" x set "remaining" = 0, "status" = credit_grant_close.status
    where x."id" = v_grant."id"
    returning * into v_grant;
  if v_left > 0 then
    insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
    values (v_grant."tenant_id", case when credit_grant_close.status = 'expired' then 'expire' else 'revoke' end, -v_left, v_grant."id",
      (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = v_grant."tenant_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_close.reason, auth.uid())
    returning "id" into v_tx;
    perform "better_supabase"."credit_post"(v_grant."tenant_id", v_tx, -v_left);
  end if;
  if credit_grant_close.status = 'expired' then
    perform "better_supabase".emit_event('credit_grant.expired', jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason"), 'credit-grants/' || v_grant."id"::text, (v_grant."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_grant.expired',
    category => 'billing',
    target_type => 'credit_grant',
    record_id => v_grant."id"::text,
    summary => 'credits expired',
    tenant => (v_grant."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason")
  );
  else
    perform "better_supabase".emit_event('credit_grant.revoked', jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason"), 'credit-grants/' || v_grant."id"::text, (v_grant."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_grant.revoked',
    category => 'billing',
    target_type => 'credit_grant',
    record_id => v_grant."id"::text,
    summary => 'revoked credits',
    tenant => (v_grant."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_grant."tenant_id", 'id', v_grant."id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
        'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'status', v_grant."status", 'reason', v_grant."reason")
  );
  end if;
end;
$$;
revoke execute on function "better_supabase"."credit_grant_close"(uuid, text, text) from public, anon, authenticated;

-- Brings tenant's grants up to date under its lock: expires grants past
-- their date and writes the allowance grant of the current period. Internal.
create or replace function "better_supabase"."credit_sync"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_grant uuid;
  v_pending record;
begin
  for v_grant in
    select x."id" from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_sync.tenant and x."status" = 'active' and x."expires_at" <= now()
    order by x."expires_at"
  loop
    perform "better_supabase"."credit_grant_close"(v_grant, 'expired', null);
  end loop;
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_sync.tenant);
  if found and v_pending.amount > 0 and v_pending.ends_at > now() then
    perform "better_supabase"."credit_grant_add"(credit_sync.tenant, 'allowance', v_pending.amount, v_pending.ends_at, v_pending.starts_at,
      null, null, null, null, null);
  end if;
end;
$$;
revoke execute on function "better_supabase"."credit_sync"(uuid) from public, anon, authenticated;

-- Notifies the tenant's credit managers once when the balance falls under
-- the threshold; a grant that lifts it back over clears the notice. Internal.
create or replace function "better_supabase"."credit_low_check"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_balance numeric;
  v_threshold numeric;
  v_now timestamptz := now();
  v_claims text;
begin
  select * into v_account from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_low_check.tenant;
  v_threshold := coalesce(v_account."low_threshold", 0);
  v_balance := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_low_check.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if v_threshold <= 0 or v_balance >= v_threshold or v_account."low_notified_at" is not null then
    return;
  end if;
  update "better_supabase"."credit_accounts" x set "low_notified_at" = v_now where x."tenant_id" = credit_low_check.tenant
    returning * into v_account;
  perform "better_supabase".emit_event('credit_account.low_balance_reached', jsonb_build_object('organizationId', credit_low_check.tenant, 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_low_check.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'threshold', v_account."low_threshold"::text), 'credit-accounts/' || credit_low_check.tenant::text, (credit_low_check.tenant)::text, null, 'better-supabase/credits');
  if better_supabase.import_run() is null then
      v_claims := current_setting('request.jwt.claims', true);
      perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
      perform "better_supabase"."notify"(jsonb_build_object(
      'type', 'credit_account.low_balance_reached',
      'tenant', credit_low_check.tenant,
      'summary', 'Credits are running low',
      'permission', 'credits.manage',
      'watchers', false,
      'key', 'credits-low:' || credit_low_check.tenant::text || ':' || v_now::text,
      'data', jsonb_build_object('balance', v_balance::text, 'threshold', v_threshold::text)
    ));
      perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    end if;
end;
$$;
revoke execute on function "better_supabase"."credit_low_check"(uuid) from public, anon, authenticated;

-- Takes amount from tenant's grants, the one that expires first first, as
-- one transaction. The caller holds the lock and has synced. With enforce, a
-- balance short of amount raises quota_exceeded (SQLSTATE BSQ29) and takes
-- nothing; without, the rest is kept as uncovered. Internal.
create or replace function "better_supabase"."credit_debit"(
  tenant uuid,
  amount numeric,
  meter text,
  quantity numeric,
  kind text,
  reason text,
  request_key text,
  enforce boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_need numeric := credit_debit.amount;
  v_take numeric;
  v_avail numeric;
  v_slices jsonb := '[]'::jsonb;
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_reset timestamptz;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_account_consume"(uuid, numeric, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::numeric, $3::text)', v_hook::oid::regproc)
        using credit_debit.tenant, credit_debit.amount, credit_debit.meter;
    end if;
  end;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if credit_debit.enforce and v_avail < credit_debit.amount then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(credit_debit.tenant) al,
      lateral "better_supabase"."usage_window"(credit_debit.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', credit_debit.amount, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', coalesce(credit_debit.meter, 'credits'),
        'limit', v_avail,
        'required', credit_debit.amount,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  for v_grant in
    select * from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_debit.tenant and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" asc nulls last, x."created_at", x."id"
    for update
  loop
    exit when v_need <= 0;
    v_take := least(v_need, v_grant."remaining");
    update "better_supabase"."credit_grants" x set "remaining" = x."remaining" - v_take,
        "status" = case when x."remaining" - v_take = 0 then 'exhausted' else x."status" end
      where x."id" = v_grant."id";
    v_slices := v_slices || jsonb_build_object('grantId', v_grant."id", 'amount', v_take::text);
    v_need := v_need - v_take;
  end loop;
  insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "uncovered", "meter", "quantity", "slices",
    "balance_after", "reason", "request_key", "actor_id")
  values (credit_debit.tenant, credit_debit.kind, -(credit_debit.amount - v_need), v_need, credit_debit.meter, credit_debit.quantity, v_slices,
    (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_debit.reason, credit_debit.request_key, auth.uid())
  returning * into v_tx;
  perform "better_supabase"."credit_post"(credit_debit.tenant, v_tx."id", v_tx."amount");
  perform "better_supabase".emit_event('credit_transaction.consumed', jsonb_build_object('organizationId', v_tx."tenant_id", 'id', v_tx."id", 'kind', v_tx."kind", 'amount', (-v_tx."amount")::text,
      'uncovered', v_tx."uncovered"::text, 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text, 'balance', v_tx."balance_after"::text), 'credit-transactions/' || v_tx."id"::text, (v_tx."tenant_id")::text, null, 'better-supabase/credits');
  perform "better_supabase"."credit_low_check"(credit_debit.tenant);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_account_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_tx."id";
    end if;
  end;
  return jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at");
end;
$$;
revoke execute on function "better_supabase"."credit_debit"(uuid, numeric, text, numeric, text, text, text, boolean) from public, anon, authenticated;

-- Prices actions ([{ meter, quantity }]) at the rate card: one line per
-- action, rounded up to the module's precision, and the total. A meter
-- without a rate costs nothing and has priced false. Internal.
create or replace function "better_supabase"."credit_price"(actions jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with line as (
    select e.n, e.value ->> 'meter' as action_meter, coalesce((e.value ->> 'quantity')::numeric, 1) as action_quantity,
      x."meter" as rate_meter, x."credits" as rate_credits, x."per" as rate_per, x."unit" as rate_unit, x."label" as rate_label
    from jsonb_array_elements(credit_price.actions) with ordinality as e(value, n)
    left join "better_supabase"."credit_rates" x on x."meter" = e.value ->> 'meter'
  ),
  priced as (
    select line.*, case when line.rate_meter is null then 0 else round(ceil((line.action_quantity * line.rate_credits / line.rate_per) * 100) / 100, 2) end as cost
    from line
  )
  select jsonb_build_object(
    'lines', coalesce(jsonb_agg(jsonb_build_object(
      'meter', p.action_meter, 'quantity', p.action_quantity::text,
      'unit', coalesce(p.rate_unit, "better_supabase"."usage_meters"() -> p.action_meter ->> 'unit'),
      'label', coalesce(p.rate_label, "better_supabase"."usage_meters"() -> p.action_meter ->> 'label'),
      'rate', p.rate_credits::text, 'per', p.rate_per::text, 'credits', p.cost::text, 'priced', p.rate_meter is not null
    ) order by p.n), '[]'::jsonb),
    'total', coalesce(sum(p.cost), 0)::text)
  from priced p
$$;
revoke execute on function "better_supabase"."credit_price"(jsonb) from public, anon, authenticated;

-- The balance of tenant: what can be spent now, the grants that hold it
-- (with the current period's allowance before its first use), the threshold,
-- and what each meter used in the current period. The period is the
-- allowance's, or the month without one. Needs credits.read.
create or replace function "better_supabase"."credit_balance"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_allowance record;
  v_window record;
  v_pending record;
  v_balance numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', credit_balance.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_account from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_balance.tenant;
  select * into v_allowance from "better_supabase"."credit_allowance_for"(credit_balance.tenant);
  select * into v_window from "better_supabase"."usage_window"(credit_balance.tenant, coalesce(v_allowance.period, 'month'));
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_balance.tenant);
  v_balance := "better_supabase"."credit_available"(credit_balance.tenant);
  return jsonb_build_object(
    'organizationId', credit_balance.tenant,
    'balance', v_balance::text,
    'threshold', coalesce(v_account."low_threshold", 0)::text,
    'low', coalesce(v_account."low_threshold", 0) > 0 and v_balance < coalesce(v_account."low_threshold", 0),
    'periodStart', v_window.starts_at,
    'periodEnd', v_window.ends_at,
    'allowance', case when v_allowance.amount is null then null else jsonb_build_object(
      'amount', v_allowance.amount::text,
      'period', v_allowance.period,
      'remaining', coalesce(v_pending.amount, (
        select sum(x."remaining") from "better_supabase"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'allowance' and x."period_starts_at" = v_window.starts_at
          and x."status" in ('active', 'exhausted')
      ), 0)::text) end,
    'grants', coalesce((
      select jsonb_agg(item order by sort_expires nulls last, sort_created)
      from (
        select jsonb_build_object('id', x."id", 'kind', x."kind", 'amount', x."amount"::text, 'remaining', x."remaining"::text,
            'expiresAt', x."expires_at", 'reason', x."reason", 'createdAt', x."created_at") as item,
          x."expires_at" as sort_expires, x."created_at" as sort_created
        from "better_supabase"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."status" = 'active' and x."remaining" > 0
          and (x."expires_at" is null or x."expires_at" > now())
        union all
        select jsonb_build_object('id', null, 'kind', 'allowance', 'amount', v_pending.amount::text, 'remaining', v_pending.amount::text,
            'expiresAt', v_pending.ends_at, 'reason', null, 'createdAt', v_pending.starts_at), v_pending.ends_at, v_pending.starts_at
        where v_pending.amount is not null
      ) held
    ), '[]'::jsonb),
    'meters', coalesce((
      select jsonb_agg(jsonb_build_object('meter', u.meter, 'quantity', u.quantity::text, 'credits', u.credits::text,
          'unit', coalesce(rc."unit", "better_supabase"."usage_meters"() -> u.meter ->> 'unit'),
          'label', coalesce(rc."label", "better_supabase"."usage_meters"() -> u.meter ->> 'label')) order by u.credits desc, u.meter)
      from (
        select x."meter" as meter, sum(x."quantity") as quantity, -sum(x."amount") as credits
        from "better_supabase"."credit_transactions" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'consume' and x."created_at" >= v_window.starts_at
        group by x."meter"
      ) u
      left join "better_supabase"."credit_rates" rc on rc."meter" = u.meter
    ), '[]'::jsonb),
    'used', coalesce((
      select -sum(x."amount") from "better_supabase"."credit_transactions" x
      where x."tenant_id" = credit_balance.tenant and x."kind" in ('consume', 'adjust') and x."created_at" >= v_window.starts_at
    ), 0)::text
  );
end;
$$;
revoke execute on function "better_supabase"."credit_balance"(uuid) from public, anon;
grant execute on function "better_supabase"."credit_balance"(uuid) to authenticated, service_role;

-- Prices actions ([{ meter, quantity }]) before running them: the lines and
-- total, the balance, what it would be after, and status: ok, low (after
-- falls under the low-balance threshold) or insufficient (more than the
-- balance). Needs credits.read.
create or replace function "better_supabase"."estimate_credits"(tenant uuid, actions jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_price jsonb;
  v_total numeric;
  v_balance numeric;
  v_threshold numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', estimate_credits.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_balance := "better_supabase"."credit_available"(estimate_credits.tenant);
  select x."low_threshold" into v_threshold from "better_supabase"."credit_accounts" x where x."tenant_id" = estimate_credits.tenant;
  v_threshold := coalesce(v_threshold, 0);
  return v_price || jsonb_build_object(
    'balance', v_balance::text,
    'after', greatest(v_balance - v_total, 0)::text,
    'shortfall', greatest(v_total - v_balance, 0)::text,
    'threshold', v_threshold::text,
    'status', case when v_total > v_balance then 'insufficient'
      when v_threshold > 0 and v_balance - v_total < v_threshold then 'low' else 'ok' end
  );
end;
$$;
revoke execute on function "better_supabase"."estimate_credits"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."estimate_credits"(uuid, jsonb) to authenticated, service_role;

-- Records actions ([{ meter, quantity }]) on their usage meters and pays for
-- them in credits, all or none. With enforce, a balance short of the total
-- raises quota_exceeded first and records nothing. idempotency_key is per
-- call: a repeat records and charges nothing. Needs usage.record.
create or replace function "better_supabase"."spend_credits"(
  tenant uuid,
  actions jsonb,
  idempotency_key text default null,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_price jsonb;
  v_total numeric;
  v_avail numeric;
  v_outcome jsonb;
  v_reset timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', spend_credits.tenant, 'usage.record'), false)) then
    raise exception 'not allowed to record usage in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(spend_credits.tenant);
  perform "better_supabase"."credit_sync"(spend_credits.tenant);
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if true and v_total > v_avail and not (idempotency_key is not null and exists (
    select 1 from "better_supabase"."usage_events" e
    where e."tenant_id" = spend_credits.tenant
      and e."idempotency_key" = spend_credits.idempotency_key || ':' || (actions -> 0 ->> 'meter')
  )) then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(spend_credits.tenant) al,
      lateral "better_supabase"."usage_window"(spend_credits.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', v_total, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', 'credits',
        'limit', v_avail,
        'required', v_total,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  v_outcome := "better_supabase"."record_usage_batch"(spend_credits.tenant, actions, idempotency_key, false, source, metadata, actor);
  return v_price || jsonb_build_object(
    'recorded', coalesce((v_outcome ->> 'recorded')::boolean, false),
    'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text
  );
end;
$$;
revoke execute on function "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) to authenticated, service_role;

-- Grants credits to tenant: item { kind: top_up or adjustment, amount,
-- expiresAt, reason (required for an adjustment), referenceType,
-- referenceId, requestKey (a repeat returns the first grant) }. For the
-- service role (a payment webhook, a job) or platform staff with
-- credits.grant.
create or replace function "better_supabase"."grant_credits"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_kind text := coalesce(nullif(item ->> 'kind', ''), 'top_up');
  v_amount numeric := (item ->> 'amount')::numeric;
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_reason text := nullif(trim(item ->> 'reason'), '');
  v_key text := nullif(item ->> 'requestKey', '');
  v_id uuid;
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff grant credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if v_key is not null then
    select * into v_grant from "better_supabase"."credit_grants" x where x."tenant_id" = grant_credits.tenant and x."request_key" = v_key;
    if found then
      return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
    end if;
  end if;
  if v_kind not in ('top_up', 'adjustment') then
    raise exception 'kind must be top_up or adjustment; allowances come from set_credit_allowance' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_amount is null or v_amount <= 0 then
    raise exception 'amount must be above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_kind = 'adjustment' and v_reason is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_expires is not null and v_expires <= now() then
    raise exception 'expiresAt must be in the future' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(grant_credits.tenant);
  perform "better_supabase"."credit_sync"(grant_credits.tenant);
  v_id := "better_supabase"."credit_grant_add"(grant_credits.tenant, v_kind, round(ceil((v_amount) * 100) / 100, 2), v_expires, null, v_reason,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), v_key);
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = v_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
    raise exception 'a grant needs an amount above zero and a valid expiresAt' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."grant_credits"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."grant_credits"(uuid, jsonb) to authenticated, service_role;

-- Corrects tenant's balance by amount with a reason: above zero grants an
-- adjustment, below zero takes credits away, expiring first, and never below
-- zero. request_key makes a repeat return the first result. Service role or
-- platform staff with credits.grant.
create or replace function "better_supabase"."adjust_credits"(tenant uuid, amount numeric, reason text, request_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff adjust credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if nullif(trim(adjust_credits.reason), '') is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount is null or adjust_credits.amount = 0 then
    raise exception 'amount must not be zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount > 0 then
    return "better_supabase"."grant_credits"(adjust_credits.tenant, jsonb_build_object('kind', 'adjustment', 'amount', adjust_credits.amount,
      'reason', adjust_credits.reason, 'requestKey', adjust_credits.request_key));
  end if;
  if adjust_credits.request_key is not null then
    select * into v_tx from "better_supabase"."credit_transactions" x where x."tenant_id" = adjust_credits.tenant and x."request_key" = adjust_credits.request_key;
    if found then
      return jsonb_build_object('transaction', jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at"), 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
    end if;
  end if;
  perform "better_supabase"."credit_lock"(adjust_credits.tenant);
  perform "better_supabase"."credit_sync"(adjust_credits.tenant);
  v_out := "better_supabase"."credit_debit"(adjust_credits.tenant, round(ceil((-adjust_credits.amount) * 100) / 100, 2), null, null, 'adjust', trim(adjust_credits.reason), adjust_credits.request_key, true);
  return jsonb_build_object('transaction', v_out, 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
end;
$$;
revoke execute on function "better_supabase"."adjust_credits"(uuid, numeric, text, text) from public, anon;
grant execute on function "better_supabase"."adjust_credits"(uuid, numeric, text, text) to authenticated, service_role;

-- Revokes a grant, such as a refunded top-up: what is left of it leaves the
-- balance. Service role or platform staff with credits.grant.
create or replace function "better_supabase"."revoke_credit_grant"(grant_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff revoke credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  if not found then
    raise exception 'no such credit grant' using errcode = 'P0002', hint = 'CREDITS_NOT_FOUND';
  end if;
  perform "better_supabase"."credit_lock"(v_grant."tenant_id");
  perform "better_supabase"."credit_grant_close"(v_grant."id", 'revoked', nullif(trim(revoke_credit_grant.reason), ''));
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(v_grant."tenant_id")::text);
end;
$$;
revoke execute on function "better_supabase"."revoke_credit_grant"(uuid, text) from public, anon;
grant execute on function "better_supabase"."revoke_credit_grant"(uuid, text) to authenticated, service_role;

-- The job that expires grants past their date, up to max_rows tenants a
-- run, and returns how many grants it expired. Reads already leave expired
-- grants out; the job writes their expire transactions and events.
create or replace function "better_supabase"."expire_credits"(max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_count integer := 0;
  v_before integer;
begin
  for v_tenant in
    select distinct x."tenant_id" from "better_supabase"."credit_grants" x
    where x."status" = 'active' and x."expires_at" <= now()
    limit greatest(coalesce(max_rows, 500), 1)
  loop
    select count(*) into v_before from "better_supabase"."credit_grants" x
      where x."tenant_id" = v_tenant and x."status" = 'active' and x."expires_at" <= now();
    perform "better_supabase"."credit_lock"(v_tenant);
    perform "better_supabase"."credit_sync"(v_tenant);
    v_count := v_count + v_before;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_credits"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."expire_credits"(integer) to service_role;

-- Tenant's grants, newest first: the active ones, or all with
-- include_closed. Needs credits.read.
create or replace function "better_supabase"."list_credit_grants"(tenant uuid, include_closed boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_grants.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'remaining', x."remaining"::text, 'expiresAt', x."expires_at", 'periodStart', x."period_starts_at", 'status', x."status",
      'reason', x."reason", 'referenceType', x."reference_type", 'referenceId', x."reference_id", 'createdBy', x."created_by",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from "better_supabase"."credit_grants" x
    where x."tenant_id" = list_credit_grants.tenant
      and (coalesce(list_credit_grants.include_closed, false) or x."status" = 'active')
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_grants"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_credit_grants"(uuid, boolean) to authenticated, service_role;

-- Tenant's credit history, newest first: grants, consumption, adjustments,
-- expiries and revocations, max_rows at a time (default 50, at most 500),
-- before a time for the next page. Needs credits.read.
create or replace function "better_supabase"."list_credit_transactions"(tenant uuid, max_rows integer default 50, before timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_transactions.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'uncovered', x."uncovered"::text, 'grantId', x."grant_id", 'meter', x."meter", 'quantity', x."quantity"::text,
      'slices', x."slices", 'balanceAfter', x."balance_after"::text, 'reason', x."reason", 'actorId', x."actor_id",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."credit_transactions" y
      where y."tenant_id" = list_credit_transactions.tenant
        and (list_credit_transactions.before is null or y."created_at" < list_credit_transactions.before)
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_credit_transactions.max_rows, 50), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_transactions"(uuid, integer, timestamptz) from public, anon;
grant execute on function "better_supabase"."list_credit_transactions"(uuid, integer, timestamptz) to authenticated, service_role;

-- Sets the balance under which tenant's credit managers are notified; null
-- goes back to the module's lowBalance option. Needs credits.manage.
create or replace function "better_supabase"."set_credit_threshold"(tenant uuid, threshold numeric, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_credit_threshold.tenant, 'credits.manage'), false)) then
    raise exception 'not allowed to manage credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_threshold.threshold < 0 then
    raise exception 'threshold must be zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_accounts" x where x."tenant_id" = set_credit_threshold.tenant for update;
  if set_credit_threshold.expected_version is not null and found and v_seen is distinct from set_credit_threshold.expected_version then
    raise exception 'the credit account changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_accounts" as x ("tenant_id", "low_threshold") values (set_credit_threshold.tenant, set_credit_threshold.threshold)
  on conflict ("tenant_id") do update set "low_threshold" = excluded."low_threshold", "low_notified_at" = null, "updated_at" = now()
  returning * into v_account;
  perform "better_supabase".emit_event('credit_account.updated', jsonb_build_object('organizationId', set_credit_threshold.tenant, 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = set_credit_threshold.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'threshold', v_account."low_threshold"::text), 'credit-accounts/' || set_credit_threshold.tenant::text, (set_credit_threshold.tenant)::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_account.updated',
    category => 'configuration',
    target_type => 'credit_account',
    record_id => set_credit_threshold.tenant::text,
    summary => 'changed the low-balance threshold',
    tenant => (set_credit_threshold.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', set_credit_threshold.tenant, 'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = set_credit_threshold.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text, 'threshold', v_account."low_threshold"::text)
  );
  perform "better_supabase"."credit_low_check"(set_credit_threshold.tenant);
  return jsonb_build_object('organizationId', set_credit_threshold.tenant, 'threshold', coalesce(v_account."low_threshold", 0)::text,
    'balance', "better_supabase"."credit_available"(set_credit_threshold.tenant)::text, 'updatedAt', v_account."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_credit_threshold"(uuid, numeric, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_threshold"(uuid, numeric, timestamptz) to authenticated, service_role;


-- Sets what one use of meter costs: credits per "per" units (default 1),
-- with an optional unit and label for price lists. A meter outside the
-- usage meter catalog is refused when the catalog lists any. expected_version
-- is the rate's updatedAt as the caller read it: a rate changed since is
-- refused with STALE_WRITE. Service role or platform staff with credits.grant.
create or replace function "better_supabase"."set_credit_rate"(meter text, credits numeric, per numeric default 1, unit text default null, label text default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_new boolean;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_rate.credits is null or set_credit_rate.credits < 0 or coalesce(set_credit_rate.per, 1) <= 0 then
    raise exception 'credits must be zero or more and per above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if "better_supabase"."usage_meters"() <> '{}'::jsonb and not ("better_supabase"."usage_meters"() ? set_credit_rate.meter) then
    raise exception 'the meter is not in the usage meter catalog' using errcode = '22023', hint = 'CREDITS_METER_UNKNOWN';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_rates" x where x."meter" = set_credit_rate.meter for update;
  v_new := not found;
  if set_credit_rate.expected_version is not null and not v_new and v_seen is distinct from set_credit_rate.expected_version then
    raise exception 'the credit rate changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_rates" as x ("meter", "credits", "per", "unit", "label")
  values (set_credit_rate.meter, set_credit_rate.credits, coalesce(set_credit_rate.per, 1), set_credit_rate.unit, set_credit_rate.label)
  on conflict ("meter") do update set "credits" = excluded."credits", "per" = excluded."per",
    "unit" = excluded."unit", "label" = excluded."label", "updated_at" = now()
  returning * into v_rate;
  if v_new then
    perform "better_supabase".emit_event('credit_rate.created', jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit"), 'credit-rates/' || v_rate."meter", null, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_rate.created',
    category => 'configuration',
    target_type => 'credit_rate',
    record_id => v_rate."meter",
    summary => 'set a credit rate',
    metadata => jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit")
  );
  else
    perform "better_supabase".emit_event('credit_rate.updated', jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit"), 'credit-rates/' || v_rate."meter", null, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_rate.updated',
    category => 'configuration',
    target_type => 'credit_rate',
    record_id => v_rate."meter",
    summary => 'changed a credit rate',
    metadata => jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit")
  );
  end if;
  return jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text,
      'unit', coalesce(v_rate."unit", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'unit'),
      'label', coalesce(v_rate."label", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'label'), 'updatedAt', v_rate."updated_at");
exception
  when check_violation then
    raise exception 'a meter is lowercase letters, digits and . _ : -, and a unit or label is short text' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) to authenticated, service_role;

-- Removes meter from the rate card: its usage costs nothing from then on.
-- Service role or platform staff with credits.grant.
create or replace function "better_supabase"."delete_credit_rate"(meter text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_rates" x where x."meter" = delete_credit_rate.meter returning * into v_rate;
  if v_rate."meter" is null then
    return false;
  end if;
  perform "better_supabase".emit_event('credit_rate.deleted', jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit"), 'credit-rates/' || v_rate."meter", null, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_rate.deleted',
    category => 'configuration',
    target_type => 'credit_rate',
    record_id => v_rate."meter",
    summary => 'removed a credit rate',
    metadata => jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text, 'unit', v_rate."unit")
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_credit_rate"(text) from public, anon;
grant execute on function "better_supabase"."delete_credit_rate"(text) to authenticated, service_role;

-- The rate card, by meter, with each meter's unit and label. Every signed-in
-- user may read it.
create or replace function "better_supabase"."list_credit_rates"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('meter', x."meter", 'credits', x."credits"::text, 'per', x."per"::text,
      'unit', coalesce(x."unit", "better_supabase"."usage_meters"() -> x."meter" ->> 'unit'),
      'label', coalesce(x."label", "better_supabase"."usage_meters"() -> x."meter" ->> 'label'), 'updatedAt', x."updated_at") order by x."meter"), '[]'::jsonb) from "better_supabase"."credit_rates" x
$$;
revoke execute on function "better_supabase"."list_credit_rates"() from public, anon;
grant execute on function "better_supabase"."list_credit_rates"() to authenticated, service_role;

-- Sets the credits plan grants each period (day, week, month, year or
-- billing, the subscription's period), or with tenant set, that tenant's own
-- allowance (plan names it). A change applies from the next period.
-- expected_version is the allowance's updatedAt as the caller read it: one
-- changed since is refused with STALE_WRITE. Service role or platform staff
-- with credits.grant.
create or replace function "better_supabase"."set_credit_allowance"(tenant uuid, plan text, amount numeric, period text default 'billing', expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
  v_new boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_allowance.amount is null or set_credit_allowance.amount <= 0
    or coalesce(set_credit_allowance.period, 'billing') not in ('day', 'week', 'month', 'year', 'billing') then
    raise exception 'an allowance needs an amount above zero and a period of day, week, month, year or billing' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select * into v_row from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = set_credit_allowance.tenant or (x."tenant_id" is null and set_credit_allowance.tenant is null))
      and x."plan" = set_credit_allowance.plan
    for update;
  v_new := not found;
  if set_credit_allowance.expected_version is not null and not v_new
    and v_row."updated_at" is distinct from set_credit_allowance.expected_version then
    raise exception 'the credit allowance changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_new then
    insert into "better_supabase"."credit_allowances" ("tenant_id", "plan", "amount", "period")
    values (set_credit_allowance.tenant, set_credit_allowance.plan, set_credit_allowance.amount, coalesce(set_credit_allowance.period, 'billing'))
    returning * into v_row;
    perform "better_supabase".emit_event('credit_allowance.created', jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period"), 'credit-allowances/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_allowance.created',
    category => 'configuration',
    target_type => 'credit_allowance',
    record_id => v_row."id"::text,
    summary => 'set a credit allowance',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period")
  );
  else
    update "better_supabase"."credit_allowances" x set "amount" = set_credit_allowance.amount, "period" = coalesce(set_credit_allowance.period, 'billing'),
      "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
    perform "better_supabase".emit_event('credit_allowance.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period"), 'credit-allowances/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_allowance.updated',
    category => 'configuration',
    target_type => 'credit_allowance',
    record_id => v_row."id"::text,
    summary => 'changed a credit allowance',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text,
      'period', v_row."period", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when check_violation then
    raise exception 'a plan is 1 to 100 characters' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) to authenticated, service_role;

-- Removes an allowance; grants already made stay until they expire. Service
-- role or platform staff with credits.grant.
create or replace function "better_supabase"."delete_credit_allowance"(tenant uuid, plan text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = delete_credit_allowance.tenant or (x."tenant_id" is null and delete_credit_allowance.tenant is null))
      and x."plan" = delete_credit_allowance.plan
    returning * into v_row;
  if v_row."id" is null then
    return false;
  end if;
  perform "better_supabase".emit_event('credit_allowance.deleted', jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period"), 'credit-allowances/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/credits');
  perform better_supabase.audit_event(
    event_type => 'credit_allowance.deleted',
    category => 'configuration',
    target_type => 'credit_allowance',
    record_id => v_row."id"::text,
    summary => 'removed a credit allowance',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text, 'period', v_row."period")
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_credit_allowance"(uuid, text) from public, anon;
grant execute on function "better_supabase"."delete_credit_allowance"(uuid, text) to authenticated, service_role;

-- The allowances: every plan's and every tenant's, or with tenant set, the
-- plans' and that tenant's own. Service role or platform staff with
-- credits.grant.
create or replace function "better_supabase"."list_credit_allowances"(tenant uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff read credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'plan', x."plan", 'amount', x."amount"::text,
      'period', x."period", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."tenant_id" nulls first, x."plan")
    from "better_supabase"."credit_allowances" x
    where list_credit_allowances.tenant is null or x."tenant_id" is null or x."tenant_id" = list_credit_allowances.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_allowances"(uuid) from public, anon;
grant execute on function "better_supabase"."list_credit_allowances"(uuid) to authenticated, service_role;

-- Pays for usage in credits: an increase of a usage counter on a meter with
-- a rate debits what it costs, rounded up, from the tenant's grants.
create or replace function "better_supabase"."credit_usage_consume"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_delta numeric;
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_cost numeric;
begin
  v_delta := new."value" - case when tg_op = 'UPDATE' then old."value" else 0 end;
  if v_delta <= 0 then
    return null;
  end if;
  select * into v_rate from "better_supabase"."credit_rates" x where x."meter" = new."meter";
  if not found then
    return null;
  end if;
  v_cost := round(ceil(v_delta * v_rate."credits" / v_rate."per" * 100) / 100, 2);
  if v_cost <= 0 then
    return null;
  end if;
  perform "better_supabase"."credit_lock"(new."tenant_id");
  perform "better_supabase"."credit_sync"(new."tenant_id");
  perform "better_supabase"."credit_debit"(new."tenant_id", v_cost, new."meter", v_delta, 'consume', null, null, true);
  return null;
end;
$$;
revoke execute on function "better_supabase"."credit_usage_consume"() from public, anon, authenticated;
-- No column list: a trigger on a column blocks the usage block from changing that column's type.
-- The function returns early when the value did not grow.

create trigger "bsb_credit_usage_consume" after insert or update on "better_supabase"."usage_counters"
  for each row execute function "better_supabase"."credit_usage_consume"();

-- The credit_grant status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_credit_grant_status"()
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
  v_move := (case v_from || '>' || v_to when 'active>exhausted' then 'exhaust' when 'active>expired' then 'expire' when 'active>revoked' then 'revoke' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the credit grant can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_credit_grant_status"() from public, anon, authenticated;
create trigger "bsb_credit_grant_status_guard" after update on "better_supabase"."credit_grants"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_credit_grant_status"();
-- Records each credit_grant status change. An import records none.
create or replace function "better_supabase"."record_credit_grant_status"()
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
  perform "better_supabase".emit_event('credit_grant.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'credit_grant', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'active>exhausted' then 'exhaust' when 'active>expired' then 'expire' when 'active>revoked' then 'revoke' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'credit-grants/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/credits');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'credit_grant', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;
revoke execute on function "better_supabase"."record_credit_grant_status"() from public, anon, authenticated;
create trigger "bsb_credit_grant_status_record" after update on "better_supabase"."credit_grants"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."record_credit_grant_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."credit_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."credit_grants" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_grants" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_grants" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_grants" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."credit_transactions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_transactions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_transactions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_transactions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."credit_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."credit_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."credit_allowances"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What credits declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_credits"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"credits","level":4,"operations":{"read":"credits.read","manage":"credits.manage","grant":"credits.grant"},"tables":[
  {"name":"better_supabase.credit_accounts","table":"\"better_supabase\".\"credit_accounts\"","tenant":"tenant_id"},
  {"name":"better_supabase.credit_grants","table":"\"better_supabase\".\"credit_grants\"","tenant":"tenant_id"},
  {"name":"better_supabase.credit_transactions","table":"\"better_supabase\".\"credit_transactions\"","tenant":"tenant_id"},
  {"name":"better_supabase.credit_allowances","table":"\"better_supabase\".\"credit_allowances\"","tenant":"tenant_id"}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_credits"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_credits"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.credit_grants deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"credit_grant","event_prefix":"credit_grant"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.credit_accounts deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"credit_account","event_prefix":"credit_account"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.credit_transactions deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"credit_transaction","event_prefix":"credit_transaction"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.credit_rates deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"credit_rate","event_prefix":"credit_rate"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.credit_allowances deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"credit_allowance","event_prefix":"credit_allowance"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block-data credits
-- @bsb-hash sha256:b011fc86bc90099f21db6bd8afa3987cc97945e971640b2440ad890306c213ab
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('credits', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block credits@1 managed
-- @bsb-hash sha256:de7a66e48812bc64e6c174419960856e38f78e96c0c3757c0384898d13322961
-- A credit balance per tenant: plan allowances that reset each period, top-up packs with or without an expiry and manual adjustments, spent expiring first by usage on metered actions at a rate card's price, with estimates before an action, a balance broken down by grant and meter, a history, low-balance notices and quota_exceeded when the balance is short.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Credits per tenant: grants from a plan allowance, top-up packs and manual
-- adjustments, spent expiring first by usage recorded on metered actions at
-- the rate card's price, with estimates, a balance and low-balance notices.

-- One row per tenant that has used credits: the low-balance threshold and
-- when the last low-balance notice went out. Debits lock this row, so two
-- calls cannot both spend the last credits.
create table "app_private"."credit_accounts" (
  "tenant_id" uuid primary key,
  "low_threshold" numeric constraint bsb_credit_accounts_low_threshold_check check ("low_threshold" is null or "low_threshold" >= 0),
  "low_notified_at" timestamptz,
  "updated_at" timestamptz not null default now()
);
alter table "app_private"."credit_accounts" enable row level security;
revoke all on "app_private"."credit_accounts" from public, anon, authenticated;
grant select on "app_private"."credit_accounts" to authenticated;
grant all on "app_private"."credit_accounts" to service_role;
create policy bsb_credit_accounts_read on "app_private"."credit_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- Credits a tenant holds: a plan's allowance for one period, a top-up pack
-- or a manual adjustment. The balance is the remaining of the active grants
-- that have not expired; debits take the grant that expires first.
create table "app_private"."credit_grants" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_credit_grants_kind_check check ("kind" in ('allowance', 'top_up', 'adjustment')),
  "amount" numeric not null constraint bsb_credit_grants_amount_check check ("amount" > 0),
  "remaining" numeric not null constraint bsb_credit_grants_remaining_check check ("remaining" >= 0),
  "expires_at" timestamptz,
  "period_starts_at" timestamptz,
  "status" text not null default 'active' constraint bsb_credit_grants_status_check check ("status" in ('active', 'exhausted', 'expired', 'revoked')),
  "reason" text constraint bsb_credit_grants_reason_check check ("reason" is null or length("reason") <= 2000),
  "reference_type" text constraint bsb_credit_grants_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_credit_grants_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "request_key" text constraint bsb_credit_grants_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_credit_grants_check check ("remaining" <= "amount"),
  constraint bsb_credit_grants_check1 check (("kind" = 'allowance') = ("period_starts_at" is not null)),
  constraint bsb_credit_grants_check2 check ("kind" <> 'adjustment' or "reason" is not null)
);
create index "credit_grants_spend_idx" on "app_private"."credit_grants" ("tenant_id", "expires_at") where "status" = 'active';
create index "credit_grants_tenant_idx" on "app_private"."credit_grants" ("tenant_id", "created_at" desc);
create index "credit_grants_expiry_idx" on "app_private"."credit_grants" ("expires_at") where "status" = 'active' and "expires_at" is not null;
create unique index "credit_grants_period_key" on "app_private"."credit_grants" ("tenant_id", "period_starts_at") where "kind" = 'allowance';
create unique index "credit_grants_request_key" on "app_private"."credit_grants" ("tenant_id", "request_key") where "request_key" is not null;
alter table "app_private"."credit_grants" enable row level security;
revoke all on "app_private"."credit_grants" from public, anon, authenticated;
grant select on "app_private"."credit_grants" to authenticated;
grant all on "app_private"."credit_grants" to service_role;
create policy bsb_credit_grants_read on "app_private"."credit_grants"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The append-only history of a tenant's credits. amount is signed: a grant
-- adds, a consume, adjust, expire or revoke takes away. A debit that spans
-- several grants is one row, with the grants it took from in slices.
create table "app_private"."credit_transactions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_credit_transactions_kind_check check ("kind" in ('grant', 'consume', 'adjust', 'expire', 'revoke')),
  "amount" numeric not null,
  "uncovered" numeric not null default 0 constraint bsb_credit_transactions_uncovered_check check ("uncovered" >= 0),
  "grant_id" uuid references "app_private"."credit_grants" ("id") on delete cascade,
  "meter" text,
  "quantity" numeric,
  "slices" jsonb not null default '[]'::jsonb,
  "balance_after" numeric not null default 0,
  "reason" text constraint bsb_credit_transactions_reason_check check ("reason" is null or length("reason") <= 2000),
  "request_key" text constraint bsb_credit_transactions_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "actor_id" uuid,
  "created_at" timestamptz not null default clock_timestamp()
);
create index "credit_transactions_tenant_idx" on "app_private"."credit_transactions" ("tenant_id", "created_at" desc);
create index "credit_transactions_grant_idx" on "app_private"."credit_transactions" ("grant_id") where "grant_id" is not null;
create unique index "credit_transactions_request_key" on "app_private"."credit_transactions" ("tenant_id", "request_key") where "request_key" is not null;
alter table "app_private"."credit_transactions" enable row level security;
revoke all on "app_private"."credit_transactions" from public, anon, authenticated;
grant select on "app_private"."credit_transactions" to authenticated;
grant all on "app_private"."credit_transactions" to service_role;
create policy bsb_credit_transactions_read on "app_private"."credit_transactions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The rate card: what one use of a usage meter costs. credits are charged
-- per "per" units, so 1 credit per 1000 tokens is credits 1, per 1000.
-- Every signed-in user may read it, so an app can show prices up front.
create table "app_private"."credit_rates" (
  "meter" text primary key constraint bsb_credit_rates_meter_check check ("meter" ~ '^[a-z][a-z0-9_.:-]{0,99}$'),
  "credits" numeric not null constraint bsb_credit_rates_credits_check check ("credits" >= 0),
  "per" numeric not null default 1 constraint bsb_credit_rates_per_check check ("per" > 0),
  "unit" text constraint bsb_credit_rates_unit_check check ("unit" is null or length("unit") <= 40),
  "label" text constraint bsb_credit_rates_label_check check ("label" is null or length("label") <= 200),
  "updated_at" timestamptz not null default now()
);
alter table "app_private"."credit_rates" enable row level security;
revoke all on "app_private"."credit_rates" from public, anon, authenticated;
grant select on "app_private"."credit_rates" to authenticated;
grant all on "app_private"."credit_rates" to service_role;
create policy bsb_credit_rates_read on "app_private"."credit_rates"
  for select to authenticated
  using (true);

-- The credits each plan grants per period, or one tenant's own allowance.
-- plan '*' applies to every tenant; a tenant's row wins over its plans.
create table "app_private"."credit_allowances" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "plan" text not null constraint bsb_credit_allowances_plan_check check (length("plan") >= 1 and length("plan") <= 100),
  "amount" numeric not null constraint bsb_credit_allowances_amount_check check ("amount" > 0),
  "period" text not null default 'billing' constraint bsb_credit_allowances_period_check check ("period" in ('day', 'week', 'month', 'year', 'billing')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("tenant_id", "plan")
);
create index "credit_allowances_tenant_idx" on "app_private"."credit_allowances" ("tenant_id");
alter table "app_private"."credit_allowances" enable row level security;
revoke all on "app_private"."credit_allowances" from public, anon, authenticated;
grant all on "app_private"."credit_allowances" to service_role;

-- The tenant's account row, created on first use and locked for the rest of
-- the transaction, so debits on one tenant run one at a time. Internal.
create or replace function "app_private"."credit_lock"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into "app_private"."credit_accounts" ("tenant_id") values (credit_lock.tenant) on conflict do nothing;
  perform 1 from "app_private"."credit_accounts" x where x."tenant_id" = credit_lock.tenant for update;
end;
$$;
revoke execute on function "app_private"."credit_lock"(uuid) from public, anon, authenticated;

-- The allowance that applies to tenant: its own row, else the largest of its
-- plans' rows (plan '*' for every tenant). No row without an allowance.
create or replace function "app_private"."credit_allowance_for"(tenant uuid)
returns table (amount numeric, period text)
language sql
stable
security definer
set search_path = ''
as $$
  select x."amount", x."period" from "app_private"."credit_allowances" x
  where x."tenant_id" = credit_allowance_for.tenant
     or (x."tenant_id" is null and (x."plan" = '*'))
  order by (x."tenant_id" is not null) desc, x."amount" desc
  limit 1
$$;
revoke execute on function "app_private"."credit_allowance_for"(uuid) from public, anon, authenticated;

-- The allowance of the current period that no grant holds yet: amount and
-- window. Reads show it as part of the balance before the first debit of the
-- period writes its grant. Internal.
create or replace function "app_private"."credit_pending_allowance"(tenant uuid)
returns table (amount numeric, starts_at timestamptz, ends_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select al.amount, win.starts_at, win.ends_at
  from "app_private"."credit_allowance_for"(credit_pending_allowance.tenant) al,
    lateral "better_supabase"."usage_window"(credit_pending_allowance.tenant, al.period) win
  where not exists (
    select 1 from "app_private"."credit_grants" x
    where x."tenant_id" = credit_pending_allowance.tenant and x."kind" = 'allowance' and x."period_starts_at" = win.starts_at
  )
$$;
revoke execute on function "app_private"."credit_pending_allowance"(uuid) from public, anon, authenticated;

-- What tenant can spend now, the pending allowance included. Internal.
create or replace function "app_private"."credit_available"(tenant uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select (select coalesce(sum(b."remaining"), 0) from "app_private"."credit_grants" b where b."tenant_id" = credit_available.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))
    + coalesce((select p.amount from "app_private"."credit_pending_allowance"(credit_available.tenant) p), 0)
$$;
revoke execute on function "app_private"."credit_available"(uuid) from public, anon, authenticated;

-- Writes a grant with its transaction, ledger posting and event, and clears a
-- low-balance notice once the balance is back over the threshold. Internal.
create or replace function "app_private"."credit_grant_add"(
  tenant uuid,
  kind text,
  amount numeric,
  expires_at timestamptz,
  period_start timestamptz,
  reason text,
  reference_type text,
  reference_id text,
  request_key text,
  fields jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "app_private"."credit_grants"%rowtype;
  v_tx uuid;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_grant_create"(uuid, text, numeric)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::numeric)', v_hook::oid::regproc)
        using credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount;
    end if;
  end;
  insert into "app_private"."credit_grants" ("tenant_id", "kind", "amount", "remaining", "expires_at", "period_starts_at", "reason",
    "reference_type", "reference_id", "request_key", "created_by")
  values (credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount, credit_grant_add.amount, credit_grant_add.expires_at,
    credit_grant_add.period_start, credit_grant_add.reason, credit_grant_add.reference_type, credit_grant_add.reference_id,
    credit_grant_add.request_key, auth.uid())
  returning * into v_grant;
  insert into "app_private"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
  values (credit_grant_add.tenant, 'grant', credit_grant_add.amount, v_grant."id", (select coalesce(sum(b."remaining"), 0) from "app_private"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_add.reason, auth.uid())
  returning "id" into v_tx;
  null;
  null;
  update "app_private"."credit_accounts" x set "low_notified_at" = null, "updated_at" = now()
    where x."tenant_id" = credit_grant_add.tenant and x."low_notified_at" is not null
      and (select coalesce(sum(b."remaining"), 0) from "app_private"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) >= coalesce(x."low_threshold", 0);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_grant_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_grant."id";
    end if;
  end;
  return v_grant."id";
end;
$$;
revoke execute on function "app_private"."credit_grant_add"(uuid, text, numeric, timestamptz, timestamptz, text, text, text, text, jsonb) from public, anon, authenticated;

-- Ends an active grant as expired or revoked: what is left of it leaves the
-- balance with an expire or revoke transaction. Internal.
create or replace function "app_private"."credit_grant_close"(grant_id uuid, status text, reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "app_private"."credit_grants"%rowtype;
  v_left numeric;
  v_tx uuid;
begin
  select * into v_grant from "app_private"."credit_grants" x where x."id" = credit_grant_close.grant_id for update;
  if not found or v_grant."status" <> 'active' then
    return;
  end if;
  v_left := v_grant."remaining";
  update "app_private"."credit_grants" x set "remaining" = 0, "status" = credit_grant_close.status
    where x."id" = v_grant."id"
    returning * into v_grant;
  if v_left > 0 then
    insert into "app_private"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
    values (v_grant."tenant_id", case when credit_grant_close.status = 'expired' then 'expire' else 'revoke' end, -v_left, v_grant."id",
      (select coalesce(sum(b."remaining"), 0) from "app_private"."credit_grants" b where b."tenant_id" = v_grant."tenant_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_close.reason, auth.uid())
    returning "id" into v_tx;
    null;
  end if;
  if credit_grant_close.status = 'expired' then
    null;
  else
    null;
  end if;
end;
$$;
revoke execute on function "app_private"."credit_grant_close"(uuid, text, text) from public, anon, authenticated;

-- Brings tenant's grants up to date under its lock: expires grants past
-- their date and writes the allowance grant of the current period. Internal.
create or replace function "app_private"."credit_sync"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_grant uuid;
  v_pending record;
begin
  for v_grant in
    select x."id" from "app_private"."credit_grants" x
    where x."tenant_id" = credit_sync.tenant and x."status" = 'active' and x."expires_at" <= now()
    order by x."expires_at"
  loop
    perform "app_private"."credit_grant_close"(v_grant, 'expired', null);
  end loop;
  select * into v_pending from "app_private"."credit_pending_allowance"(credit_sync.tenant);
  if found and v_pending.amount > 0 and v_pending.ends_at > now() then
    perform "app_private"."credit_grant_add"(credit_sync.tenant, 'allowance', v_pending.amount, v_pending.ends_at, v_pending.starts_at,
      null, null, null, null, null);
  end if;
end;
$$;
revoke execute on function "app_private"."credit_sync"(uuid) from public, anon, authenticated;

-- Notifies the tenant's credit managers once when the balance falls under
-- the threshold; a grant that lifts it back over clears the notice. Internal.
create or replace function "app_private"."credit_low_check"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account "app_private"."credit_accounts"%rowtype;
  v_balance numeric;
  v_threshold numeric;
  v_now timestamptz := now();
  v_claims text;
begin
  select * into v_account from "app_private"."credit_accounts" x where x."tenant_id" = credit_low_check.tenant;
  v_threshold := coalesce(v_account."low_threshold", 0);
  v_balance := (select coalesce(sum(b."remaining"), 0) from "app_private"."credit_grants" b where b."tenant_id" = credit_low_check.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if v_threshold <= 0 or v_balance >= v_threshold or v_account."low_notified_at" is not null then
    return;
  end if;
  update "app_private"."credit_accounts" x set "low_notified_at" = v_now where x."tenant_id" = credit_low_check.tenant
    returning * into v_account;
  null;
  null;
end;
$$;
revoke execute on function "app_private"."credit_low_check"(uuid) from public, anon, authenticated;

-- Takes amount from tenant's grants, the one that expires first first, as
-- one transaction. The caller holds the lock and has synced. With enforce, a
-- balance short of amount raises quota_exceeded (SQLSTATE BSQ29) and takes
-- nothing; without, the rest is kept as uncovered. Internal.
create or replace function "app_private"."credit_debit"(
  tenant uuid,
  amount numeric,
  meter text,
  quantity numeric,
  kind text,
  reason text,
  request_key text,
  enforce boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_need numeric := credit_debit.amount;
  v_take numeric;
  v_avail numeric;
  v_slices jsonb := '[]'::jsonb;
  v_grant "app_private"."credit_grants"%rowtype;
  v_tx "app_private"."credit_transactions"%rowtype;
  v_reset timestamptz;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_account_consume"(uuid, numeric, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::numeric, $3::text)', v_hook::oid::regproc)
        using credit_debit.tenant, credit_debit.amount, credit_debit.meter;
    end if;
  end;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "app_private"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if credit_debit.enforce and v_avail < credit_debit.amount then
    select p.ends_at into v_reset from "app_private"."credit_allowance_for"(credit_debit.tenant) al,
      lateral "better_supabase"."usage_window"(credit_debit.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', credit_debit.amount, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', coalesce(credit_debit.meter, 'credits'),
        'limit', v_avail,
        'required', credit_debit.amount,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  for v_grant in
    select * from "app_private"."credit_grants" x
    where x."tenant_id" = credit_debit.tenant and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" asc nulls last, x."created_at", x."id"
    for update
  loop
    exit when v_need <= 0;
    v_take := least(v_need, v_grant."remaining");
    update "app_private"."credit_grants" x set "remaining" = x."remaining" - v_take,
        "status" = case when x."remaining" - v_take = 0 then 'exhausted' else x."status" end
      where x."id" = v_grant."id";
    v_slices := v_slices || jsonb_build_object('grantId', v_grant."id", 'amount', v_take::text);
    v_need := v_need - v_take;
  end loop;
  insert into "app_private"."credit_transactions" ("tenant_id", "kind", "amount", "uncovered", "meter", "quantity", "slices",
    "balance_after", "reason", "request_key", "actor_id")
  values (credit_debit.tenant, credit_debit.kind, -(credit_debit.amount - v_need), v_need, credit_debit.meter, credit_debit.quantity, v_slices,
    (select coalesce(sum(b."remaining"), 0) from "app_private"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_debit.reason, credit_debit.request_key, auth.uid())
  returning * into v_tx;
  null;
  null;
  perform "app_private"."credit_low_check"(credit_debit.tenant);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_account_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_tx."id";
    end if;
  end;
  return jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at");
end;
$$;
revoke execute on function "app_private"."credit_debit"(uuid, numeric, text, numeric, text, text, text, boolean) from public, anon, authenticated;

-- Prices actions ([{ meter, quantity }]) at the rate card: one line per
-- action, rounded up to the module's precision, and the total. A meter
-- without a rate costs nothing and has priced false. Internal.
create or replace function "app_private"."credit_price"(actions jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with line as (
    select e.n, e.value ->> 'meter' as action_meter, coalesce((e.value ->> 'quantity')::numeric, 1) as action_quantity,
      x."meter" as rate_meter, x."credits" as rate_credits, x."per" as rate_per, x."unit" as rate_unit, x."label" as rate_label
    from jsonb_array_elements(credit_price.actions) with ordinality as e(value, n)
    left join "app_private"."credit_rates" x on x."meter" = e.value ->> 'meter'
  ),
  priced as (
    select line.*, case when line.rate_meter is null then 0 else round(ceil((line.action_quantity * line.rate_credits / line.rate_per) * 100) / 100, 2) end as cost
    from line
  )
  select jsonb_build_object(
    'lines', coalesce(jsonb_agg(jsonb_build_object(
      'meter', p.action_meter, 'quantity', p.action_quantity::text,
      'unit', coalesce(p.rate_unit, "better_supabase"."usage_meters"() -> p.action_meter ->> 'unit'),
      'label', coalesce(p.rate_label, "better_supabase"."usage_meters"() -> p.action_meter ->> 'label'),
      'rate', p.rate_credits::text, 'per', p.rate_per::text, 'credits', p.cost::text, 'priced', p.rate_meter is not null
    ) order by p.n), '[]'::jsonb),
    'total', coalesce(sum(p.cost), 0)::text)
  from priced p
$$;
revoke execute on function "app_private"."credit_price"(jsonb) from public, anon, authenticated;

-- The balance of tenant: what can be spent now, the grants that hold it
-- (with the current period's allowance before its first use), the threshold,
-- and what each meter used in the current period. The period is the
-- allowance's, or the month without one. Needs credits.read.
create or replace function "app_private"."credit_balance"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_account "app_private"."credit_accounts"%rowtype;
  v_allowance record;
  v_window record;
  v_pending record;
  v_balance numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', credit_balance.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_account from "app_private"."credit_accounts" x where x."tenant_id" = credit_balance.tenant;
  select * into v_allowance from "app_private"."credit_allowance_for"(credit_balance.tenant);
  select * into v_window from "better_supabase"."usage_window"(credit_balance.tenant, coalesce(v_allowance.period, 'month'));
  select * into v_pending from "app_private"."credit_pending_allowance"(credit_balance.tenant);
  v_balance := "app_private"."credit_available"(credit_balance.tenant);
  return jsonb_build_object(
    'organizationId', credit_balance.tenant,
    'balance', v_balance::text,
    'threshold', coalesce(v_account."low_threshold", 0)::text,
    'low', coalesce(v_account."low_threshold", 0) > 0 and v_balance < coalesce(v_account."low_threshold", 0),
    'periodStart', v_window.starts_at,
    'periodEnd', v_window.ends_at,
    'allowance', case when v_allowance.amount is null then null else jsonb_build_object(
      'amount', v_allowance.amount::text,
      'period', v_allowance.period,
      'remaining', coalesce(v_pending.amount, (
        select sum(x."remaining") from "app_private"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'allowance' and x."period_starts_at" = v_window.starts_at
          and x."status" in ('active', 'exhausted')
      ), 0)::text) end,
    'grants', coalesce((
      select jsonb_agg(item order by sort_expires nulls last, sort_created)
      from (
        select jsonb_build_object('id', x."id", 'kind', x."kind", 'amount', x."amount"::text, 'remaining', x."remaining"::text,
            'expiresAt', x."expires_at", 'reason', x."reason", 'createdAt', x."created_at") as item,
          x."expires_at" as sort_expires, x."created_at" as sort_created
        from "app_private"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."status" = 'active' and x."remaining" > 0
          and (x."expires_at" is null or x."expires_at" > now())
        union all
        select jsonb_build_object('id', null, 'kind', 'allowance', 'amount', v_pending.amount::text, 'remaining', v_pending.amount::text,
            'expiresAt', v_pending.ends_at, 'reason', null, 'createdAt', v_pending.starts_at), v_pending.ends_at, v_pending.starts_at
        where v_pending.amount is not null
      ) held
    ), '[]'::jsonb),
    'meters', coalesce((
      select jsonb_agg(jsonb_build_object('meter', u.meter, 'quantity', u.quantity::text, 'credits', u.credits::text,
          'unit', coalesce(rc."unit", "better_supabase"."usage_meters"() -> u.meter ->> 'unit'),
          'label', coalesce(rc."label", "better_supabase"."usage_meters"() -> u.meter ->> 'label')) order by u.credits desc, u.meter)
      from (
        select x."meter" as meter, sum(x."quantity") as quantity, -sum(x."amount") as credits
        from "app_private"."credit_transactions" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'consume' and x."created_at" >= v_window.starts_at
        group by x."meter"
      ) u
      left join "app_private"."credit_rates" rc on rc."meter" = u.meter
    ), '[]'::jsonb),
    'used', coalesce((
      select -sum(x."amount") from "app_private"."credit_transactions" x
      where x."tenant_id" = credit_balance.tenant and x."kind" in ('consume', 'adjust') and x."created_at" >= v_window.starts_at
    ), 0)::text
  );
end;
$$;
revoke execute on function "app_private"."credit_balance"(uuid) from public, anon;
grant execute on function "app_private"."credit_balance"(uuid) to authenticated, service_role;

-- Prices actions ([{ meter, quantity }]) before running them: the lines and
-- total, the balance, what it would be after, and status: ok, low (after
-- falls under the low-balance threshold) or insufficient (more than the
-- balance). Needs credits.read.
create or replace function "app_private"."estimate_credits"(tenant uuid, actions jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_price jsonb;
  v_total numeric;
  v_balance numeric;
  v_threshold numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', estimate_credits.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  v_price := "app_private"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_balance := "app_private"."credit_available"(estimate_credits.tenant);
  select x."low_threshold" into v_threshold from "app_private"."credit_accounts" x where x."tenant_id" = estimate_credits.tenant;
  v_threshold := coalesce(v_threshold, 0);
  return v_price || jsonb_build_object(
    'balance', v_balance::text,
    'after', greatest(v_balance - v_total, 0)::text,
    'shortfall', greatest(v_total - v_balance, 0)::text,
    'threshold', v_threshold::text,
    'status', case when v_total > v_balance then 'insufficient'
      when v_threshold > 0 and v_balance - v_total < v_threshold then 'low' else 'ok' end
  );
end;
$$;
revoke execute on function "app_private"."estimate_credits"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."estimate_credits"(uuid, jsonb) to authenticated, service_role;

-- Records actions ([{ meter, quantity }]) on their usage meters and pays for
-- them in credits, all or none. With enforce, a balance short of the total
-- raises quota_exceeded first and records nothing. idempotency_key is per
-- call: a repeat records and charges nothing. Needs usage.record.
create or replace function "app_private"."spend_credits"(
  tenant uuid,
  actions jsonb,
  idempotency_key text default null,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_price jsonb;
  v_total numeric;
  v_avail numeric;
  v_outcome jsonb;
  v_reset timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', spend_credits.tenant, 'usage.record'), false)) then
    raise exception 'not allowed to record usage in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "app_private"."credit_lock"(spend_credits.tenant);
  perform "app_private"."credit_sync"(spend_credits.tenant);
  v_price := "app_private"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "app_private"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if true and v_total > v_avail and not (idempotency_key is not null and exists (
    select 1 from "better_supabase"."usage_events" e
    where e."tenant_id" = spend_credits.tenant
      and e."idempotency_key" = spend_credits.idempotency_key || ':' || (actions -> 0 ->> 'meter')
  )) then
    select p.ends_at into v_reset from "app_private"."credit_allowance_for"(spend_credits.tenant) al,
      lateral "better_supabase"."usage_window"(spend_credits.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', v_total, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', 'credits',
        'limit', v_avail,
        'required', v_total,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  v_outcome := "better_supabase"."record_usage_batch"(spend_credits.tenant, actions, idempotency_key, false, source, metadata, actor);
  return v_price || jsonb_build_object(
    'recorded', coalesce((v_outcome ->> 'recorded')::boolean, false),
    'balance', (select coalesce(sum(b."remaining"), 0) from "app_private"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text
  );
end;
$$;
revoke execute on function "app_private"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) from public, anon;
grant execute on function "app_private"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) to authenticated, service_role;

-- Grants credits to tenant: item { kind: top_up or adjustment, amount,
-- expiresAt, reason (required for an adjustment), referenceType,
-- referenceId, requestKey (a repeat returns the first grant) }. For the
-- service role (a payment webhook, a job) or platform staff with
-- credits.grant.
create or replace function "app_private"."grant_credits"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_kind text := coalesce(nullif(item ->> 'kind', ''), 'top_up');
  v_amount numeric := (item ->> 'amount')::numeric;
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_reason text := nullif(trim(item ->> 'reason'), '');
  v_key text := nullif(item ->> 'requestKey', '');
  v_id uuid;
  v_grant "app_private"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff grant credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if v_key is not null then
    select * into v_grant from "app_private"."credit_grants" x where x."tenant_id" = grant_credits.tenant and x."request_key" = v_key;
    if found then
      return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "app_private"."credit_available"(grant_credits.tenant)::text);
    end if;
  end if;
  if v_kind not in ('top_up', 'adjustment') then
    raise exception 'kind must be top_up or adjustment; allowances come from set_credit_allowance' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_amount is null or v_amount <= 0 then
    raise exception 'amount must be above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_kind = 'adjustment' and v_reason is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_expires is not null and v_expires <= now() then
    raise exception 'expiresAt must be in the future' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "app_private"."credit_lock"(grant_credits.tenant);
  perform "app_private"."credit_sync"(grant_credits.tenant);
  v_id := "app_private"."credit_grant_add"(grant_credits.tenant, v_kind, round(ceil((v_amount) * 100) / 100, 2), v_expires, null, v_reason,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), v_key);
  select * into v_grant from "app_private"."credit_grants" x where x."id" = v_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "app_private"."credit_available"(grant_credits.tenant)::text);
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
    raise exception 'a grant needs an amount above zero and a valid expiresAt' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "app_private"."grant_credits"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."grant_credits"(uuid, jsonb) to authenticated, service_role;

-- Corrects tenant's balance by amount with a reason: above zero grants an
-- adjustment, below zero takes credits away, expiring first, and never below
-- zero. request_key makes a repeat return the first result. Service role or
-- platform staff with credits.grant.
create or replace function "app_private"."adjust_credits"(tenant uuid, amount numeric, reason text, request_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tx "app_private"."credit_transactions"%rowtype;
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff adjust credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if nullif(trim(adjust_credits.reason), '') is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount is null or adjust_credits.amount = 0 then
    raise exception 'amount must not be zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount > 0 then
    return "app_private"."grant_credits"(adjust_credits.tenant, jsonb_build_object('kind', 'adjustment', 'amount', adjust_credits.amount,
      'reason', adjust_credits.reason, 'requestKey', adjust_credits.request_key));
  end if;
  if adjust_credits.request_key is not null then
    select * into v_tx from "app_private"."credit_transactions" x where x."tenant_id" = adjust_credits.tenant and x."request_key" = adjust_credits.request_key;
    if found then
      return jsonb_build_object('transaction', jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at"), 'balance', "app_private"."credit_available"(adjust_credits.tenant)::text);
    end if;
  end if;
  perform "app_private"."credit_lock"(adjust_credits.tenant);
  perform "app_private"."credit_sync"(adjust_credits.tenant);
  v_out := "app_private"."credit_debit"(adjust_credits.tenant, round(ceil((-adjust_credits.amount) * 100) / 100, 2), null, null, 'adjust', trim(adjust_credits.reason), adjust_credits.request_key, true);
  return jsonb_build_object('transaction', v_out, 'balance', "app_private"."credit_available"(adjust_credits.tenant)::text);
end;
$$;
revoke execute on function "app_private"."adjust_credits"(uuid, numeric, text, text) from public, anon;
grant execute on function "app_private"."adjust_credits"(uuid, numeric, text, text) to authenticated, service_role;

-- Revokes a grant, such as a refunded top-up: what is left of it leaves the
-- balance. Service role or platform staff with credits.grant.
create or replace function "app_private"."revoke_credit_grant"(grant_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "app_private"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff revoke credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_grant from "app_private"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  if not found then
    raise exception 'no such credit grant' using errcode = 'P0002', hint = 'CREDITS_NOT_FOUND';
  end if;
  perform "app_private"."credit_lock"(v_grant."tenant_id");
  perform "app_private"."credit_grant_close"(v_grant."id", 'revoked', nullif(trim(revoke_credit_grant.reason), ''));
  select * into v_grant from "app_private"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "app_private"."credit_available"(v_grant."tenant_id")::text);
end;
$$;
revoke execute on function "app_private"."revoke_credit_grant"(uuid, text) from public, anon;
grant execute on function "app_private"."revoke_credit_grant"(uuid, text) to authenticated, service_role;

-- The job that expires grants past their date, up to max_rows tenants a
-- run, and returns how many grants it expired. Reads already leave expired
-- grants out; the job writes their expire transactions and events.
create or replace function "app_private"."expire_credits"(max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_count integer := 0;
  v_before integer;
begin
  for v_tenant in
    select distinct x."tenant_id" from "app_private"."credit_grants" x
    where x."status" = 'active' and x."expires_at" <= now()
    limit greatest(coalesce(max_rows, 500), 1)
  loop
    select count(*) into v_before from "app_private"."credit_grants" x
      where x."tenant_id" = v_tenant and x."status" = 'active' and x."expires_at" <= now();
    perform "app_private"."credit_lock"(v_tenant);
    perform "app_private"."credit_sync"(v_tenant);
    v_count := v_count + v_before;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "app_private"."expire_credits"(integer) from public, anon, authenticated;
grant execute on function "app_private"."expire_credits"(integer) to service_role;

-- Tenant's grants, newest first: the active ones, or all with
-- include_closed. Needs credits.read.
create or replace function "app_private"."list_credit_grants"(tenant uuid, include_closed boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_grants.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'remaining', x."remaining"::text, 'expiresAt', x."expires_at", 'periodStart', x."period_starts_at", 'status', x."status",
      'reason', x."reason", 'referenceType', x."reference_type", 'referenceId', x."reference_id", 'createdBy', x."created_by",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from "app_private"."credit_grants" x
    where x."tenant_id" = list_credit_grants.tenant
      and (coalesce(list_credit_grants.include_closed, false) or x."status" = 'active')
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_credit_grants"(uuid, boolean) from public, anon;
grant execute on function "app_private"."list_credit_grants"(uuid, boolean) to authenticated, service_role;

-- Tenant's credit history, newest first: grants, consumption, adjustments,
-- expiries and revocations, max_rows at a time (default 50, at most 500),
-- before a time for the next page. Needs credits.read.
create or replace function "app_private"."list_credit_transactions"(tenant uuid, max_rows integer default 50, before timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_transactions.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'uncovered', x."uncovered"::text, 'grantId', x."grant_id", 'meter', x."meter", 'quantity', x."quantity"::text,
      'slices', x."slices", 'balanceAfter', x."balance_after"::text, 'reason', x."reason", 'actorId', x."actor_id",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from (
      select * from "app_private"."credit_transactions" y
      where y."tenant_id" = list_credit_transactions.tenant
        and (list_credit_transactions.before is null or y."created_at" < list_credit_transactions.before)
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_credit_transactions.max_rows, 50), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_credit_transactions"(uuid, integer, timestamptz) from public, anon;
grant execute on function "app_private"."list_credit_transactions"(uuid, integer, timestamptz) to authenticated, service_role;

-- Sets the balance under which tenant's credit managers are notified; null
-- goes back to the module's lowBalance option. Needs credits.manage.
create or replace function "app_private"."set_credit_threshold"(tenant uuid, threshold numeric, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "app_private"."credit_accounts"%rowtype;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_credit_threshold.tenant, 'credits.manage'), false)) then
    raise exception 'not allowed to manage credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_threshold.threshold < 0 then
    raise exception 'threshold must be zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select x."updated_at" into v_seen from "app_private"."credit_accounts" x where x."tenant_id" = set_credit_threshold.tenant for update;
  if set_credit_threshold.expected_version is not null and found and v_seen is distinct from set_credit_threshold.expected_version then
    raise exception 'the credit account changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "app_private"."credit_accounts" as x ("tenant_id", "low_threshold") values (set_credit_threshold.tenant, set_credit_threshold.threshold)
  on conflict ("tenant_id") do update set "low_threshold" = excluded."low_threshold", "low_notified_at" = null, "updated_at" = now()
  returning * into v_account;
  null;
  perform "app_private"."credit_low_check"(set_credit_threshold.tenant);
  return jsonb_build_object('organizationId', set_credit_threshold.tenant, 'threshold', coalesce(v_account."low_threshold", 0)::text,
    'balance', "app_private"."credit_available"(set_credit_threshold.tenant)::text, 'updatedAt', v_account."updated_at");
end;
$$;
revoke execute on function "app_private"."set_credit_threshold"(uuid, numeric, timestamptz) from public, anon;
grant execute on function "app_private"."set_credit_threshold"(uuid, numeric, timestamptz) to authenticated, service_role;


-- Sets what one use of meter costs: credits per "per" units (default 1),
-- with an optional unit and label for price lists. A meter outside the
-- usage meter catalog is refused when the catalog lists any. expected_version
-- is the rate's updatedAt as the caller read it: a rate changed since is
-- refused with STALE_WRITE. Service role or platform staff with credits.grant.
create or replace function "app_private"."set_credit_rate"(meter text, credits numeric, per numeric default 1, unit text default null, label text default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "app_private"."credit_rates"%rowtype;
  v_new boolean;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_rate.credits is null or set_credit_rate.credits < 0 or coalesce(set_credit_rate.per, 1) <= 0 then
    raise exception 'credits must be zero or more and per above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if "better_supabase"."usage_meters"() <> '{}'::jsonb and not ("better_supabase"."usage_meters"() ? set_credit_rate.meter) then
    raise exception 'the meter is not in the usage meter catalog' using errcode = '22023', hint = 'CREDITS_METER_UNKNOWN';
  end if;
  select x."updated_at" into v_seen from "app_private"."credit_rates" x where x."meter" = set_credit_rate.meter for update;
  v_new := not found;
  if set_credit_rate.expected_version is not null and not v_new and v_seen is distinct from set_credit_rate.expected_version then
    raise exception 'the credit rate changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "app_private"."credit_rates" as x ("meter", "credits", "per", "unit", "label")
  values (set_credit_rate.meter, set_credit_rate.credits, coalesce(set_credit_rate.per, 1), set_credit_rate.unit, set_credit_rate.label)
  on conflict ("meter") do update set "credits" = excluded."credits", "per" = excluded."per",
    "unit" = excluded."unit", "label" = excluded."label", "updated_at" = now()
  returning * into v_rate;
  if v_new then
    null;
  else
    null;
  end if;
  return jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text,
      'unit', coalesce(v_rate."unit", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'unit'),
      'label', coalesce(v_rate."label", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'label'), 'updatedAt', v_rate."updated_at");
exception
  when check_violation then
    raise exception 'a meter is lowercase letters, digits and . _ : -, and a unit or label is short text' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "app_private"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) from public, anon;
grant execute on function "app_private"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) to authenticated, service_role;

-- Removes meter from the rate card: its usage costs nothing from then on.
-- Service role or platform staff with credits.grant.
create or replace function "app_private"."delete_credit_rate"(meter text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "app_private"."credit_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "app_private"."credit_rates" x where x."meter" = delete_credit_rate.meter returning * into v_rate;
  if v_rate."meter" is null then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."delete_credit_rate"(text) from public, anon;
grant execute on function "app_private"."delete_credit_rate"(text) to authenticated, service_role;

-- The rate card, by meter, with each meter's unit and label. Every signed-in
-- user may read it.
create or replace function "app_private"."list_credit_rates"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('meter', x."meter", 'credits', x."credits"::text, 'per', x."per"::text,
      'unit', coalesce(x."unit", "better_supabase"."usage_meters"() -> x."meter" ->> 'unit'),
      'label', coalesce(x."label", "better_supabase"."usage_meters"() -> x."meter" ->> 'label'), 'updatedAt', x."updated_at") order by x."meter"), '[]'::jsonb) from "app_private"."credit_rates" x
$$;
revoke execute on function "app_private"."list_credit_rates"() from public, anon;
grant execute on function "app_private"."list_credit_rates"() to authenticated, service_role;

-- Sets the credits plan grants each period (day, week, month, year or
-- billing, the subscription's period), or with tenant set, that tenant's own
-- allowance (plan names it). A change applies from the next period.
-- expected_version is the allowance's updatedAt as the caller read it: one
-- changed since is refused with STALE_WRITE. Service role or platform staff
-- with credits.grant.
create or replace function "app_private"."set_credit_allowance"(tenant uuid, plan text, amount numeric, period text default 'billing', expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."credit_allowances"%rowtype;
  v_new boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_allowance.amount is null or set_credit_allowance.amount <= 0
    or coalesce(set_credit_allowance.period, 'billing') not in ('day', 'week', 'month', 'year', 'billing') then
    raise exception 'an allowance needs an amount above zero and a period of day, week, month, year or billing' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select * into v_row from "app_private"."credit_allowances" x
    where (x."tenant_id" = set_credit_allowance.tenant or (x."tenant_id" is null and set_credit_allowance.tenant is null))
      and x."plan" = set_credit_allowance.plan
    for update;
  v_new := not found;
  if set_credit_allowance.expected_version is not null and not v_new
    and v_row."updated_at" is distinct from set_credit_allowance.expected_version then
    raise exception 'the credit allowance changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_new then
    insert into "app_private"."credit_allowances" ("tenant_id", "plan", "amount", "period")
    values (set_credit_allowance.tenant, set_credit_allowance.plan, set_credit_allowance.amount, coalesce(set_credit_allowance.period, 'billing'))
    returning * into v_row;
    null;
  else
    update "app_private"."credit_allowances" x set "amount" = set_credit_allowance.amount, "period" = coalesce(set_credit_allowance.period, 'billing'),
      "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text,
      'period', v_row."period", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when check_violation then
    raise exception 'a plan is 1 to 100 characters' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "app_private"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) from public, anon;
grant execute on function "app_private"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) to authenticated, service_role;

-- Removes an allowance; grants already made stay until they expire. Service
-- role or platform staff with credits.grant.
create or replace function "app_private"."delete_credit_allowance"(tenant uuid, plan text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."credit_allowances"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "app_private"."credit_allowances" x
    where (x."tenant_id" = delete_credit_allowance.tenant or (x."tenant_id" is null and delete_credit_allowance.tenant is null))
      and x."plan" = delete_credit_allowance.plan
    returning * into v_row;
  if v_row."id" is null then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."delete_credit_allowance"(uuid, text) from public, anon;
grant execute on function "app_private"."delete_credit_allowance"(uuid, text) to authenticated, service_role;

-- The allowances: every plan's and every tenant's, or with tenant set, the
-- plans' and that tenant's own. Service role or platform staff with
-- credits.grant.
create or replace function "app_private"."list_credit_allowances"(tenant uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff read credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'plan', x."plan", 'amount', x."amount"::text,
      'period', x."period", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."tenant_id" nulls first, x."plan")
    from "app_private"."credit_allowances" x
    where list_credit_allowances.tenant is null or x."tenant_id" is null or x."tenant_id" = list_credit_allowances.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."list_credit_allowances"(uuid) from public, anon;
grant execute on function "app_private"."list_credit_allowances"(uuid) to authenticated, service_role;

-- Pays for usage in credits: an increase of a usage counter on a meter with
-- a rate debits what it costs, rounded up, from the tenant's grants.
create or replace function "app_private"."credit_usage_consume"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_delta numeric;
  v_rate "app_private"."credit_rates"%rowtype;
  v_cost numeric;
begin
  v_delta := new."value" - case when tg_op = 'UPDATE' then old."value" else 0 end;
  if v_delta <= 0 then
    return null;
  end if;
  select * into v_rate from "app_private"."credit_rates" x where x."meter" = new."meter";
  if not found then
    return null;
  end if;
  v_cost := round(ceil(v_delta * v_rate."credits" / v_rate."per" * 100) / 100, 2);
  if v_cost <= 0 then
    return null;
  end if;
  perform "app_private"."credit_lock"(new."tenant_id");
  perform "app_private"."credit_sync"(new."tenant_id");
  perform "app_private"."credit_debit"(new."tenant_id", v_cost, new."meter", v_delta, 'consume', null, null, true);
  return null;
end;
$$;
revoke execute on function "app_private"."credit_usage_consume"() from public, anon, authenticated;
-- No column list: a trigger on a column blocks the usage block from changing that column's type.
-- The function returns early when the value did not grow.

create trigger "bsb_credit_usage_consume" after insert or update on "better_supabase"."usage_counters"
  for each row execute function "app_private"."credit_usage_consume"();

-- The credit_grant status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "app_private"."guard_credit_grant_status"()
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
  v_move := (case v_from || '>' || v_to when 'active>exhausted' then 'exhaust' when 'active>expired' then 'expire' when 'active>revoked' then 'revoke' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the credit grant can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."guard_credit_grant_status"() from public, anon, authenticated;
create trigger "bsb_credit_grant_status_guard" after update on "app_private"."credit_grants"
for each row when (old."status" is distinct from new."status")
execute function "app_private"."guard_credit_grant_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."credit_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."credit_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."credit_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."credit_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."credit_grants" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."credit_grants" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."credit_grants" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."credit_grants" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."credit_transactions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."credit_transactions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."credit_transactions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."credit_transactions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."credit_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."credit_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."credit_allowances"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What credits declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_credits"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"credits","level":4,"operations":{"read":"credits.read","manage":"credits.manage","grant":"credits.grant"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_credits"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_credits"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block-data credits
-- @bsb-hash sha256:b011fc86bc90099f21db6bd8afa3987cc97945e971640b2440ad890306c213ab
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('credits', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block credits@1 managed
-- @bsb-hash sha256:deb5c9ffcea77616f31950a8f0d685f278b465cd987d6f0f33d8ef3b114d576f
-- A credit balance per tenant: plan allowances that reset each period, top-up packs with or without an expiry and manual adjustments, spent expiring first by usage on metered actions at a rate card's price, with estimates before an action, a balance broken down by grant and meter, a history, low-balance notices and quota_exceeded when the balance is short.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Credits per tenant: grants from a plan allowance, top-up packs and manual
-- adjustments, spent expiring first by usage recorded on metered actions at
-- the rate card's price, with estimates, a balance and low-balance notices.

-- One row per tenant that has used credits: the low-balance threshold and
-- when the last low-balance notice went out. Debits lock this row, so two
-- calls cannot both spend the last credits.
create table "better_supabase"."credit_accounts" (
  "tenant_id" uuid primary key,
  "low_threshold" numeric constraint bsb_credit_accounts_low_threshold_check check ("low_threshold" is null or "low_threshold" >= 0),
  "low_notified_at" timestamptz,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."credit_accounts" enable row level security;
revoke all on "better_supabase"."credit_accounts" from public, anon, authenticated;
grant select on "better_supabase"."credit_accounts" to authenticated;
grant all on "better_supabase"."credit_accounts" to service_role;
create policy bsb_credit_accounts_read on "better_supabase"."credit_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- Credits a tenant holds: a plan's allowance for one period, a top-up pack
-- or a manual adjustment. The balance is the remaining of the active grants
-- that have not expired; debits take the grant that expires first.
create table "better_supabase"."credit_grants" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_credit_grants_kind_check check ("kind" in ('allowance', 'top_up', 'adjustment')),
  "amount" numeric not null constraint bsb_credit_grants_amount_check check ("amount" > 0),
  "remaining" numeric not null constraint bsb_credit_grants_remaining_check check ("remaining" >= 0),
  "expires_at" timestamptz,
  "period_starts_at" timestamptz,
  "status" text not null default 'active' constraint bsb_credit_grants_status_check check ("status" in ('active', 'exhausted', 'expired', 'revoked')),
  "reason" text constraint bsb_credit_grants_reason_check check ("reason" is null or length("reason") <= 2000),
  "reference_type" text constraint bsb_credit_grants_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_credit_grants_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "request_key" text constraint bsb_credit_grants_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_credit_grants_check check ("remaining" <= "amount"),
  constraint bsb_credit_grants_check1 check (("kind" = 'allowance') = ("period_starts_at" is not null)),
  constraint bsb_credit_grants_check2 check ("kind" <> 'adjustment' or "reason" is not null)
);
create index "credit_grants_spend_idx" on "better_supabase"."credit_grants" ("tenant_id", "expires_at") where "status" = 'active';
create index "credit_grants_tenant_idx" on "better_supabase"."credit_grants" ("tenant_id", "created_at" desc);
create index "credit_grants_expiry_idx" on "better_supabase"."credit_grants" ("expires_at") where "status" = 'active' and "expires_at" is not null;
create unique index "credit_grants_period_key" on "better_supabase"."credit_grants" ("tenant_id", "period_starts_at") where "kind" = 'allowance';
create unique index "credit_grants_request_key" on "better_supabase"."credit_grants" ("tenant_id", "request_key") where "request_key" is not null;
alter table "better_supabase"."credit_grants" enable row level security;
revoke all on "better_supabase"."credit_grants" from public, anon, authenticated;
grant select on "better_supabase"."credit_grants" to authenticated;
grant all on "better_supabase"."credit_grants" to service_role;
create policy bsb_credit_grants_read on "better_supabase"."credit_grants"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The append-only history of a tenant's credits. amount is signed: a grant
-- adds, a consume, adjust, expire or revoke takes away. A debit that spans
-- several grants is one row, with the grants it took from in slices.
create table "better_supabase"."credit_transactions" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_credit_transactions_kind_check check ("kind" in ('grant', 'consume', 'adjust', 'expire', 'revoke')),
  "amount" numeric not null,
  "uncovered" numeric not null default 0 constraint bsb_credit_transactions_uncovered_check check ("uncovered" >= 0),
  "grant_id" uuid references "better_supabase"."credit_grants" ("id") on delete cascade,
  "meter" text,
  "quantity" numeric,
  "slices" jsonb not null default '[]'::jsonb,
  "balance_after" numeric not null default 0,
  "reason" text constraint bsb_credit_transactions_reason_check check ("reason" is null or length("reason") <= 2000),
  "request_key" text constraint bsb_credit_transactions_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "actor_id" uuid,
  "created_at" timestamptz not null default clock_timestamp()
);
create index "credit_transactions_tenant_idx" on "better_supabase"."credit_transactions" ("tenant_id", "created_at" desc);
create index "credit_transactions_grant_idx" on "better_supabase"."credit_transactions" ("grant_id") where "grant_id" is not null;
create unique index "credit_transactions_request_key" on "better_supabase"."credit_transactions" ("tenant_id", "request_key") where "request_key" is not null;
alter table "better_supabase"."credit_transactions" enable row level security;
revoke all on "better_supabase"."credit_transactions" from public, anon, authenticated;
grant select on "better_supabase"."credit_transactions" to authenticated;
grant all on "better_supabase"."credit_transactions" to service_role;
create policy bsb_credit_transactions_read on "better_supabase"."credit_transactions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The rate card: what one use of a usage meter costs. credits are charged
-- per "per" units, so 1 credit per 1000 tokens is credits 1, per 1000.
-- Every signed-in user may read it, so an app can show prices up front.
create table "better_supabase"."credit_rates" (
  "meter" text primary key constraint bsb_credit_rates_meter_check check ("meter" ~ '^[a-z][a-z0-9_.:-]{0,99}$'),
  "credits" numeric not null constraint bsb_credit_rates_credits_check check ("credits" >= 0),
  "per" numeric not null default 1 constraint bsb_credit_rates_per_check check ("per" > 0),
  "unit" text constraint bsb_credit_rates_unit_check check ("unit" is null or length("unit") <= 40),
  "label" text constraint bsb_credit_rates_label_check check ("label" is null or length("label") <= 200),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."credit_rates" enable row level security;
revoke all on "better_supabase"."credit_rates" from public, anon, authenticated;
grant select on "better_supabase"."credit_rates" to authenticated;
grant all on "better_supabase"."credit_rates" to service_role;
create policy bsb_credit_rates_read on "better_supabase"."credit_rates"
  for select to authenticated
  using (true);

-- The credits each plan grants per period, or one tenant's own allowance.
-- plan '*' applies to every tenant; a tenant's row wins over its plans.
create table "better_supabase"."credit_allowances" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "plan" text not null constraint bsb_credit_allowances_plan_check check (length("plan") >= 1 and length("plan") <= 100),
  "amount" numeric not null constraint bsb_credit_allowances_amount_check check ("amount" > 0),
  "period" text not null default 'billing' constraint bsb_credit_allowances_period_check check ("period" in ('day', 'week', 'month', 'year', 'billing')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("tenant_id", "plan")
);
create index "credit_allowances_tenant_idx" on "better_supabase"."credit_allowances" ("tenant_id");
alter table "better_supabase"."credit_allowances" enable row level security;
revoke all on "better_supabase"."credit_allowances" from public, anon, authenticated;
grant all on "better_supabase"."credit_allowances" to service_role;

-- The tenant's account row, created on first use and locked for the rest of
-- the transaction, so debits on one tenant run one at a time. Internal.
create or replace function "better_supabase"."credit_lock"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into "better_supabase"."credit_accounts" ("tenant_id") values (credit_lock.tenant) on conflict do nothing;
  perform 1 from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_lock.tenant for update;
end;
$$;
revoke execute on function "better_supabase"."credit_lock"(uuid) from public, anon, authenticated;

-- The allowance that applies to tenant: its own row, else the largest of its
-- plans' rows (plan '*' for every tenant). No row without an allowance.
create or replace function "better_supabase"."credit_allowance_for"(tenant uuid)
returns table (amount numeric, period text)
language sql
stable
security definer
set search_path = ''
as $$
  select x."amount", x."period" from "better_supabase"."credit_allowances" x
  where x."tenant_id" = credit_allowance_for.tenant
     or (x."tenant_id" is null and (x."plan" = '*'))
  order by (x."tenant_id" is not null) desc, x."amount" desc
  limit 1
$$;
revoke execute on function "better_supabase"."credit_allowance_for"(uuid) from public, anon, authenticated;

-- The allowance of the current period that no grant holds yet: amount and
-- window. Reads show it as part of the balance before the first debit of the
-- period writes its grant. Internal.
create or replace function "better_supabase"."credit_pending_allowance"(tenant uuid)
returns table (amount numeric, starts_at timestamptz, ends_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select al.amount, win.starts_at, win.ends_at
  from "better_supabase"."credit_allowance_for"(credit_pending_allowance.tenant) al,
    lateral "better_supabase"."usage_window"(credit_pending_allowance.tenant, al.period) win
  where not exists (
    select 1 from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_pending_allowance.tenant and x."kind" = 'allowance' and x."period_starts_at" = win.starts_at
  )
$$;
revoke execute on function "better_supabase"."credit_pending_allowance"(uuid) from public, anon, authenticated;

-- What tenant can spend now, the pending allowance included. Internal.
create or replace function "better_supabase"."credit_available"(tenant uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_available.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))
    + coalesce((select p.amount from "better_supabase"."credit_pending_allowance"(credit_available.tenant) p), 0)
$$;
revoke execute on function "better_supabase"."credit_available"(uuid) from public, anon, authenticated;

-- Writes a grant with its transaction, ledger posting and event, and clears a
-- low-balance notice once the balance is back over the threshold. Internal.
create or replace function "better_supabase"."credit_grant_add"(
  tenant uuid,
  kind text,
  amount numeric,
  expires_at timestamptz,
  period_start timestamptz,
  reason text,
  reference_type text,
  reference_id text,
  request_key text,
  fields jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx uuid;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_grant_create"(uuid, text, numeric)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::numeric)', v_hook::oid::regproc)
        using credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount;
    end if;
  end;
  insert into "better_supabase"."credit_grants" ("tenant_id", "kind", "amount", "remaining", "expires_at", "period_starts_at", "reason",
    "reference_type", "reference_id", "request_key", "created_by")
  values (credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount, credit_grant_add.amount, credit_grant_add.expires_at,
    credit_grant_add.period_start, credit_grant_add.reason, credit_grant_add.reference_type, credit_grant_add.reference_id,
    credit_grant_add.request_key, auth.uid())
  returning * into v_grant;
  insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
  values (credit_grant_add.tenant, 'grant', credit_grant_add.amount, v_grant."id", (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_add.reason, auth.uid())
  returning "id" into v_tx;
  null;
  null;
  update "better_supabase"."credit_accounts" x set "low_notified_at" = null, "updated_at" = now()
    where x."tenant_id" = credit_grant_add.tenant and x."low_notified_at" is not null
      and (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) >= coalesce(x."low_threshold", 0);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_grant_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_grant."id";
    end if;
  end;
  return v_grant."id";
end;
$$;
revoke execute on function "better_supabase"."credit_grant_add"(uuid, text, numeric, timestamptz, timestamptz, text, text, text, text, jsonb) from public, anon, authenticated;

-- Ends an active grant as expired or revoked: what is left of it leaves the
-- balance with an expire or revoke transaction. Internal.
create or replace function "better_supabase"."credit_grant_close"(grant_id uuid, status text, reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_left numeric;
  v_tx uuid;
begin
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = credit_grant_close.grant_id for update;
  if not found or v_grant."status" <> 'active' then
    return;
  end if;
  v_left := v_grant."remaining";
  update "better_supabase"."credit_grants" x set "remaining" = 0, "status" = credit_grant_close.status
    where x."id" = v_grant."id"
    returning * into v_grant;
  if v_left > 0 then
    insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
    values (v_grant."tenant_id", case when credit_grant_close.status = 'expired' then 'expire' else 'revoke' end, -v_left, v_grant."id",
      (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = v_grant."tenant_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_close.reason, auth.uid())
    returning "id" into v_tx;
    null;
  end if;
  if credit_grant_close.status = 'expired' then
    null;
  else
    null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."credit_grant_close"(uuid, text, text) from public, anon, authenticated;

-- Brings tenant's grants up to date under its lock: expires grants past
-- their date and writes the allowance grant of the current period. Internal.
create or replace function "better_supabase"."credit_sync"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_grant uuid;
  v_pending record;
begin
  for v_grant in
    select x."id" from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_sync.tenant and x."status" = 'active' and x."expires_at" <= now()
    order by x."expires_at"
  loop
    perform "better_supabase"."credit_grant_close"(v_grant, 'expired', null);
  end loop;
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_sync.tenant);
  if found and v_pending.amount > 0 and v_pending.ends_at > now() then
    perform "better_supabase"."credit_grant_add"(credit_sync.tenant, 'allowance', v_pending.amount, v_pending.ends_at, v_pending.starts_at,
      null, null, null, null, null);
  end if;
end;
$$;
revoke execute on function "better_supabase"."credit_sync"(uuid) from public, anon, authenticated;

-- Notifies the tenant's credit managers once when the balance falls under
-- the threshold; a grant that lifts it back over clears the notice. Internal.
create or replace function "better_supabase"."credit_low_check"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_balance numeric;
  v_threshold numeric;
  v_now timestamptz := now();
  v_claims text;
begin
  select * into v_account from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_low_check.tenant;
  v_threshold := coalesce(v_account."low_threshold", 0);
  v_balance := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_low_check.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if v_threshold <= 0 or v_balance >= v_threshold or v_account."low_notified_at" is not null then
    return;
  end if;
  update "better_supabase"."credit_accounts" x set "low_notified_at" = v_now where x."tenant_id" = credit_low_check.tenant
    returning * into v_account;
  null;
  null;
end;
$$;
revoke execute on function "better_supabase"."credit_low_check"(uuid) from public, anon, authenticated;

-- Takes amount from tenant's grants, the one that expires first first, as
-- one transaction. The caller holds the lock and has synced. With enforce, a
-- balance short of amount raises quota_exceeded (SQLSTATE BSQ29) and takes
-- nothing; without, the rest is kept as uncovered. Internal.
create or replace function "better_supabase"."credit_debit"(
  tenant uuid,
  amount numeric,
  meter text,
  quantity numeric,
  kind text,
  reason text,
  request_key text,
  enforce boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_need numeric := credit_debit.amount;
  v_take numeric;
  v_avail numeric;
  v_slices jsonb := '[]'::jsonb;
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_reset timestamptz;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_account_consume"(uuid, numeric, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::numeric, $3::text)', v_hook::oid::regproc)
        using credit_debit.tenant, credit_debit.amount, credit_debit.meter;
    end if;
  end;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if credit_debit.enforce and v_avail < credit_debit.amount then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(credit_debit.tenant) al,
      lateral "better_supabase"."usage_window"(credit_debit.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', credit_debit.amount, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', coalesce(credit_debit.meter, 'credits'),
        'limit', v_avail,
        'required', credit_debit.amount,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  for v_grant in
    select * from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_debit.tenant and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" asc nulls last, x."created_at", x."id"
    for update
  loop
    exit when v_need <= 0;
    v_take := least(v_need, v_grant."remaining");
    update "better_supabase"."credit_grants" x set "remaining" = x."remaining" - v_take,
        "status" = case when x."remaining" - v_take = 0 then 'exhausted' else x."status" end
      where x."id" = v_grant."id";
    v_slices := v_slices || jsonb_build_object('grantId', v_grant."id", 'amount', v_take::text);
    v_need := v_need - v_take;
  end loop;
  insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "uncovered", "meter", "quantity", "slices",
    "balance_after", "reason", "request_key", "actor_id")
  values (credit_debit.tenant, credit_debit.kind, -(credit_debit.amount - v_need), v_need, credit_debit.meter, credit_debit.quantity, v_slices,
    (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_debit.reason, credit_debit.request_key, auth.uid())
  returning * into v_tx;
  null;
  null;
  perform "better_supabase"."credit_low_check"(credit_debit.tenant);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_account_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_tx."id";
    end if;
  end;
  return jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at");
end;
$$;
revoke execute on function "better_supabase"."credit_debit"(uuid, numeric, text, numeric, text, text, text, boolean) from public, anon, authenticated;

-- Prices actions ([{ meter, quantity }]) at the rate card: one line per
-- action, rounded up to the module's precision, and the total. A meter
-- without a rate costs nothing and has priced false. Internal.
create or replace function "better_supabase"."credit_price"(actions jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with line as (
    select e.n, e.value ->> 'meter' as action_meter, coalesce((e.value ->> 'quantity')::numeric, 1) as action_quantity,
      x."meter" as rate_meter, x."credits" as rate_credits, x."per" as rate_per, x."unit" as rate_unit, x."label" as rate_label
    from jsonb_array_elements(credit_price.actions) with ordinality as e(value, n)
    left join "better_supabase"."credit_rates" x on x."meter" = e.value ->> 'meter'
  ),
  priced as (
    select line.*, case when line.rate_meter is null then 0 else round(ceil((line.action_quantity * line.rate_credits / line.rate_per) * 100) / 100, 2) end as cost
    from line
  )
  select jsonb_build_object(
    'lines', coalesce(jsonb_agg(jsonb_build_object(
      'meter', p.action_meter, 'quantity', p.action_quantity::text,
      'unit', coalesce(p.rate_unit, "better_supabase"."usage_meters"() -> p.action_meter ->> 'unit'),
      'label', coalesce(p.rate_label, "better_supabase"."usage_meters"() -> p.action_meter ->> 'label'),
      'rate', p.rate_credits::text, 'per', p.rate_per::text, 'credits', p.cost::text, 'priced', p.rate_meter is not null
    ) order by p.n), '[]'::jsonb),
    'total', coalesce(sum(p.cost), 0)::text)
  from priced p
$$;
revoke execute on function "better_supabase"."credit_price"(jsonb) from public, anon, authenticated;

-- The balance of tenant: what can be spent now, the grants that hold it
-- (with the current period's allowance before its first use), the threshold,
-- and what each meter used in the current period. The period is the
-- allowance's, or the month without one. Needs credits.read.
create or replace function "better_supabase"."credit_balance"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_allowance record;
  v_window record;
  v_pending record;
  v_balance numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', credit_balance.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_account from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_balance.tenant;
  select * into v_allowance from "better_supabase"."credit_allowance_for"(credit_balance.tenant);
  select * into v_window from "better_supabase"."usage_window"(credit_balance.tenant, coalesce(v_allowance.period, 'month'));
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_balance.tenant);
  v_balance := "better_supabase"."credit_available"(credit_balance.tenant);
  return jsonb_build_object(
    'organizationId', credit_balance.tenant,
    'balance', v_balance::text,
    'threshold', coalesce(v_account."low_threshold", 0)::text,
    'low', coalesce(v_account."low_threshold", 0) > 0 and v_balance < coalesce(v_account."low_threshold", 0),
    'periodStart', v_window.starts_at,
    'periodEnd', v_window.ends_at,
    'allowance', case when v_allowance.amount is null then null else jsonb_build_object(
      'amount', v_allowance.amount::text,
      'period', v_allowance.period,
      'remaining', coalesce(v_pending.amount, (
        select sum(x."remaining") from "better_supabase"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'allowance' and x."period_starts_at" = v_window.starts_at
          and x."status" in ('active', 'exhausted')
      ), 0)::text) end,
    'grants', coalesce((
      select jsonb_agg(item order by sort_expires nulls last, sort_created)
      from (
        select jsonb_build_object('id', x."id", 'kind', x."kind", 'amount', x."amount"::text, 'remaining', x."remaining"::text,
            'expiresAt', x."expires_at", 'reason', x."reason", 'createdAt', x."created_at") as item,
          x."expires_at" as sort_expires, x."created_at" as sort_created
        from "better_supabase"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."status" = 'active' and x."remaining" > 0
          and (x."expires_at" is null or x."expires_at" > now())
        union all
        select jsonb_build_object('id', null, 'kind', 'allowance', 'amount', v_pending.amount::text, 'remaining', v_pending.amount::text,
            'expiresAt', v_pending.ends_at, 'reason', null, 'createdAt', v_pending.starts_at), v_pending.ends_at, v_pending.starts_at
        where v_pending.amount is not null
      ) held
    ), '[]'::jsonb),
    'meters', coalesce((
      select jsonb_agg(jsonb_build_object('meter', u.meter, 'quantity', u.quantity::text, 'credits', u.credits::text,
          'unit', coalesce(rc."unit", "better_supabase"."usage_meters"() -> u.meter ->> 'unit'),
          'label', coalesce(rc."label", "better_supabase"."usage_meters"() -> u.meter ->> 'label')) order by u.credits desc, u.meter)
      from (
        select x."meter" as meter, sum(x."quantity") as quantity, -sum(x."amount") as credits
        from "better_supabase"."credit_transactions" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'consume' and x."created_at" >= v_window.starts_at
        group by x."meter"
      ) u
      left join "better_supabase"."credit_rates" rc on rc."meter" = u.meter
    ), '[]'::jsonb),
    'used', coalesce((
      select -sum(x."amount") from "better_supabase"."credit_transactions" x
      where x."tenant_id" = credit_balance.tenant and x."kind" in ('consume', 'adjust') and x."created_at" >= v_window.starts_at
    ), 0)::text
  );
end;
$$;
revoke execute on function "better_supabase"."credit_balance"(uuid) from public, anon;
grant execute on function "better_supabase"."credit_balance"(uuid) to authenticated, service_role;

-- Prices actions ([{ meter, quantity }]) before running them: the lines and
-- total, the balance, what it would be after, and status: ok, low (after
-- falls under the low-balance threshold) or insufficient (more than the
-- balance). Needs credits.read.
create or replace function "better_supabase"."estimate_credits"(tenant uuid, actions jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_price jsonb;
  v_total numeric;
  v_balance numeric;
  v_threshold numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', estimate_credits.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_balance := "better_supabase"."credit_available"(estimate_credits.tenant);
  select x."low_threshold" into v_threshold from "better_supabase"."credit_accounts" x where x."tenant_id" = estimate_credits.tenant;
  v_threshold := coalesce(v_threshold, 0);
  return v_price || jsonb_build_object(
    'balance', v_balance::text,
    'after', greatest(v_balance - v_total, 0)::text,
    'shortfall', greatest(v_total - v_balance, 0)::text,
    'threshold', v_threshold::text,
    'status', case when v_total > v_balance then 'insufficient'
      when v_threshold > 0 and v_balance - v_total < v_threshold then 'low' else 'ok' end
  );
end;
$$;
revoke execute on function "better_supabase"."estimate_credits"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."estimate_credits"(uuid, jsonb) to authenticated, service_role;

-- Records actions ([{ meter, quantity }]) on their usage meters and pays for
-- them in credits, all or none. With enforce, a balance short of the total
-- raises quota_exceeded first and records nothing. idempotency_key is per
-- call: a repeat records and charges nothing. Needs usage.record.
create or replace function "better_supabase"."spend_credits"(
  tenant uuid,
  actions jsonb,
  idempotency_key text default null,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_price jsonb;
  v_total numeric;
  v_avail numeric;
  v_outcome jsonb;
  v_reset timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', spend_credits.tenant, 'usage.record'), false)) then
    raise exception 'not allowed to record usage in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(spend_credits.tenant);
  perform "better_supabase"."credit_sync"(spend_credits.tenant);
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if true and v_total > v_avail and not (idempotency_key is not null and exists (
    select 1 from "better_supabase"."usage_events" e
    where e."tenant_id" = spend_credits.tenant
      and e."idempotency_key" = spend_credits.idempotency_key || ':' || (actions -> 0 ->> 'meter')
  )) then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(spend_credits.tenant) al,
      lateral "better_supabase"."usage_window"(spend_credits.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', v_total, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', 'credits',
        'limit', v_avail,
        'required', v_total,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  v_outcome := "better_supabase"."record_usage_batch"(spend_credits.tenant, actions, idempotency_key, false, source, metadata, actor);
  return v_price || jsonb_build_object(
    'recorded', coalesce((v_outcome ->> 'recorded')::boolean, false),
    'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text
  );
end;
$$;
revoke execute on function "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) to authenticated, service_role;

-- Grants credits to tenant: item { kind: top_up or adjustment, amount,
-- expiresAt, reason (required for an adjustment), referenceType,
-- referenceId, requestKey (a repeat returns the first grant) }. For the
-- service role (a payment webhook, a job) or platform staff with
-- credits.grant.
create or replace function "better_supabase"."grant_credits"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_kind text := coalesce(nullif(item ->> 'kind', ''), 'top_up');
  v_amount numeric := (item ->> 'amount')::numeric;
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_reason text := nullif(trim(item ->> 'reason'), '');
  v_key text := nullif(item ->> 'requestKey', '');
  v_id uuid;
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff grant credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if v_key is not null then
    select * into v_grant from "better_supabase"."credit_grants" x where x."tenant_id" = grant_credits.tenant and x."request_key" = v_key;
    if found then
      return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
    end if;
  end if;
  if v_kind not in ('top_up', 'adjustment') then
    raise exception 'kind must be top_up or adjustment; allowances come from set_credit_allowance' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_amount is null or v_amount <= 0 then
    raise exception 'amount must be above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_kind = 'adjustment' and v_reason is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_expires is not null and v_expires <= now() then
    raise exception 'expiresAt must be in the future' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(grant_credits.tenant);
  perform "better_supabase"."credit_sync"(grant_credits.tenant);
  v_id := "better_supabase"."credit_grant_add"(grant_credits.tenant, v_kind, round(ceil((v_amount) * 100) / 100, 2), v_expires, null, v_reason,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), v_key);
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = v_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
    raise exception 'a grant needs an amount above zero and a valid expiresAt' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."grant_credits"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."grant_credits"(uuid, jsonb) to authenticated, service_role;

-- Corrects tenant's balance by amount with a reason: above zero grants an
-- adjustment, below zero takes credits away, expiring first, and never below
-- zero. request_key makes a repeat return the first result. Service role or
-- platform staff with credits.grant.
create or replace function "better_supabase"."adjust_credits"(tenant uuid, amount numeric, reason text, request_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff adjust credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if nullif(trim(adjust_credits.reason), '') is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount is null or adjust_credits.amount = 0 then
    raise exception 'amount must not be zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount > 0 then
    return "better_supabase"."grant_credits"(adjust_credits.tenant, jsonb_build_object('kind', 'adjustment', 'amount', adjust_credits.amount,
      'reason', adjust_credits.reason, 'requestKey', adjust_credits.request_key));
  end if;
  if adjust_credits.request_key is not null then
    select * into v_tx from "better_supabase"."credit_transactions" x where x."tenant_id" = adjust_credits.tenant and x."request_key" = adjust_credits.request_key;
    if found then
      return jsonb_build_object('transaction', jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at"), 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
    end if;
  end if;
  perform "better_supabase"."credit_lock"(adjust_credits.tenant);
  perform "better_supabase"."credit_sync"(adjust_credits.tenant);
  v_out := "better_supabase"."credit_debit"(adjust_credits.tenant, round(ceil((-adjust_credits.amount) * 100) / 100, 2), null, null, 'adjust', trim(adjust_credits.reason), adjust_credits.request_key, true);
  return jsonb_build_object('transaction', v_out, 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
end;
$$;
revoke execute on function "better_supabase"."adjust_credits"(uuid, numeric, text, text) from public, anon;
grant execute on function "better_supabase"."adjust_credits"(uuid, numeric, text, text) to authenticated, service_role;

-- Revokes a grant, such as a refunded top-up: what is left of it leaves the
-- balance. Service role or platform staff with credits.grant.
create or replace function "better_supabase"."revoke_credit_grant"(grant_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff revoke credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  if not found then
    raise exception 'no such credit grant' using errcode = 'P0002', hint = 'CREDITS_NOT_FOUND';
  end if;
  perform "better_supabase"."credit_lock"(v_grant."tenant_id");
  perform "better_supabase"."credit_grant_close"(v_grant."id", 'revoked', nullif(trim(revoke_credit_grant.reason), ''));
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(v_grant."tenant_id")::text);
end;
$$;
revoke execute on function "better_supabase"."revoke_credit_grant"(uuid, text) from public, anon;
grant execute on function "better_supabase"."revoke_credit_grant"(uuid, text) to authenticated, service_role;

-- The job that expires grants past their date, up to max_rows tenants a
-- run, and returns how many grants it expired. Reads already leave expired
-- grants out; the job writes their expire transactions and events.
create or replace function "better_supabase"."expire_credits"(max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_count integer := 0;
  v_before integer;
begin
  for v_tenant in
    select distinct x."tenant_id" from "better_supabase"."credit_grants" x
    where x."status" = 'active' and x."expires_at" <= now()
    limit greatest(coalesce(max_rows, 500), 1)
  loop
    select count(*) into v_before from "better_supabase"."credit_grants" x
      where x."tenant_id" = v_tenant and x."status" = 'active' and x."expires_at" <= now();
    perform "better_supabase"."credit_lock"(v_tenant);
    perform "better_supabase"."credit_sync"(v_tenant);
    v_count := v_count + v_before;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_credits"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."expire_credits"(integer) to service_role;

-- Tenant's grants, newest first: the active ones, or all with
-- include_closed. Needs credits.read.
create or replace function "better_supabase"."list_credit_grants"(tenant uuid, include_closed boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_grants.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'remaining', x."remaining"::text, 'expiresAt', x."expires_at", 'periodStart', x."period_starts_at", 'status', x."status",
      'reason', x."reason", 'referenceType', x."reference_type", 'referenceId', x."reference_id", 'createdBy', x."created_by",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from "better_supabase"."credit_grants" x
    where x."tenant_id" = list_credit_grants.tenant
      and (coalesce(list_credit_grants.include_closed, false) or x."status" = 'active')
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_grants"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_credit_grants"(uuid, boolean) to authenticated, service_role;

-- Tenant's credit history, newest first: grants, consumption, adjustments,
-- expiries and revocations, max_rows at a time (default 50, at most 500),
-- before a time for the next page. Needs credits.read.
create or replace function "better_supabase"."list_credit_transactions"(tenant uuid, max_rows integer default 50, before timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_transactions.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'uncovered', x."uncovered"::text, 'grantId', x."grant_id", 'meter', x."meter", 'quantity', x."quantity"::text,
      'slices', x."slices", 'balanceAfter', x."balance_after"::text, 'reason', x."reason", 'actorId', x."actor_id",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."credit_transactions" y
      where y."tenant_id" = list_credit_transactions.tenant
        and (list_credit_transactions.before is null or y."created_at" < list_credit_transactions.before)
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_credit_transactions.max_rows, 50), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_transactions"(uuid, integer, timestamptz) from public, anon;
grant execute on function "better_supabase"."list_credit_transactions"(uuid, integer, timestamptz) to authenticated, service_role;

-- Sets the balance under which tenant's credit managers are notified; null
-- goes back to the module's lowBalance option. Needs credits.manage.
create or replace function "better_supabase"."set_credit_threshold"(tenant uuid, threshold numeric, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_credit_threshold.tenant, 'credits.manage'), false)) then
    raise exception 'not allowed to manage credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_threshold.threshold < 0 then
    raise exception 'threshold must be zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_accounts" x where x."tenant_id" = set_credit_threshold.tenant for update;
  if set_credit_threshold.expected_version is not null and found and v_seen is distinct from set_credit_threshold.expected_version then
    raise exception 'the credit account changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_accounts" as x ("tenant_id", "low_threshold") values (set_credit_threshold.tenant, set_credit_threshold.threshold)
  on conflict ("tenant_id") do update set "low_threshold" = excluded."low_threshold", "low_notified_at" = null, "updated_at" = now()
  returning * into v_account;
  null;
  perform "better_supabase"."credit_low_check"(set_credit_threshold.tenant);
  return jsonb_build_object('organizationId', set_credit_threshold.tenant, 'threshold', coalesce(v_account."low_threshold", 0)::text,
    'balance', "better_supabase"."credit_available"(set_credit_threshold.tenant)::text, 'updatedAt', v_account."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_credit_threshold"(uuid, numeric, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_threshold"(uuid, numeric, timestamptz) to authenticated, service_role;


-- Sets what one use of meter costs: credits per "per" units (default 1),
-- with an optional unit and label for price lists. A meter outside the
-- usage meter catalog is refused when the catalog lists any. expected_version
-- is the rate's updatedAt as the caller read it: a rate changed since is
-- refused with STALE_WRITE. Service role or platform staff with credits.grant.
create or replace function "better_supabase"."set_credit_rate"(meter text, credits numeric, per numeric default 1, unit text default null, label text default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_new boolean;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_rate.credits is null or set_credit_rate.credits < 0 or coalesce(set_credit_rate.per, 1) <= 0 then
    raise exception 'credits must be zero or more and per above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if "better_supabase"."usage_meters"() <> '{}'::jsonb and not ("better_supabase"."usage_meters"() ? set_credit_rate.meter) then
    raise exception 'the meter is not in the usage meter catalog' using errcode = '22023', hint = 'CREDITS_METER_UNKNOWN';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_rates" x where x."meter" = set_credit_rate.meter for update;
  v_new := not found;
  if set_credit_rate.expected_version is not null and not v_new and v_seen is distinct from set_credit_rate.expected_version then
    raise exception 'the credit rate changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_rates" as x ("meter", "credits", "per", "unit", "label")
  values (set_credit_rate.meter, set_credit_rate.credits, coalesce(set_credit_rate.per, 1), set_credit_rate.unit, set_credit_rate.label)
  on conflict ("meter") do update set "credits" = excluded."credits", "per" = excluded."per",
    "unit" = excluded."unit", "label" = excluded."label", "updated_at" = now()
  returning * into v_rate;
  if v_new then
    null;
  else
    null;
  end if;
  return jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text,
      'unit', coalesce(v_rate."unit", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'unit'),
      'label', coalesce(v_rate."label", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'label'), 'updatedAt', v_rate."updated_at");
exception
  when check_violation then
    raise exception 'a meter is lowercase letters, digits and . _ : -, and a unit or label is short text' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) to authenticated, service_role;

-- Removes meter from the rate card: its usage costs nothing from then on.
-- Service role or platform staff with credits.grant.
create or replace function "better_supabase"."delete_credit_rate"(meter text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_rates" x where x."meter" = delete_credit_rate.meter returning * into v_rate;
  if v_rate."meter" is null then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_credit_rate"(text) from public, anon;
grant execute on function "better_supabase"."delete_credit_rate"(text) to authenticated, service_role;

-- The rate card, by meter, with each meter's unit and label. Every signed-in
-- user may read it.
create or replace function "better_supabase"."list_credit_rates"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('meter', x."meter", 'credits', x."credits"::text, 'per', x."per"::text,
      'unit', coalesce(x."unit", "better_supabase"."usage_meters"() -> x."meter" ->> 'unit'),
      'label', coalesce(x."label", "better_supabase"."usage_meters"() -> x."meter" ->> 'label'), 'updatedAt', x."updated_at") order by x."meter"), '[]'::jsonb) from "better_supabase"."credit_rates" x
$$;
revoke execute on function "better_supabase"."list_credit_rates"() from public, anon;
grant execute on function "better_supabase"."list_credit_rates"() to authenticated, service_role;

-- Sets the credits plan grants each period (day, week, month, year or
-- billing, the subscription's period), or with tenant set, that tenant's own
-- allowance (plan names it). A change applies from the next period.
-- expected_version is the allowance's updatedAt as the caller read it: one
-- changed since is refused with STALE_WRITE. Service role or platform staff
-- with credits.grant.
create or replace function "better_supabase"."set_credit_allowance"(tenant uuid, plan text, amount numeric, period text default 'billing', expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
  v_new boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_allowance.amount is null or set_credit_allowance.amount <= 0
    or coalesce(set_credit_allowance.period, 'billing') not in ('day', 'week', 'month', 'year', 'billing') then
    raise exception 'an allowance needs an amount above zero and a period of day, week, month, year or billing' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select * into v_row from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = set_credit_allowance.tenant or (x."tenant_id" is null and set_credit_allowance.tenant is null))
      and x."plan" = set_credit_allowance.plan
    for update;
  v_new := not found;
  if set_credit_allowance.expected_version is not null and not v_new
    and v_row."updated_at" is distinct from set_credit_allowance.expected_version then
    raise exception 'the credit allowance changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_new then
    insert into "better_supabase"."credit_allowances" ("tenant_id", "plan", "amount", "period")
    values (set_credit_allowance.tenant, set_credit_allowance.plan, set_credit_allowance.amount, coalesce(set_credit_allowance.period, 'billing'))
    returning * into v_row;
    null;
  else
    update "better_supabase"."credit_allowances" x set "amount" = set_credit_allowance.amount, "period" = coalesce(set_credit_allowance.period, 'billing'),
      "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text,
      'period', v_row."period", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when check_violation then
    raise exception 'a plan is 1 to 100 characters' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) to authenticated, service_role;

-- Removes an allowance; grants already made stay until they expire. Service
-- role or platform staff with credits.grant.
create or replace function "better_supabase"."delete_credit_allowance"(tenant uuid, plan text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = delete_credit_allowance.tenant or (x."tenant_id" is null and delete_credit_allowance.tenant is null))
      and x."plan" = delete_credit_allowance.plan
    returning * into v_row;
  if v_row."id" is null then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_credit_allowance"(uuid, text) from public, anon;
grant execute on function "better_supabase"."delete_credit_allowance"(uuid, text) to authenticated, service_role;

-- The allowances: every plan's and every tenant's, or with tenant set, the
-- plans' and that tenant's own. Service role or platform staff with
-- credits.grant.
create or replace function "better_supabase"."list_credit_allowances"(tenant uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff read credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'plan', x."plan", 'amount', x."amount"::text,
      'period', x."period", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."tenant_id" nulls first, x."plan")
    from "better_supabase"."credit_allowances" x
    where list_credit_allowances.tenant is null or x."tenant_id" is null or x."tenant_id" = list_credit_allowances.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_allowances"(uuid) from public, anon;
grant execute on function "better_supabase"."list_credit_allowances"(uuid) to authenticated, service_role;

-- Pays for usage in credits: an increase of a usage counter on a meter with
-- a rate debits what it costs, rounded up, from the tenant's grants.
create or replace function "better_supabase"."credit_usage_consume"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_delta numeric;
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_cost numeric;
begin
  v_delta := new."value" - case when tg_op = 'UPDATE' then old."value" else 0 end;
  if v_delta <= 0 then
    return null;
  end if;
  select * into v_rate from "better_supabase"."credit_rates" x where x."meter" = new."meter";
  if not found then
    return null;
  end if;
  v_cost := round(ceil(v_delta * v_rate."credits" / v_rate."per" * 100) / 100, 2);
  if v_cost <= 0 then
    return null;
  end if;
  perform "better_supabase"."credit_lock"(new."tenant_id");
  perform "better_supabase"."credit_sync"(new."tenant_id");
  perform "better_supabase"."credit_debit"(new."tenant_id", v_cost, new."meter", v_delta, 'consume', null, null, true);
  return null;
end;
$$;
revoke execute on function "better_supabase"."credit_usage_consume"() from public, anon, authenticated;
-- No column list: a trigger on a column blocks the usage block from changing that column's type.
-- The function returns early when the value did not grow.

create trigger "bsb_credit_usage_consume" after insert or update on "better_supabase"."usage_counters"
  for each row execute function "better_supabase"."credit_usage_consume"();

-- The credit_grant status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_credit_grant_status"()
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
  v_move := (case v_from || '>' || v_to when 'active>exhausted' then 'exhaust' when 'active>expired' then 'expire' when 'active>revoked' then 'revoke' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the credit grant can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_credit_grant_status"() from public, anon, authenticated;
create trigger "bsb_credit_grant_status_guard" after update on "better_supabase"."credit_grants"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_credit_grant_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."credit_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."credit_grants" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_grants" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_grants" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_grants" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."credit_transactions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_transactions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_transactions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_transactions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."credit_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."credit_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."credit_allowances"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What credits declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_credits"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"credits","level":4,"operations":{"read":"credits.read","manage":"credits.manage","grant":"credits.grant"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_credits"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_credits"() to service_role;

-- blocks.credits.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."credit_balance"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."credit_balance"($1) $$;
revoke execute on function "api"."credit_balance"(uuid) from public, anon;
grant execute on function "api"."credit_balance"(uuid) to authenticated, service_role;

create or replace function "api"."estimate_credits"(tenant uuid, actions jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."estimate_credits"($1, $2) $$;
revoke execute on function "api"."estimate_credits"(uuid, jsonb) from public, anon;
grant execute on function "api"."estimate_credits"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."spend_credits"(tenant uuid, actions jsonb, idempotency_key text default null, source text default null, metadata jsonb default null, actor uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."spend_credits"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) from public, anon;
grant execute on function "api"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) to authenticated, service_role;

create or replace function "api"."grant_credits"(tenant uuid, item jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."grant_credits"($1, $2) $$;
revoke execute on function "api"."grant_credits"(uuid, jsonb) from public, anon;
grant execute on function "api"."grant_credits"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."adjust_credits"(tenant uuid, amount numeric, reason text, request_key text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."adjust_credits"($1, $2, $3, $4) $$;
revoke execute on function "api"."adjust_credits"(uuid, numeric, text, text) from public, anon;
grant execute on function "api"."adjust_credits"(uuid, numeric, text, text) to authenticated, service_role;

create or replace function "api"."revoke_credit_grant"(grant_id uuid, reason text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."revoke_credit_grant"($1, $2) $$;
revoke execute on function "api"."revoke_credit_grant"(uuid, text) from public, anon;
grant execute on function "api"."revoke_credit_grant"(uuid, text) to authenticated, service_role;

create or replace function "api"."expire_credits"(max_rows integer default 500)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."expire_credits"($1) $$;
revoke execute on function "api"."expire_credits"(integer) from public, anon, authenticated;
grant execute on function "api"."expire_credits"(integer) to service_role;

create or replace function "api"."list_credit_grants"(tenant uuid, include_closed boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_credit_grants"($1, $2) $$;
revoke execute on function "api"."list_credit_grants"(uuid, boolean) from public, anon;
grant execute on function "api"."list_credit_grants"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."list_credit_transactions"(tenant uuid, max_rows integer default 50, before timestamptz default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_credit_transactions"($1, $2, $3) $$;
revoke execute on function "api"."list_credit_transactions"(uuid, integer, timestamptz) from public, anon;
grant execute on function "api"."list_credit_transactions"(uuid, integer, timestamptz) to authenticated, service_role;

create or replace function "api"."set_credit_threshold"(tenant uuid, threshold numeric, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_credit_threshold"($1, $2, $3) $$;
revoke execute on function "api"."set_credit_threshold"(uuid, numeric, timestamptz) from public, anon;
grant execute on function "api"."set_credit_threshold"(uuid, numeric, timestamptz) to authenticated, service_role;

create or replace function "api"."set_credit_rate"(meter text, credits numeric, per numeric default 1, unit text default null, label text default null, expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_credit_rate"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) from public, anon;
grant execute on function "api"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) to authenticated, service_role;

create or replace function "api"."delete_credit_rate"(meter text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_credit_rate"($1) $$;
revoke execute on function "api"."delete_credit_rate"(text) from public, anon;
grant execute on function "api"."delete_credit_rate"(text) to authenticated, service_role;

create or replace function "api"."list_credit_rates"()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_credit_rates"() $$;
revoke execute on function "api"."list_credit_rates"() from public, anon;
grant execute on function "api"."list_credit_rates"() to authenticated, service_role;

create or replace function "api"."set_credit_allowance"(tenant uuid, plan text, amount numeric, period text default 'billing', expected_version timestamptz default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_credit_allowance"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) from public, anon;
grant execute on function "api"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) to authenticated, service_role;

create or replace function "api"."delete_credit_allowance"(tenant uuid, plan text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_credit_allowance"($1, $2) $$;
revoke execute on function "api"."delete_credit_allowance"(uuid, text) from public, anon;
grant execute on function "api"."delete_credit_allowance"(uuid, text) to authenticated, service_role;

create or replace function "api"."list_credit_allowances"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_credit_allowances"($1) $$;
revoke execute on function "api"."list_credit_allowances"(uuid) from public, anon;
grant execute on function "api"."list_credit_allowances"(uuid) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block-data credits
-- @bsb-hash sha256:b011fc86bc90099f21db6bd8afa3987cc97945e971640b2440ad890306c213ab
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('credits', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block credits@1 managed
-- @bsb-hash sha256:5b3687012e5fa60b7f89706bc3745c054ee8dfd3c1cbee7ab837d73442212b32
-- A credit balance per tenant: plan allowances that reset each period, top-up packs with or without an expiry and manual adjustments, spent expiring first by usage on metered actions at a rate card's price, with estimates before an action, a balance broken down by grant and meter, a history, low-balance notices and quota_exceeded when the balance is short.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Credits per tenant: grants from a plan allowance, top-up packs and manual
-- adjustments, spent expiring first by usage recorded on metered actions at
-- the rate card's price, with estimates, a balance and low-balance notices.

-- One row per tenant that has used credits: the low-balance threshold and
-- when the last low-balance notice went out. Debits lock this row, so two
-- calls cannot both spend the last credits.
-- better_supabase.credit_accounts is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."credit_accounts" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."credit_accounts" add column if not exists "low_threshold" numeric constraint bsb_credit_accounts_low_threshold_check check ("low_threshold" is null or "low_threshold" >= 0);
alter table "better_supabase"."credit_accounts" add column if not exists "low_notified_at" timestamptz;
alter table "better_supabase"."credit_accounts" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "credit_accounts_tenant_id_idx" on "better_supabase"."credit_accounts" ("tenant_id");
alter table "better_supabase"."credit_accounts" enable row level security;
grant select on "better_supabase"."credit_accounts" to authenticated;
grant all on "better_supabase"."credit_accounts" to service_role;
create policy bsb_credit_accounts_select on "better_supabase"."credit_accounts"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- Credits a tenant holds: a plan's allowance for one period, a top-up pack
-- or a manual adjustment. The balance is the remaining of the active grants
-- that have not expired; debits take the grant that expires first.
-- better_supabase.credit_grants is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."credit_grants" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."credit_grants" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."credit_grants" add column if not exists "kind" text constraint bsb_credit_grants_kind_check check ("kind" in ('allowance', 'top_up', 'adjustment'));
alter table "better_supabase"."credit_grants" add column if not exists "amount" numeric constraint bsb_credit_grants_amount_check check ("amount" > 0);
alter table "better_supabase"."credit_grants" add column if not exists "remaining" numeric constraint bsb_credit_grants_remaining_check check ("remaining" >= 0);
alter table "better_supabase"."credit_grants" add column if not exists "expires_at" timestamptz;
alter table "better_supabase"."credit_grants" add column if not exists "period_starts_at" timestamptz;
alter table "better_supabase"."credit_grants" add column if not exists "status" text not null default 'active' constraint bsb_credit_grants_status_check check ("status" in ('active', 'exhausted', 'expired', 'revoked'));
alter table "better_supabase"."credit_grants" add column if not exists "reason" text constraint bsb_credit_grants_reason_check check ("reason" is null or length("reason") <= 2000);
alter table "better_supabase"."credit_grants" add column if not exists "reference_type" text constraint bsb_credit_grants_reference_type_check check ("reference_type" is null or length("reference_type") <= 100);
alter table "better_supabase"."credit_grants" add column if not exists "reference_id" text constraint bsb_credit_grants_reference_id_check check ("reference_id" is null or length("reference_id") <= 200);
alter table "better_supabase"."credit_grants" add column if not exists "request_key" text constraint bsb_credit_grants_request_key_check check ("request_key" is null or length("request_key") <= 200);
alter table "better_supabase"."credit_grants" add column if not exists "created_by" uuid;
alter table "better_supabase"."credit_grants" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "credit_grants_id_idx" on "better_supabase"."credit_grants" ("id");
create index if not exists "credit_grants_spend_idx" on "better_supabase"."credit_grants" ("tenant_id", "expires_at") where "status" = 'active';
create index if not exists "credit_grants_tenant_idx" on "better_supabase"."credit_grants" ("tenant_id", "created_at" desc);
create index if not exists "credit_grants_expiry_idx" on "better_supabase"."credit_grants" ("expires_at") where "status" = 'active' and "expires_at" is not null;
create unique index if not exists "credit_grants_period_key" on "better_supabase"."credit_grants" ("tenant_id", "period_starts_at") where "kind" = 'allowance';
create unique index if not exists "credit_grants_request_key" on "better_supabase"."credit_grants" ("tenant_id", "request_key") where "request_key" is not null;
alter table "better_supabase"."credit_grants" enable row level security;
grant select on "better_supabase"."credit_grants" to authenticated;
grant all on "better_supabase"."credit_grants" to service_role;
create policy bsb_credit_grants_select on "better_supabase"."credit_grants"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The append-only history of a tenant's credits. amount is signed: a grant
-- adds, a consume, adjust, expire or revoke takes away. A debit that spans
-- several grants is one row, with the grants it took from in slices.
-- better_supabase.credit_transactions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."credit_transactions" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."credit_transactions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."credit_transactions" add column if not exists "kind" text constraint bsb_credit_transactions_kind_check check ("kind" in ('grant', 'consume', 'adjust', 'expire', 'revoke'));
alter table "better_supabase"."credit_transactions" add column if not exists "amount" numeric;
alter table "better_supabase"."credit_transactions" add column if not exists "uncovered" numeric not null default 0 constraint bsb_credit_transactions_uncovered_check check ("uncovered" >= 0);
alter table "better_supabase"."credit_transactions" add column if not exists "grant_id" uuid references "better_supabase"."credit_grants" ("id") on delete cascade;
alter table "better_supabase"."credit_transactions" add column if not exists "meter" text;
alter table "better_supabase"."credit_transactions" add column if not exists "quantity" numeric;
alter table "better_supabase"."credit_transactions" add column if not exists "slices" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."credit_transactions" add column if not exists "balance_after" numeric not null default 0;
alter table "better_supabase"."credit_transactions" add column if not exists "reason" text constraint bsb_credit_transactions_reason_check check ("reason" is null or length("reason") <= 2000);
alter table "better_supabase"."credit_transactions" add column if not exists "request_key" text constraint bsb_credit_transactions_request_key_check check ("request_key" is null or length("request_key") <= 200);
alter table "better_supabase"."credit_transactions" add column if not exists "actor_id" uuid;
alter table "better_supabase"."credit_transactions" add column if not exists "created_at" timestamptz not null default clock_timestamp();
create index if not exists "credit_transactions_id_idx" on "better_supabase"."credit_transactions" ("id");
create index if not exists "credit_transactions_tenant_idx" on "better_supabase"."credit_transactions" ("tenant_id", "created_at" desc);
create index if not exists "credit_transactions_grant_idx" on "better_supabase"."credit_transactions" ("grant_id") where "grant_id" is not null;
create unique index if not exists "credit_transactions_request_key" on "better_supabase"."credit_transactions" ("tenant_id", "request_key") where "request_key" is not null;
alter table "better_supabase"."credit_transactions" enable row level security;
grant select on "better_supabase"."credit_transactions" to authenticated;
grant all on "better_supabase"."credit_transactions" to service_role;
create policy bsb_credit_transactions_select on "better_supabase"."credit_transactions"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The rate card: what one use of a usage meter costs. credits are charged
-- per "per" units, so 1 credit per 1000 tokens is credits 1, per 1000.
-- Every signed-in user may read it, so an app can show prices up front.
-- better_supabase.credit_rates is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."credit_rates" add column if not exists "meter" text constraint bsb_credit_rates_meter_check check ("meter" ~ '^[a-z][a-z0-9_.:-]{0,99}$');
alter table "better_supabase"."credit_rates" add column if not exists "credits" numeric constraint bsb_credit_rates_credits_check check ("credits" >= 0);
alter table "better_supabase"."credit_rates" add column if not exists "per" numeric not null default 1 constraint bsb_credit_rates_per_check check ("per" > 0);
alter table "better_supabase"."credit_rates" add column if not exists "unit" text constraint bsb_credit_rates_unit_check check ("unit" is null or length("unit") <= 40);
alter table "better_supabase"."credit_rates" add column if not exists "label" text constraint bsb_credit_rates_label_check check ("label" is null or length("label") <= 200);
alter table "better_supabase"."credit_rates" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "credit_rates_meter_idx" on "better_supabase"."credit_rates" ("meter");
alter table "better_supabase"."credit_rates" enable row level security;
grant select on "better_supabase"."credit_rates" to authenticated;
grant all on "better_supabase"."credit_rates" to service_role;
create policy bsb_credit_rates_select on "better_supabase"."credit_rates"
  for select to authenticated
  using (true);

-- The credits each plan grants per period, or one tenant's own allowance.
-- plan '*' applies to every tenant; a tenant's row wins over its plans.
-- better_supabase.credit_allowances is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."credit_allowances" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."credit_allowances" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."credit_allowances" add column if not exists "plan" text constraint bsb_credit_allowances_plan_check check (length("plan") >= 1 and length("plan") <= 100);
alter table "better_supabase"."credit_allowances" add column if not exists "amount" numeric constraint bsb_credit_allowances_amount_check check ("amount" > 0);
alter table "better_supabase"."credit_allowances" add column if not exists "period" text not null default 'billing' constraint bsb_credit_allowances_period_check check ("period" in ('day', 'week', 'month', 'year', 'billing'));
alter table "better_supabase"."credit_allowances" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."credit_allowances" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "credit_allowances_id_idx" on "better_supabase"."credit_allowances" ("id");
create index if not exists "credit_allowances_tenant_idx" on "better_supabase"."credit_allowances" ("tenant_id");
alter table "better_supabase"."credit_allowances" enable row level security;
grant all on "better_supabase"."credit_allowances" to service_role;

-- The tenant's account row, created on first use and locked for the rest of
-- the transaction, so debits on one tenant run one at a time. Internal.
create or replace function "better_supabase"."credit_lock"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into "better_supabase"."credit_accounts" ("tenant_id") values (credit_lock.tenant) on conflict do nothing;
  perform 1 from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_lock.tenant for update;
end;
$$;
revoke execute on function "better_supabase"."credit_lock"(uuid) from public, anon, authenticated;

-- The allowance that applies to tenant: its own row, else the largest of its
-- plans' rows (plan '*' for every tenant). No row without an allowance.
create or replace function "better_supabase"."credit_allowance_for"(tenant uuid)
returns table (amount numeric, period text)
language sql
stable
security definer
set search_path = ''
as $$
  select x."amount", x."period" from "better_supabase"."credit_allowances" x
  where x."tenant_id" = credit_allowance_for.tenant
     or (x."tenant_id" is null and (x."plan" = '*'))
  order by (x."tenant_id" is not null) desc, x."amount" desc
  limit 1
$$;
revoke execute on function "better_supabase"."credit_allowance_for"(uuid) from public, anon, authenticated;

-- The allowance of the current period that no grant holds yet: amount and
-- window. Reads show it as part of the balance before the first debit of the
-- period writes its grant. Internal.
create or replace function "better_supabase"."credit_pending_allowance"(tenant uuid)
returns table (amount numeric, starts_at timestamptz, ends_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select al.amount, win.starts_at, win.ends_at
  from "better_supabase"."credit_allowance_for"(credit_pending_allowance.tenant) al,
    lateral "better_supabase"."usage_window"(credit_pending_allowance.tenant, al.period) win
  where not exists (
    select 1 from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_pending_allowance.tenant and x."kind" = 'allowance' and x."period_starts_at" = win.starts_at
  )
$$;
revoke execute on function "better_supabase"."credit_pending_allowance"(uuid) from public, anon, authenticated;

-- What tenant can spend now, the pending allowance included. Internal.
create or replace function "better_supabase"."credit_available"(tenant uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_available.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))
    + coalesce((select p.amount from "better_supabase"."credit_pending_allowance"(credit_available.tenant) p), 0)
$$;
revoke execute on function "better_supabase"."credit_available"(uuid) from public, anon, authenticated;

-- Writes a grant with its transaction, ledger posting and event, and clears a
-- low-balance notice once the balance is back over the threshold. Internal.
create or replace function "better_supabase"."credit_grant_add"(
  tenant uuid,
  kind text,
  amount numeric,
  expires_at timestamptz,
  period_start timestamptz,
  reason text,
  reference_type text,
  reference_id text,
  request_key text,
  fields jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx uuid;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_grant_create"(uuid, text, numeric)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::numeric)', v_hook::oid::regproc)
        using credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount;
    end if;
  end;
  insert into "better_supabase"."credit_grants" ("tenant_id", "kind", "amount", "remaining", "expires_at", "period_starts_at", "reason",
    "reference_type", "reference_id", "request_key", "created_by")
  values (credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount, credit_grant_add.amount, credit_grant_add.expires_at,
    credit_grant_add.period_start, credit_grant_add.reason, credit_grant_add.reference_type, credit_grant_add.reference_id,
    credit_grant_add.request_key, auth.uid())
  returning * into v_grant;
  insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
  values (credit_grant_add.tenant, 'grant', credit_grant_add.amount, v_grant."id", (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_add.reason, auth.uid())
  returning "id" into v_tx;
  null;
  null;
  update "better_supabase"."credit_accounts" x set "low_notified_at" = null, "updated_at" = now()
    where x."tenant_id" = credit_grant_add.tenant and x."low_notified_at" is not null
      and (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) >= coalesce(x."low_threshold", 0);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_grant_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_grant."id";
    end if;
  end;
  return v_grant."id";
end;
$$;
revoke execute on function "better_supabase"."credit_grant_add"(uuid, text, numeric, timestamptz, timestamptz, text, text, text, text, jsonb) from public, anon, authenticated;

-- Ends an active grant as expired or revoked: what is left of it leaves the
-- balance with an expire or revoke transaction. Internal.
create or replace function "better_supabase"."credit_grant_close"(grant_id uuid, status text, reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_left numeric;
  v_tx uuid;
begin
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = credit_grant_close.grant_id for update;
  if not found or v_grant."status" <> 'active' then
    return;
  end if;
  v_left := v_grant."remaining";
  update "better_supabase"."credit_grants" x set "remaining" = 0, "status" = credit_grant_close.status
    where x."id" = v_grant."id"
    returning * into v_grant;
  if v_left > 0 then
    insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
    values (v_grant."tenant_id", case when credit_grant_close.status = 'expired' then 'expire' else 'revoke' end, -v_left, v_grant."id",
      (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = v_grant."tenant_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_close.reason, auth.uid())
    returning "id" into v_tx;
    null;
  end if;
  if credit_grant_close.status = 'expired' then
    null;
  else
    null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."credit_grant_close"(uuid, text, text) from public, anon, authenticated;

-- Brings tenant's grants up to date under its lock: expires grants past
-- their date and writes the allowance grant of the current period. Internal.
create or replace function "better_supabase"."credit_sync"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_grant uuid;
  v_pending record;
begin
  for v_grant in
    select x."id" from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_sync.tenant and x."status" = 'active' and x."expires_at" <= now()
    order by x."expires_at"
  loop
    perform "better_supabase"."credit_grant_close"(v_grant, 'expired', null);
  end loop;
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_sync.tenant);
  if found and v_pending.amount > 0 and v_pending.ends_at > now() then
    perform "better_supabase"."credit_grant_add"(credit_sync.tenant, 'allowance', v_pending.amount, v_pending.ends_at, v_pending.starts_at,
      null, null, null, null, null);
  end if;
end;
$$;
revoke execute on function "better_supabase"."credit_sync"(uuid) from public, anon, authenticated;

-- Notifies the tenant's credit managers once when the balance falls under
-- the threshold; a grant that lifts it back over clears the notice. Internal.
create or replace function "better_supabase"."credit_low_check"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_balance numeric;
  v_threshold numeric;
  v_now timestamptz := now();
  v_claims text;
begin
  select * into v_account from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_low_check.tenant;
  v_threshold := coalesce(v_account."low_threshold", 0);
  v_balance := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_low_check.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if v_threshold <= 0 or v_balance >= v_threshold or v_account."low_notified_at" is not null then
    return;
  end if;
  update "better_supabase"."credit_accounts" x set "low_notified_at" = v_now where x."tenant_id" = credit_low_check.tenant
    returning * into v_account;
  null;
  null;
end;
$$;
revoke execute on function "better_supabase"."credit_low_check"(uuid) from public, anon, authenticated;

-- Takes amount from tenant's grants, the one that expires first first, as
-- one transaction. The caller holds the lock and has synced. With enforce, a
-- balance short of amount raises quota_exceeded (SQLSTATE BSQ29) and takes
-- nothing; without, the rest is kept as uncovered. Internal.
create or replace function "better_supabase"."credit_debit"(
  tenant uuid,
  amount numeric,
  meter text,
  quantity numeric,
  kind text,
  reason text,
  request_key text,
  enforce boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_need numeric := credit_debit.amount;
  v_take numeric;
  v_avail numeric;
  v_slices jsonb := '[]'::jsonb;
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_reset timestamptz;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_account_consume"(uuid, numeric, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::numeric, $3::text)', v_hook::oid::regproc)
        using credit_debit.tenant, credit_debit.amount, credit_debit.meter;
    end if;
  end;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if credit_debit.enforce and v_avail < credit_debit.amount then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(credit_debit.tenant) al,
      lateral "better_supabase"."usage_window"(credit_debit.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', credit_debit.amount, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', coalesce(credit_debit.meter, 'credits'),
        'limit', v_avail,
        'required', credit_debit.amount,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  for v_grant in
    select * from "better_supabase"."credit_grants" x
    where x."tenant_id" = credit_debit.tenant and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" asc nulls last, x."created_at", x."id"
    for update
  loop
    exit when v_need <= 0;
    v_take := least(v_need, v_grant."remaining");
    update "better_supabase"."credit_grants" x set "remaining" = x."remaining" - v_take,
        "status" = case when x."remaining" - v_take = 0 then 'exhausted' else x."status" end
      where x."id" = v_grant."id";
    v_slices := v_slices || jsonb_build_object('grantId', v_grant."id", 'amount', v_take::text);
    v_need := v_need - v_take;
  end loop;
  insert into "better_supabase"."credit_transactions" ("tenant_id", "kind", "amount", "uncovered", "meter", "quantity", "slices",
    "balance_after", "reason", "request_key", "actor_id")
  values (credit_debit.tenant, credit_debit.kind, -(credit_debit.amount - v_need), v_need, credit_debit.meter, credit_debit.quantity, v_slices,
    (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_debit.reason, credit_debit.request_key, auth.uid())
  returning * into v_tx;
  null;
  null;
  perform "better_supabase"."credit_low_check"(credit_debit.tenant);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_account_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_tx."id";
    end if;
  end;
  return jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at");
end;
$$;
revoke execute on function "better_supabase"."credit_debit"(uuid, numeric, text, numeric, text, text, text, boolean) from public, anon, authenticated;

-- Prices actions ([{ meter, quantity }]) at the rate card: one line per
-- action, rounded up to the module's precision, and the total. A meter
-- without a rate costs nothing and has priced false. Internal.
create or replace function "better_supabase"."credit_price"(actions jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with line as (
    select e.n, e.value ->> 'meter' as action_meter, coalesce((e.value ->> 'quantity')::numeric, 1) as action_quantity,
      x."meter" as rate_meter, x."credits" as rate_credits, x."per" as rate_per, x."unit" as rate_unit, x."label" as rate_label
    from jsonb_array_elements(credit_price.actions) with ordinality as e(value, n)
    left join "better_supabase"."credit_rates" x on x."meter" = e.value ->> 'meter'
  ),
  priced as (
    select line.*, case when line.rate_meter is null then 0 else round(ceil((line.action_quantity * line.rate_credits / line.rate_per) * 100) / 100, 2) end as cost
    from line
  )
  select jsonb_build_object(
    'lines', coalesce(jsonb_agg(jsonb_build_object(
      'meter', p.action_meter, 'quantity', p.action_quantity::text,
      'unit', coalesce(p.rate_unit, "better_supabase"."usage_meters"() -> p.action_meter ->> 'unit'),
      'label', coalesce(p.rate_label, "better_supabase"."usage_meters"() -> p.action_meter ->> 'label'),
      'rate', p.rate_credits::text, 'per', p.rate_per::text, 'credits', p.cost::text, 'priced', p.rate_meter is not null
    ) order by p.n), '[]'::jsonb),
    'total', coalesce(sum(p.cost), 0)::text)
  from priced p
$$;
revoke execute on function "better_supabase"."credit_price"(jsonb) from public, anon, authenticated;

-- The balance of tenant: what can be spent now, the grants that hold it
-- (with the current period's allowance before its first use), the threshold,
-- and what each meter used in the current period. The period is the
-- allowance's, or the month without one. Needs credits.read.
create or replace function "better_supabase"."credit_balance"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_allowance record;
  v_window record;
  v_pending record;
  v_balance numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', credit_balance.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_account from "better_supabase"."credit_accounts" x where x."tenant_id" = credit_balance.tenant;
  select * into v_allowance from "better_supabase"."credit_allowance_for"(credit_balance.tenant);
  select * into v_window from "better_supabase"."usage_window"(credit_balance.tenant, coalesce(v_allowance.period, 'month'));
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_balance.tenant);
  v_balance := "better_supabase"."credit_available"(credit_balance.tenant);
  return jsonb_build_object(
    'organizationId', credit_balance.tenant,
    'balance', v_balance::text,
    'threshold', coalesce(v_account."low_threshold", 0)::text,
    'low', coalesce(v_account."low_threshold", 0) > 0 and v_balance < coalesce(v_account."low_threshold", 0),
    'periodStart', v_window.starts_at,
    'periodEnd', v_window.ends_at,
    'allowance', case when v_allowance.amount is null then null else jsonb_build_object(
      'amount', v_allowance.amount::text,
      'period', v_allowance.period,
      'remaining', coalesce(v_pending.amount, (
        select sum(x."remaining") from "better_supabase"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'allowance' and x."period_starts_at" = v_window.starts_at
          and x."status" in ('active', 'exhausted')
      ), 0)::text) end,
    'grants', coalesce((
      select jsonb_agg(item order by sort_expires nulls last, sort_created)
      from (
        select jsonb_build_object('id', x."id", 'kind', x."kind", 'amount', x."amount"::text, 'remaining', x."remaining"::text,
            'expiresAt', x."expires_at", 'reason', x."reason", 'createdAt', x."created_at") as item,
          x."expires_at" as sort_expires, x."created_at" as sort_created
        from "better_supabase"."credit_grants" x
        where x."tenant_id" = credit_balance.tenant and x."status" = 'active' and x."remaining" > 0
          and (x."expires_at" is null or x."expires_at" > now())
        union all
        select jsonb_build_object('id', null, 'kind', 'allowance', 'amount', v_pending.amount::text, 'remaining', v_pending.amount::text,
            'expiresAt', v_pending.ends_at, 'reason', null, 'createdAt', v_pending.starts_at), v_pending.ends_at, v_pending.starts_at
        where v_pending.amount is not null
      ) held
    ), '[]'::jsonb),
    'meters', coalesce((
      select jsonb_agg(jsonb_build_object('meter', u.meter, 'quantity', u.quantity::text, 'credits', u.credits::text,
          'unit', coalesce(rc."unit", "better_supabase"."usage_meters"() -> u.meter ->> 'unit'),
          'label', coalesce(rc."label", "better_supabase"."usage_meters"() -> u.meter ->> 'label')) order by u.credits desc, u.meter)
      from (
        select x."meter" as meter, sum(x."quantity") as quantity, -sum(x."amount") as credits
        from "better_supabase"."credit_transactions" x
        where x."tenant_id" = credit_balance.tenant and x."kind" = 'consume' and x."created_at" >= v_window.starts_at
        group by x."meter"
      ) u
      left join "better_supabase"."credit_rates" rc on rc."meter" = u.meter
    ), '[]'::jsonb),
    'used', coalesce((
      select -sum(x."amount") from "better_supabase"."credit_transactions" x
      where x."tenant_id" = credit_balance.tenant and x."kind" in ('consume', 'adjust') and x."created_at" >= v_window.starts_at
    ), 0)::text
  );
end;
$$;
revoke execute on function "better_supabase"."credit_balance"(uuid) from public, anon;
grant execute on function "better_supabase"."credit_balance"(uuid) to authenticated, service_role;

-- Prices actions ([{ meter, quantity }]) before running them: the lines and
-- total, the balance, what it would be after, and status: ok, low (after
-- falls under the low-balance threshold) or insufficient (more than the
-- balance). Needs credits.read.
create or replace function "better_supabase"."estimate_credits"(tenant uuid, actions jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_price jsonb;
  v_total numeric;
  v_balance numeric;
  v_threshold numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', estimate_credits.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_balance := "better_supabase"."credit_available"(estimate_credits.tenant);
  select x."low_threshold" into v_threshold from "better_supabase"."credit_accounts" x where x."tenant_id" = estimate_credits.tenant;
  v_threshold := coalesce(v_threshold, 0);
  return v_price || jsonb_build_object(
    'balance', v_balance::text,
    'after', greatest(v_balance - v_total, 0)::text,
    'shortfall', greatest(v_total - v_balance, 0)::text,
    'threshold', v_threshold::text,
    'status', case when v_total > v_balance then 'insufficient'
      when v_threshold > 0 and v_balance - v_total < v_threshold then 'low' else 'ok' end
  );
end;
$$;
revoke execute on function "better_supabase"."estimate_credits"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."estimate_credits"(uuid, jsonb) to authenticated, service_role;

-- Records actions ([{ meter, quantity }]) on their usage meters and pays for
-- them in credits, all or none. With enforce, a balance short of the total
-- raises quota_exceeded first and records nothing. idempotency_key is per
-- call: a repeat records and charges nothing. Needs usage.record.
create or replace function "better_supabase"."spend_credits"(
  tenant uuid,
  actions jsonb,
  idempotency_key text default null,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_price jsonb;
  v_total numeric;
  v_avail numeric;
  v_outcome jsonb;
  v_reset timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', spend_credits.tenant, 'usage.record'), false)) then
    raise exception 'not allowed to record usage in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(spend_credits.tenant);
  perform "better_supabase"."credit_sync"(spend_credits.tenant);
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if true and v_total > v_avail and not (idempotency_key is not null and exists (
    select 1 from "better_supabase"."usage_events" e
    where e."tenant_id" = spend_credits.tenant
      and e."idempotency_key" = spend_credits.idempotency_key || ':' || (actions -> 0 ->> 'meter')
  )) then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(spend_credits.tenant) al,
      lateral "better_supabase"."usage_window"(spend_credits.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', v_total, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', 'credits',
        'limit', v_avail,
        'required', v_total,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  v_outcome := "better_supabase"."record_usage_batch"(spend_credits.tenant, actions, idempotency_key, false, source, metadata, actor);
  return v_price || jsonb_build_object(
    'recorded', coalesce((v_outcome ->> 'recorded')::boolean, false),
    'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."tenant_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text
  );
end;
$$;
revoke execute on function "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) to authenticated, service_role;

-- Grants credits to tenant: item { kind: top_up or adjustment, amount,
-- expiresAt, reason (required for an adjustment), referenceType,
-- referenceId, requestKey (a repeat returns the first grant) }. For the
-- service role (a payment webhook, a job) or platform staff with
-- credits.grant.
create or replace function "better_supabase"."grant_credits"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_kind text := coalesce(nullif(item ->> 'kind', ''), 'top_up');
  v_amount numeric := (item ->> 'amount')::numeric;
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_reason text := nullif(trim(item ->> 'reason'), '');
  v_key text := nullif(item ->> 'requestKey', '');
  v_id uuid;
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff grant credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if v_key is not null then
    select * into v_grant from "better_supabase"."credit_grants" x where x."tenant_id" = grant_credits.tenant and x."request_key" = v_key;
    if found then
      return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
    end if;
  end if;
  if v_kind not in ('top_up', 'adjustment') then
    raise exception 'kind must be top_up or adjustment; allowances come from set_credit_allowance' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_amount is null or v_amount <= 0 then
    raise exception 'amount must be above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_kind = 'adjustment' and v_reason is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_expires is not null and v_expires <= now() then
    raise exception 'expiresAt must be in the future' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(grant_credits.tenant);
  perform "better_supabase"."credit_sync"(grant_credits.tenant);
  v_id := "better_supabase"."credit_grant_add"(grant_credits.tenant, v_kind, round(ceil((v_amount) * 100) / 100, 2), v_expires, null, v_reason,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), v_key);
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = v_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
    raise exception 'a grant needs an amount above zero and a valid expiresAt' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."grant_credits"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."grant_credits"(uuid, jsonb) to authenticated, service_role;

-- Corrects tenant's balance by amount with a reason: above zero grants an
-- adjustment, below zero takes credits away, expiring first, and never below
-- zero. request_key makes a repeat return the first result. Service role or
-- platform staff with credits.grant.
create or replace function "better_supabase"."adjust_credits"(tenant uuid, amount numeric, reason text, request_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff adjust credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if nullif(trim(adjust_credits.reason), '') is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount is null or adjust_credits.amount = 0 then
    raise exception 'amount must not be zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount > 0 then
    return "better_supabase"."grant_credits"(adjust_credits.tenant, jsonb_build_object('kind', 'adjustment', 'amount', adjust_credits.amount,
      'reason', adjust_credits.reason, 'requestKey', adjust_credits.request_key));
  end if;
  if adjust_credits.request_key is not null then
    select * into v_tx from "better_supabase"."credit_transactions" x where x."tenant_id" = adjust_credits.tenant and x."request_key" = adjust_credits.request_key;
    if found then
      return jsonb_build_object('transaction', jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."tenant_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at"), 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
    end if;
  end if;
  perform "better_supabase"."credit_lock"(adjust_credits.tenant);
  perform "better_supabase"."credit_sync"(adjust_credits.tenant);
  v_out := "better_supabase"."credit_debit"(adjust_credits.tenant, round(ceil((-adjust_credits.amount) * 100) / 100, 2), null, null, 'adjust', trim(adjust_credits.reason), adjust_credits.request_key, true);
  return jsonb_build_object('transaction', v_out, 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
end;
$$;
revoke execute on function "better_supabase"."adjust_credits"(uuid, numeric, text, text) from public, anon;
grant execute on function "better_supabase"."adjust_credits"(uuid, numeric, text, text) to authenticated, service_role;

-- Revokes a grant, such as a refunded top-up: what is left of it leaves the
-- balance. Service role or platform staff with credits.grant.
create or replace function "better_supabase"."revoke_credit_grant"(grant_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff revoke credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  if not found then
    raise exception 'no such credit grant' using errcode = 'P0002', hint = 'CREDITS_NOT_FOUND';
  end if;
  perform "better_supabase"."credit_lock"(v_grant."tenant_id");
  perform "better_supabase"."credit_grant_close"(v_grant."id", 'revoked', nullif(trim(revoke_credit_grant.reason), ''));
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."tenant_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(v_grant."tenant_id")::text);
end;
$$;
revoke execute on function "better_supabase"."revoke_credit_grant"(uuid, text) from public, anon;
grant execute on function "better_supabase"."revoke_credit_grant"(uuid, text) to authenticated, service_role;

-- The job that expires grants past their date, up to max_rows tenants a
-- run, and returns how many grants it expired. Reads already leave expired
-- grants out; the job writes their expire transactions and events.
create or replace function "better_supabase"."expire_credits"(max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_count integer := 0;
  v_before integer;
begin
  for v_tenant in
    select distinct x."tenant_id" from "better_supabase"."credit_grants" x
    where x."status" = 'active' and x."expires_at" <= now()
    limit greatest(coalesce(max_rows, 500), 1)
  loop
    select count(*) into v_before from "better_supabase"."credit_grants" x
      where x."tenant_id" = v_tenant and x."status" = 'active' and x."expires_at" <= now();
    perform "better_supabase"."credit_lock"(v_tenant);
    perform "better_supabase"."credit_sync"(v_tenant);
    v_count := v_count + v_before;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_credits"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."expire_credits"(integer) to service_role;

-- Tenant's grants, newest first: the active ones, or all with
-- include_closed. Needs credits.read.
create or replace function "better_supabase"."list_credit_grants"(tenant uuid, include_closed boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_grants.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'remaining', x."remaining"::text, 'expiresAt', x."expires_at", 'periodStart', x."period_starts_at", 'status', x."status",
      'reason', x."reason", 'referenceType', x."reference_type", 'referenceId', x."reference_id", 'createdBy', x."created_by",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from "better_supabase"."credit_grants" x
    where x."tenant_id" = list_credit_grants.tenant
      and (coalesce(list_credit_grants.include_closed, false) or x."status" = 'active')
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_grants"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_credit_grants"(uuid, boolean) to authenticated, service_role;

-- Tenant's credit history, newest first: grants, consumption, adjustments,
-- expiries and revocations, max_rows at a time (default 50, at most 500),
-- before a time for the next page. Needs credits.read.
create or replace function "better_supabase"."list_credit_transactions"(tenant uuid, max_rows integer default 50, before timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_transactions.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'kind', x."kind", 'amount', x."amount"::text,
      'uncovered', x."uncovered"::text, 'grantId', x."grant_id", 'meter', x."meter", 'quantity', x."quantity"::text,
      'slices', x."slices", 'balanceAfter', x."balance_after"::text, 'reason', x."reason", 'actorId', x."actor_id",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."credit_transactions" y
      where y."tenant_id" = list_credit_transactions.tenant
        and (list_credit_transactions.before is null or y."created_at" < list_credit_transactions.before)
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_credit_transactions.max_rows, 50), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_transactions"(uuid, integer, timestamptz) from public, anon;
grant execute on function "better_supabase"."list_credit_transactions"(uuid, integer, timestamptz) to authenticated, service_role;

-- Sets the balance under which tenant's credit managers are notified; null
-- goes back to the module's lowBalance option. Needs credits.manage.
create or replace function "better_supabase"."set_credit_threshold"(tenant uuid, threshold numeric, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_credit_threshold.tenant, 'credits.manage'), false)) then
    raise exception 'not allowed to manage credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_threshold.threshold < 0 then
    raise exception 'threshold must be zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_accounts" x where x."tenant_id" = set_credit_threshold.tenant for update;
  if set_credit_threshold.expected_version is not null and found and v_seen is distinct from set_credit_threshold.expected_version then
    raise exception 'the credit account changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_accounts" as x ("tenant_id", "low_threshold") values (set_credit_threshold.tenant, set_credit_threshold.threshold)
  on conflict ("tenant_id") do update set "low_threshold" = excluded."low_threshold", "low_notified_at" = null, "updated_at" = now()
  returning * into v_account;
  null;
  perform "better_supabase"."credit_low_check"(set_credit_threshold.tenant);
  return jsonb_build_object('organizationId', set_credit_threshold.tenant, 'threshold', coalesce(v_account."low_threshold", 0)::text,
    'balance', "better_supabase"."credit_available"(set_credit_threshold.tenant)::text, 'updatedAt', v_account."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_credit_threshold"(uuid, numeric, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_threshold"(uuid, numeric, timestamptz) to authenticated, service_role;


-- Sets what one use of meter costs: credits per "per" units (default 1),
-- with an optional unit and label for price lists. A meter outside the
-- usage meter catalog is refused when the catalog lists any. expected_version
-- is the rate's updatedAt as the caller read it: a rate changed since is
-- refused with STALE_WRITE. Service role or platform staff with credits.grant.
create or replace function "better_supabase"."set_credit_rate"(meter text, credits numeric, per numeric default 1, unit text default null, label text default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_new boolean;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_rate.credits is null or set_credit_rate.credits < 0 or coalesce(set_credit_rate.per, 1) <= 0 then
    raise exception 'credits must be zero or more and per above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if "better_supabase"."usage_meters"() <> '{}'::jsonb and not ("better_supabase"."usage_meters"() ? set_credit_rate.meter) then
    raise exception 'the meter is not in the usage meter catalog' using errcode = '22023', hint = 'CREDITS_METER_UNKNOWN';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_rates" x where x."meter" = set_credit_rate.meter for update;
  v_new := not found;
  if set_credit_rate.expected_version is not null and not v_new and v_seen is distinct from set_credit_rate.expected_version then
    raise exception 'the credit rate changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_rates" as x ("meter", "credits", "per", "unit", "label")
  values (set_credit_rate.meter, set_credit_rate.credits, coalesce(set_credit_rate.per, 1), set_credit_rate.unit, set_credit_rate.label)
  on conflict ("meter") do update set "credits" = excluded."credits", "per" = excluded."per",
    "unit" = excluded."unit", "label" = excluded."label", "updated_at" = now()
  returning * into v_rate;
  if v_new then
    null;
  else
    null;
  end if;
  return jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text,
      'unit', coalesce(v_rate."unit", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'unit'),
      'label', coalesce(v_rate."label", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'label'), 'updatedAt', v_rate."updated_at");
exception
  when check_violation then
    raise exception 'a meter is lowercase letters, digits and . _ : -, and a unit or label is short text' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) to authenticated, service_role;

-- Removes meter from the rate card: its usage costs nothing from then on.
-- Service role or platform staff with credits.grant.
create or replace function "better_supabase"."delete_credit_rate"(meter text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_rates" x where x."meter" = delete_credit_rate.meter returning * into v_rate;
  if v_rate."meter" is null then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_credit_rate"(text) from public, anon;
grant execute on function "better_supabase"."delete_credit_rate"(text) to authenticated, service_role;

-- The rate card, by meter, with each meter's unit and label. Every signed-in
-- user may read it.
create or replace function "better_supabase"."list_credit_rates"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('meter', x."meter", 'credits', x."credits"::text, 'per', x."per"::text,
      'unit', coalesce(x."unit", "better_supabase"."usage_meters"() -> x."meter" ->> 'unit'),
      'label', coalesce(x."label", "better_supabase"."usage_meters"() -> x."meter" ->> 'label'), 'updatedAt', x."updated_at") order by x."meter"), '[]'::jsonb) from "better_supabase"."credit_rates" x
$$;
revoke execute on function "better_supabase"."list_credit_rates"() from public, anon;
grant execute on function "better_supabase"."list_credit_rates"() to authenticated, service_role;

-- Sets the credits plan grants each period (day, week, month, year or
-- billing, the subscription's period), or with tenant set, that tenant's own
-- allowance (plan names it). A change applies from the next period.
-- expected_version is the allowance's updatedAt as the caller read it: one
-- changed since is refused with STALE_WRITE. Service role or platform staff
-- with credits.grant.
create or replace function "better_supabase"."set_credit_allowance"(tenant uuid, plan text, amount numeric, period text default 'billing', expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
  v_new boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_allowance.amount is null or set_credit_allowance.amount <= 0
    or coalesce(set_credit_allowance.period, 'billing') not in ('day', 'week', 'month', 'year', 'billing') then
    raise exception 'an allowance needs an amount above zero and a period of day, week, month, year or billing' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select * into v_row from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = set_credit_allowance.tenant or (x."tenant_id" is null and set_credit_allowance.tenant is null))
      and x."plan" = set_credit_allowance.plan
    for update;
  v_new := not found;
  if set_credit_allowance.expected_version is not null and not v_new
    and v_row."updated_at" is distinct from set_credit_allowance.expected_version then
    raise exception 'the credit allowance changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_new then
    insert into "better_supabase"."credit_allowances" ("tenant_id", "plan", "amount", "period")
    values (set_credit_allowance.tenant, set_credit_allowance.plan, set_credit_allowance.amount, coalesce(set_credit_allowance.period, 'billing'))
    returning * into v_row;
    null;
  else
    update "better_supabase"."credit_allowances" x set "amount" = set_credit_allowance.amount, "period" = coalesce(set_credit_allowance.period, 'billing'),
      "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'plan', v_row."plan", 'amount', v_row."amount"::text,
      'period', v_row."period", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when check_violation then
    raise exception 'a plan is 1 to 100 characters' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) to authenticated, service_role;

-- Removes an allowance; grants already made stay until they expire. Service
-- role or platform staff with credits.grant.
create or replace function "better_supabase"."delete_credit_allowance"(tenant uuid, plan text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_allowances" x
    where (x."tenant_id" = delete_credit_allowance.tenant or (x."tenant_id" is null and delete_credit_allowance.tenant is null))
      and x."plan" = delete_credit_allowance.plan
    returning * into v_row;
  if v_row."id" is null then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_credit_allowance"(uuid, text) from public, anon;
grant execute on function "better_supabase"."delete_credit_allowance"(uuid, text) to authenticated, service_role;

-- The allowances: every plan's and every tenant's, or with tenant set, the
-- plans' and that tenant's own. Service role or platform staff with
-- credits.grant.
create or replace function "better_supabase"."list_credit_allowances"(tenant uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff read credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'plan', x."plan", 'amount', x."amount"::text,
      'period', x."period", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."tenant_id" nulls first, x."plan")
    from "better_supabase"."credit_allowances" x
    where list_credit_allowances.tenant is null or x."tenant_id" is null or x."tenant_id" = list_credit_allowances.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_allowances"(uuid) from public, anon;
grant execute on function "better_supabase"."list_credit_allowances"(uuid) to authenticated, service_role;

-- Pays for usage in credits: an increase of a usage counter on a meter with
-- a rate debits what it costs, rounded up, from the tenant's grants.
create or replace function "better_supabase"."credit_usage_consume"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_delta numeric;
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_cost numeric;
begin
  v_delta := new."value" - case when tg_op = 'UPDATE' then old."value" else 0 end;
  if v_delta <= 0 then
    return null;
  end if;
  select * into v_rate from "better_supabase"."credit_rates" x where x."meter" = new."meter";
  if not found then
    return null;
  end if;
  v_cost := round(ceil(v_delta * v_rate."credits" / v_rate."per" * 100) / 100, 2);
  if v_cost <= 0 then
    return null;
  end if;
  perform "better_supabase"."credit_lock"(new."tenant_id");
  perform "better_supabase"."credit_sync"(new."tenant_id");
  perform "better_supabase"."credit_debit"(new."tenant_id", v_cost, new."meter", v_delta, 'consume', null, null, true);
  return null;
end;
$$;
revoke execute on function "better_supabase"."credit_usage_consume"() from public, anon, authenticated;
-- No column list: a trigger on a column blocks the usage block from changing that column's type.
-- The function returns early when the value did not grow.

create trigger "bsb_credit_usage_consume" after insert or update on "better_supabase"."usage_counters"
  for each row execute function "better_supabase"."credit_usage_consume"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."credit_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."credit_grants" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_grants" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_grants" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_grants" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."credit_transactions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_transactions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_transactions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_transactions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."credit_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."credit_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."credit_allowances"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What credits declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_credits"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"credits","level":4,"operations":{"read":"credits.read","manage":"credits.manage","grant":"credits.grant"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_credits"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_credits"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block-data credits
-- @bsb-hash sha256:b011fc86bc90099f21db6bd8afa3987cc97945e971640b2440ad890306c213ab
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('credits', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block credits@1 managed
-- @bsb-hash sha256:0f0d003f1ade58ef10dee60e735ebb3378e1a967590a6e22f4089d4d002debc6
-- A credit balance per tenant: plan allowances that reset each period, top-up packs with or without an expiry and manual adjustments, spent expiring first by usage on metered actions at a rate card's price, with estimates before an action, a balance broken down by grant and meter, a history, low-balance notices and quota_exceeded when the balance is short.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Credits per tenant: grants from a plan allowance, top-up packs and manual
-- adjustments, spent expiring first by usage recorded on metered actions at
-- the rate card's price, with estimates, a balance and low-balance notices.

-- One row per tenant that has used credits: the low-balance threshold and
-- when the last low-balance notice went out. Debits lock this row, so two
-- calls cannot both spend the last credits.
create table "better_supabase"."credit_accounts" (
  "org_id" uuid primary key,
  "low_threshold" numeric constraint bsb_credit_accounts_low_threshold_check check ("low_threshold" is null or "low_threshold" >= 0),
  "low_notified_at" timestamptz,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."credit_accounts" enable row level security;
revoke all on "better_supabase"."credit_accounts" from public, anon, authenticated;
grant select on "better_supabase"."credit_accounts" to authenticated;
grant all on "better_supabase"."credit_accounts" to service_role;
create policy bsb_credit_accounts_read on "better_supabase"."credit_accounts"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- Credits a tenant holds: a plan's allowance for one period, a top-up pack
-- or a manual adjustment. The balance is the remaining of the active grants
-- that have not expired; debits take the grant that expires first.
create table "better_supabase"."credit_grants" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "kind" text not null constraint bsb_credit_grants_kind_check check ("kind" in ('allowance', 'top_up', 'adjustment')),
  "amount" numeric not null constraint bsb_credit_grants_amount_check check ("amount" > 0),
  "remaining" numeric not null constraint bsb_credit_grants_remaining_check check ("remaining" >= 0),
  "expires_at" timestamptz,
  "period_starts_at" timestamptz,
  "status" text not null default 'active' constraint bsb_credit_grants_status_check check ("status" in ('active', 'exhausted', 'expired', 'revoked')),
  "reason" text constraint bsb_credit_grants_reason_check check ("reason" is null or length("reason") <= 2000),
  "reference_type" text constraint bsb_credit_grants_reference_type_check check ("reference_type" is null or length("reference_type") <= 100),
  "reference_id" text constraint bsb_credit_grants_reference_id_check check ("reference_id" is null or length("reference_id") <= 200),
  "request_key" text constraint bsb_credit_grants_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_credit_grants_check check ("remaining" <= "amount"),
  constraint bsb_credit_grants_check1 check (("kind" = 'allowance') = ("period_starts_at" is not null)),
  constraint bsb_credit_grants_check2 check ("kind" <> 'adjustment' or "reason" is not null)
);
create index "credit_grants_spend_idx" on "better_supabase"."credit_grants" ("org_id", "expires_at") where "status" = 'active';
create index "credit_grants_tenant_idx" on "better_supabase"."credit_grants" ("org_id", "created_at" desc);
create index "credit_grants_expiry_idx" on "better_supabase"."credit_grants" ("expires_at") where "status" = 'active' and "expires_at" is not null;
create unique index "credit_grants_period_key" on "better_supabase"."credit_grants" ("org_id", "period_starts_at") where "kind" = 'allowance';
create unique index "credit_grants_request_key" on "better_supabase"."credit_grants" ("org_id", "request_key") where "request_key" is not null;
alter table "better_supabase"."credit_grants" enable row level security;
revoke all on "better_supabase"."credit_grants" from public, anon, authenticated;
grant select on "better_supabase"."credit_grants" to authenticated;
grant all on "better_supabase"."credit_grants" to service_role;
create policy bsb_credit_grants_read on "better_supabase"."credit_grants"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The append-only history of a tenant's credits. amount is signed: a grant
-- adds, a consume, adjust, expire or revoke takes away. A debit that spans
-- several grants is one row, with the grants it took from in slices.
create table "better_supabase"."credit_transactions" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "kind" text not null constraint bsb_credit_transactions_kind_check check ("kind" in ('grant', 'consume', 'adjust', 'expire', 'revoke')),
  "amount" numeric not null,
  "uncovered" numeric not null default 0 constraint bsb_credit_transactions_uncovered_check check ("uncovered" >= 0),
  "grant_id" uuid references "better_supabase"."credit_grants" ("id") on delete cascade,
  "meter" text,
  "quantity" numeric,
  "slices" jsonb not null default '[]'::jsonb,
  "balance_after" numeric not null default 0,
  "reason" text constraint bsb_credit_transactions_reason_check check ("reason" is null or length("reason") <= 2000),
  "request_key" text constraint bsb_credit_transactions_request_key_check check ("request_key" is null or length("request_key") <= 200),
  "actor_id" uuid,
  "created_at" timestamptz not null default clock_timestamp()
);
create index "credit_transactions_tenant_idx" on "better_supabase"."credit_transactions" ("org_id", "created_at" desc);
create index "credit_transactions_grant_idx" on "better_supabase"."credit_transactions" ("grant_id") where "grant_id" is not null;
create unique index "credit_transactions_request_key" on "better_supabase"."credit_transactions" ("org_id", "request_key") where "request_key" is not null;
alter table "better_supabase"."credit_transactions" enable row level security;
revoke all on "better_supabase"."credit_transactions" from public, anon, authenticated;
grant select on "better_supabase"."credit_transactions" to authenticated;
grant all on "better_supabase"."credit_transactions" to service_role;
create policy bsb_credit_transactions_read on "better_supabase"."credit_transactions"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))));

-- The rate card: what one use of a usage meter costs. credits are charged
-- per "per" units, so 1 credit per 1000 tokens is credits 1, per 1000.
-- Every signed-in user may read it, so an app can show prices up front.
create table "better_supabase"."credit_rates" (
  "meter" text primary key constraint bsb_credit_rates_meter_check check ("meter" ~ '^[a-z][a-z0-9_.:-]{0,99}$'),
  "credits" numeric not null constraint bsb_credit_rates_credits_check check ("credits" >= 0),
  "per" numeric not null default 1 constraint bsb_credit_rates_per_check check ("per" > 0),
  "unit" text constraint bsb_credit_rates_unit_check check ("unit" is null or length("unit") <= 40),
  "label" text constraint bsb_credit_rates_label_check check ("label" is null or length("label") <= 200),
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."credit_rates" enable row level security;
revoke all on "better_supabase"."credit_rates" from public, anon, authenticated;
grant select on "better_supabase"."credit_rates" to authenticated;
grant all on "better_supabase"."credit_rates" to service_role;
create policy bsb_credit_rates_read on "better_supabase"."credit_rates"
  for select to authenticated
  using (true);

-- The credits each plan grants per period, or one tenant's own allowance.
-- plan '*' applies to every tenant; a tenant's row wins over its plans.
create table "better_supabase"."credit_allowances" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid,
  "plan" text not null constraint bsb_credit_allowances_plan_check check (length("plan") >= 1 and length("plan") <= 100),
  "amount" numeric not null constraint bsb_credit_allowances_amount_check check ("amount" > 0),
  "period" text not null default 'billing' constraint bsb_credit_allowances_period_check check ("period" in ('day', 'week', 'month', 'year', 'billing')),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("org_id", "plan")
);
create index "credit_allowances_tenant_idx" on "better_supabase"."credit_allowances" ("org_id");
alter table "better_supabase"."credit_allowances" enable row level security;
revoke all on "better_supabase"."credit_allowances" from public, anon, authenticated;
grant all on "better_supabase"."credit_allowances" to service_role;

-- The tenant's account row, created on first use and locked for the rest of
-- the transaction, so debits on one tenant run one at a time. Internal.
create or replace function "better_supabase"."credit_lock"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into "better_supabase"."credit_accounts" ("org_id") values (credit_lock.tenant) on conflict do nothing;
  perform 1 from "better_supabase"."credit_accounts" x where x."org_id" = credit_lock.tenant for update;
end;
$$;
revoke execute on function "better_supabase"."credit_lock"(uuid) from public, anon, authenticated;

-- The allowance that applies to tenant: its own row, else the largest of its
-- plans' rows (plan '*' for every tenant). No row without an allowance.
create or replace function "better_supabase"."credit_allowance_for"(tenant uuid)
returns table (amount numeric, period text)
language sql
stable
security definer
set search_path = ''
as $$
  select x."amount", x."period" from "better_supabase"."credit_allowances" x
  where x."org_id" = credit_allowance_for.tenant
     or (x."org_id" is null and (x."plan" = '*'))
  order by (x."org_id" is not null) desc, x."amount" desc
  limit 1
$$;
revoke execute on function "better_supabase"."credit_allowance_for"(uuid) from public, anon, authenticated;

-- The allowance of the current period that no grant holds yet: amount and
-- window. Reads show it as part of the balance before the first debit of the
-- period writes its grant. Internal.
create or replace function "better_supabase"."credit_pending_allowance"(tenant uuid)
returns table (amount numeric, starts_at timestamptz, ends_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select al.amount, win.starts_at, win.ends_at
  from "better_supabase"."credit_allowance_for"(credit_pending_allowance.tenant) al,
    lateral "better_supabase"."usage_window"(credit_pending_allowance.tenant, al.period) win
  where not exists (
    select 1 from "better_supabase"."credit_grants" x
    where x."org_id" = credit_pending_allowance.tenant and x."kind" = 'allowance' and x."period_starts_at" = win.starts_at
  )
$$;
revoke execute on function "better_supabase"."credit_pending_allowance"(uuid) from public, anon, authenticated;

-- What tenant can spend now, the pending allowance included. Internal.
create or replace function "better_supabase"."credit_available"(tenant uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."org_id" = credit_available.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))
    + coalesce((select p.amount from "better_supabase"."credit_pending_allowance"(credit_available.tenant) p), 0)
$$;
revoke execute on function "better_supabase"."credit_available"(uuid) from public, anon, authenticated;

-- Writes a grant with its transaction, ledger posting and event, and clears a
-- low-balance notice once the balance is back over the threshold. Internal.
create or replace function "better_supabase"."credit_grant_add"(
  tenant uuid,
  kind text,
  amount numeric,
  expires_at timestamptz,
  period_start timestamptz,
  reason text,
  reference_type text,
  reference_id text,
  request_key text,
  fields jsonb default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx uuid;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_grant_create"(uuid, text, numeric)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::numeric)', v_hook::oid::regproc)
        using credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount;
    end if;
  end;
  insert into "better_supabase"."credit_grants" ("org_id", "kind", "amount", "remaining", "expires_at", "period_starts_at", "reason",
    "reference_type", "reference_id", "request_key", "created_by")
  values (credit_grant_add.tenant, credit_grant_add.kind, credit_grant_add.amount, credit_grant_add.amount, credit_grant_add.expires_at,
    credit_grant_add.period_start, credit_grant_add.reason, credit_grant_add.reference_type, credit_grant_add.reference_id,
    credit_grant_add.request_key, auth.uid())
  returning * into v_grant;
  insert into "better_supabase"."credit_transactions" ("org_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
  values (credit_grant_add.tenant, 'grant', credit_grant_add.amount, v_grant."id", (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."org_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_add.reason, auth.uid())
  returning "id" into v_tx;
  null;
  null;
  update "better_supabase"."credit_accounts" x set "low_notified_at" = null, "updated_at" = now()
    where x."org_id" = credit_grant_add.tenant and x."low_notified_at" is not null
      and (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."org_id" = credit_grant_add.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())) >= coalesce(x."low_threshold", 0);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_grant_create"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_grant."id";
    end if;
  end;
  return v_grant."id";
end;
$$;
revoke execute on function "better_supabase"."credit_grant_add"(uuid, text, numeric, timestamptz, timestamptz, text, text, text, text, jsonb) from public, anon, authenticated;

-- Ends an active grant as expired or revoked: what is left of it leaves the
-- balance with an expire or revoke transaction. Internal.
create or replace function "better_supabase"."credit_grant_close"(grant_id uuid, status text, reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_left numeric;
  v_tx uuid;
begin
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = credit_grant_close.grant_id for update;
  if not found or v_grant."status" <> 'active' then
    return;
  end if;
  v_left := v_grant."remaining";
  update "better_supabase"."credit_grants" x set "remaining" = 0, "status" = credit_grant_close.status
    where x."id" = v_grant."id"
    returning * into v_grant;
  if v_left > 0 then
    insert into "better_supabase"."credit_transactions" ("org_id", "kind", "amount", "grant_id", "balance_after", "reason", "actor_id")
    values (v_grant."org_id", case when credit_grant_close.status = 'expired' then 'expire' else 'revoke' end, -v_left, v_grant."id",
      (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."org_id" = v_grant."org_id" and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_grant_close.reason, auth.uid())
    returning "id" into v_tx;
    null;
  end if;
  if credit_grant_close.status = 'expired' then
    null;
  else
    null;
  end if;
end;
$$;
revoke execute on function "better_supabase"."credit_grant_close"(uuid, text, text) from public, anon, authenticated;

-- Brings tenant's grants up to date under its lock: expires grants past
-- their date and writes the allowance grant of the current period. Internal.
create or replace function "better_supabase"."credit_sync"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_grant uuid;
  v_pending record;
begin
  for v_grant in
    select x."id" from "better_supabase"."credit_grants" x
    where x."org_id" = credit_sync.tenant and x."status" = 'active' and x."expires_at" <= now()
    order by x."expires_at"
  loop
    perform "better_supabase"."credit_grant_close"(v_grant, 'expired', null);
  end loop;
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_sync.tenant);
  if found and v_pending.amount > 0 and v_pending.ends_at > now() then
    perform "better_supabase"."credit_grant_add"(credit_sync.tenant, 'allowance', v_pending.amount, v_pending.ends_at, v_pending.starts_at,
      null, null, null, null, null);
  end if;
end;
$$;
revoke execute on function "better_supabase"."credit_sync"(uuid) from public, anon, authenticated;

-- Notifies the tenant's credit managers once when the balance falls under
-- the threshold; a grant that lifts it back over clears the notice. Internal.
create or replace function "better_supabase"."credit_low_check"(tenant uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_balance numeric;
  v_threshold numeric;
  v_now timestamptz := now();
  v_claims text;
begin
  select * into v_account from "better_supabase"."credit_accounts" x where x."org_id" = credit_low_check.tenant;
  v_threshold := coalesce(v_account."low_threshold", 0);
  v_balance := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."org_id" = credit_low_check.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if v_threshold <= 0 or v_balance >= v_threshold or v_account."low_notified_at" is not null then
    return;
  end if;
  update "better_supabase"."credit_accounts" x set "low_notified_at" = v_now where x."org_id" = credit_low_check.tenant
    returning * into v_account;
  null;
  null;
end;
$$;
revoke execute on function "better_supabase"."credit_low_check"(uuid) from public, anon, authenticated;

-- Takes amount from tenant's grants, the one that expires first first, as
-- one transaction. The caller holds the lock and has synced. With enforce, a
-- balance short of amount raises quota_exceeded (SQLSTATE BSQ29) and takes
-- nothing; without, the rest is kept as uncovered. Internal.
create or replace function "better_supabase"."credit_debit"(
  tenant uuid,
  amount numeric,
  meter text,
  quantity numeric,
  kind text,
  reason text,
  request_key text,
  enforce boolean
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_need numeric := credit_debit.amount;
  v_take numeric;
  v_avail numeric;
  v_slices jsonb := '[]'::jsonb;
  v_grant "better_supabase"."credit_grants"%rowtype;
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_reset timestamptz;
begin
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_credit_account_consume"(uuid, numeric, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::numeric, $3::text)', v_hook::oid::regproc)
        using credit_debit.tenant, credit_debit.amount, credit_debit.meter;
    end if;
  end;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."org_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if credit_debit.enforce and v_avail < credit_debit.amount then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(credit_debit.tenant) al,
      lateral "better_supabase"."usage_window"(credit_debit.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', credit_debit.amount, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', coalesce(credit_debit.meter, 'credits'),
        'limit', v_avail,
        'required', credit_debit.amount,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  for v_grant in
    select * from "better_supabase"."credit_grants" x
    where x."org_id" = credit_debit.tenant and x."status" = 'active' and x."remaining" > 0
      and (x."expires_at" is null or x."expires_at" > now())
    order by x."expires_at" asc nulls last, x."created_at", x."id"
    for update
  loop
    exit when v_need <= 0;
    v_take := least(v_need, v_grant."remaining");
    update "better_supabase"."credit_grants" x set "remaining" = x."remaining" - v_take,
        "status" = case when x."remaining" - v_take = 0 then 'exhausted' else x."status" end
      where x."id" = v_grant."id";
    v_slices := v_slices || jsonb_build_object('grantId', v_grant."id", 'amount', v_take::text);
    v_need := v_need - v_take;
  end loop;
  insert into "better_supabase"."credit_transactions" ("org_id", "kind", "amount", "uncovered", "meter", "quantity", "slices",
    "balance_after", "reason", "request_key", "actor_id")
  values (credit_debit.tenant, credit_debit.kind, -(credit_debit.amount - v_need), v_need, credit_debit.meter, credit_debit.quantity, v_slices,
    (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."org_id" = credit_debit.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now())), credit_debit.reason, credit_debit.request_key, auth.uid())
  returning * into v_tx;
  null;
  null;
  perform "better_supabase"."credit_low_check"(credit_debit.tenant);
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_credit_account_consume"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_tx."id";
    end if;
  end;
  return jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."org_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at");
end;
$$;
revoke execute on function "better_supabase"."credit_debit"(uuid, numeric, text, numeric, text, text, text, boolean) from public, anon, authenticated;

-- Prices actions ([{ meter, quantity }]) at the rate card: one line per
-- action, rounded up to the module's precision, and the total. A meter
-- without a rate costs nothing and has priced false. Internal.
create or replace function "better_supabase"."credit_price"(actions jsonb)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with line as (
    select e.n, e.value ->> 'meter' as action_meter, coalesce((e.value ->> 'quantity')::numeric, 1) as action_quantity,
      x."meter" as rate_meter, x."credits" as rate_credits, x."per" as rate_per, x."unit" as rate_unit, x."label" as rate_label
    from jsonb_array_elements(credit_price.actions) with ordinality as e(value, n)
    left join "better_supabase"."credit_rates" x on x."meter" = e.value ->> 'meter'
  ),
  priced as (
    select line.*, case when line.rate_meter is null then 0 else round(ceil((line.action_quantity * line.rate_credits / line.rate_per) * 100) / 100, 2) end as cost
    from line
  )
  select jsonb_build_object(
    'lines', coalesce(jsonb_agg(jsonb_build_object(
      'meter', p.action_meter, 'quantity', p.action_quantity::text,
      'unit', coalesce(p.rate_unit, "better_supabase"."usage_meters"() -> p.action_meter ->> 'unit'),
      'label', coalesce(p.rate_label, "better_supabase"."usage_meters"() -> p.action_meter ->> 'label'),
      'rate', p.rate_credits::text, 'per', p.rate_per::text, 'credits', p.cost::text, 'priced', p.rate_meter is not null
    ) order by p.n), '[]'::jsonb),
    'total', coalesce(sum(p.cost), 0)::text)
  from priced p
$$;
revoke execute on function "better_supabase"."credit_price"(jsonb) from public, anon, authenticated;

-- The balance of tenant: what can be spent now, the grants that hold it
-- (with the current period's allowance before its first use), the threshold,
-- and what each meter used in the current period. The period is the
-- allowance's, or the month without one. Needs credits.read.
create or replace function "better_supabase"."credit_balance"(tenant uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_allowance record;
  v_window record;
  v_pending record;
  v_balance numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', credit_balance.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_account from "better_supabase"."credit_accounts" x where x."org_id" = credit_balance.tenant;
  select * into v_allowance from "better_supabase"."credit_allowance_for"(credit_balance.tenant);
  select * into v_window from "better_supabase"."usage_window"(credit_balance.tenant, coalesce(v_allowance.period, 'month'));
  select * into v_pending from "better_supabase"."credit_pending_allowance"(credit_balance.tenant);
  v_balance := "better_supabase"."credit_available"(credit_balance.tenant);
  return jsonb_build_object(
    'organizationId', credit_balance.tenant,
    'balance', v_balance::text,
    'threshold', coalesce(v_account."low_threshold", 0)::text,
    'low', coalesce(v_account."low_threshold", 0) > 0 and v_balance < coalesce(v_account."low_threshold", 0),
    'periodStart', v_window.starts_at,
    'periodEnd', v_window.ends_at,
    'allowance', case when v_allowance.amount is null then null else jsonb_build_object(
      'amount', v_allowance.amount::text,
      'period', v_allowance.period,
      'remaining', coalesce(v_pending.amount, (
        select sum(x."remaining") from "better_supabase"."credit_grants" x
        where x."org_id" = credit_balance.tenant and x."kind" = 'allowance' and x."period_starts_at" = v_window.starts_at
          and x."status" in ('active', 'exhausted')
      ), 0)::text) end,
    'grants', coalesce((
      select jsonb_agg(item order by sort_expires nulls last, sort_created)
      from (
        select jsonb_build_object('id', x."id", 'kind', x."kind", 'amount', x."amount"::text, 'remaining', x."remaining"::text,
            'expiresAt', x."expires_at", 'reason', x."reason", 'createdAt', x."created_at") as item,
          x."expires_at" as sort_expires, x."created_at" as sort_created
        from "better_supabase"."credit_grants" x
        where x."org_id" = credit_balance.tenant and x."status" = 'active' and x."remaining" > 0
          and (x."expires_at" is null or x."expires_at" > now())
        union all
        select jsonb_build_object('id', null, 'kind', 'allowance', 'amount', v_pending.amount::text, 'remaining', v_pending.amount::text,
            'expiresAt', v_pending.ends_at, 'reason', null, 'createdAt', v_pending.starts_at), v_pending.ends_at, v_pending.starts_at
        where v_pending.amount is not null
      ) held
    ), '[]'::jsonb),
    'meters', coalesce((
      select jsonb_agg(jsonb_build_object('meter', u.meter, 'quantity', u.quantity::text, 'credits', u.credits::text,
          'unit', coalesce(rc."unit", "better_supabase"."usage_meters"() -> u.meter ->> 'unit'),
          'label', coalesce(rc."label", "better_supabase"."usage_meters"() -> u.meter ->> 'label')) order by u.credits desc, u.meter)
      from (
        select x."meter" as meter, sum(x."quantity") as quantity, -sum(x."amount") as credits
        from "better_supabase"."credit_transactions" x
        where x."org_id" = credit_balance.tenant and x."kind" = 'consume' and x."created_at" >= v_window.starts_at
        group by x."meter"
      ) u
      left join "better_supabase"."credit_rates" rc on rc."meter" = u.meter
    ), '[]'::jsonb),
    'used', coalesce((
      select -sum(x."amount") from "better_supabase"."credit_transactions" x
      where x."org_id" = credit_balance.tenant and x."kind" in ('consume', 'adjust') and x."created_at" >= v_window.starts_at
    ), 0)::text
  );
end;
$$;
revoke execute on function "better_supabase"."credit_balance"(uuid) from public, anon;
grant execute on function "better_supabase"."credit_balance"(uuid) to authenticated, service_role;

-- Prices actions ([{ meter, quantity }]) before running them: the lines and
-- total, the balance, what it would be after, and status: ok, low (after
-- falls under the low-balance threshold) or insufficient (more than the
-- balance). Needs credits.read.
create or replace function "better_supabase"."estimate_credits"(tenant uuid, actions jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_price jsonb;
  v_total numeric;
  v_balance numeric;
  v_threshold numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', estimate_credits.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_balance := "better_supabase"."credit_available"(estimate_credits.tenant);
  select x."low_threshold" into v_threshold from "better_supabase"."credit_accounts" x where x."org_id" = estimate_credits.tenant;
  v_threshold := coalesce(v_threshold, 0);
  return v_price || jsonb_build_object(
    'balance', v_balance::text,
    'after', greatest(v_balance - v_total, 0)::text,
    'shortfall', greatest(v_total - v_balance, 0)::text,
    'threshold', v_threshold::text,
    'status', case when v_total > v_balance then 'insufficient'
      when v_threshold > 0 and v_balance - v_total < v_threshold then 'low' else 'ok' end
  );
end;
$$;
revoke execute on function "better_supabase"."estimate_credits"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."estimate_credits"(uuid, jsonb) to authenticated, service_role;

-- Records actions ([{ meter, quantity }]) on their usage meters and pays for
-- them in credits, all or none. With enforce, a balance short of the total
-- raises quota_exceeded first and records nothing. idempotency_key is per
-- call: a repeat records and charges nothing. Needs usage.record.
create or replace function "better_supabase"."spend_credits"(
  tenant uuid,
  actions jsonb,
  idempotency_key text default null,
  source text default null,
  metadata jsonb default null,
  actor uuid default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_price jsonb;
  v_total numeric;
  v_avail numeric;
  v_outcome jsonb;
  v_reset timestamptz;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', spend_credits.tenant, 'usage.record'), false)) then
    raise exception 'not allowed to record usage in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if jsonb_typeof(actions) = 'string' then
    actions := (actions #>> '{}')::jsonb;
  end if;
  if jsonb_typeof(actions) is distinct from 'array' or jsonb_array_length(actions) = 0
    or exists (select 1 from jsonb_array_elements(actions) e(value)
      where jsonb_typeof(e.value -> 'meter') is distinct from 'string'
        or (e.value ? 'quantity' and (jsonb_typeof(e.value -> 'quantity') not in ('number', 'string') or (e.value ->> 'quantity')::numeric < 0))) then
    raise exception 'actions must be a non-empty array of { meter, quantity } with a quantity of zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(spend_credits.tenant);
  perform "better_supabase"."credit_sync"(spend_credits.tenant);
  v_price := "better_supabase"."credit_price"(actions);
  v_total := (v_price ->> 'total')::numeric;
  v_avail := (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."org_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()));
  if true and v_total > v_avail and not (idempotency_key is not null and exists (
    select 1 from "better_supabase"."usage_events" e
    where e."org_id" = spend_credits.tenant
      and e."idempotency_key" = spend_credits.idempotency_key || ':' || (actions -> 0 ->> 'meter')
  )) then
    select p.ends_at into v_reset from "better_supabase"."credit_allowance_for"(spend_credits.tenant) al,
      lateral "better_supabase"."usage_window"(spend_credits.tenant, al.period) p;
    raise exception 'Not enough credits: % needed, % left', v_total, v_avail using
      errcode = 'BSQ29',
      hint = 'CREDITS_INSUFFICIENT',
      detail = jsonb_strip_nulls(jsonb_build_object(
        'meter', 'credits',
        'limit', v_avail,
        'required', v_total,
        'retry_after', case when v_reset is null then null else greatest(1, ceil(extract(epoch from v_reset - now()))::integer) end
      ))::text;
  end if;
  v_outcome := "better_supabase"."record_usage_batch"(spend_credits.tenant, actions, idempotency_key, false, source, metadata, actor);
  return v_price || jsonb_build_object(
    'recorded', coalesce((v_outcome ->> 'recorded')::boolean, false),
    'balance', (select coalesce(sum(b."remaining"), 0) from "better_supabase"."credit_grants" b where b."org_id" = spend_credits.tenant and b."status" = 'active' and (b."expires_at" is null or b."expires_at" > now()))::text
  );
end;
$$;
revoke execute on function "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."spend_credits"(uuid, jsonb, text, text, jsonb, uuid) to authenticated, service_role;

-- Grants credits to tenant: item { kind: top_up or adjustment, amount,
-- expiresAt, reason (required for an adjustment), referenceType,
-- referenceId, requestKey (a repeat returns the first grant) }. For the
-- service role (a payment webhook, a job) or platform staff with
-- credits.grant.
create or replace function "better_supabase"."grant_credits"(tenant uuid, item jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_kind text := coalesce(nullif(item ->> 'kind', ''), 'top_up');
  v_amount numeric := (item ->> 'amount')::numeric;
  v_expires timestamptz := (item ->> 'expiresAt')::timestamptz;
  v_reason text := nullif(trim(item ->> 'reason'), '');
  v_key text := nullif(item ->> 'requestKey', '');
  v_id uuid;
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff grant credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if v_key is not null then
    select * into v_grant from "better_supabase"."credit_grants" x where x."org_id" = grant_credits.tenant and x."request_key" = v_key;
    if found then
      return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."org_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
    end if;
  end if;
  if v_kind not in ('top_up', 'adjustment') then
    raise exception 'kind must be top_up or adjustment; allowances come from set_credit_allowance' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_amount is null or v_amount <= 0 then
    raise exception 'amount must be above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_kind = 'adjustment' and v_reason is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if v_expires is not null and v_expires <= now() then
    raise exception 'expiresAt must be in the future' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  perform "better_supabase"."credit_lock"(grant_credits.tenant);
  perform "better_supabase"."credit_sync"(grant_credits.tenant);
  v_id := "better_supabase"."credit_grant_add"(grant_credits.tenant, v_kind, round(ceil((v_amount) * 100) / 100, 2), v_expires, null, v_reason,
    nullif(item ->> 'referenceType', ''), nullif(item ->> 'referenceId', ''), v_key);
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = v_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."org_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(grant_credits.tenant)::text);
exception
  when invalid_text_representation or numeric_value_out_of_range or datetime_field_overflow or invalid_datetime_format then
    raise exception 'a grant needs an amount above zero and a valid expiresAt' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."grant_credits"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."grant_credits"(uuid, jsonb) to authenticated, service_role;

-- Corrects tenant's balance by amount with a reason: above zero grants an
-- adjustment, below zero takes credits away, expiring first, and never below
-- zero. request_key makes a repeat return the first result. Service role or
-- platform staff with credits.grant.
create or replace function "better_supabase"."adjust_credits"(tenant uuid, amount numeric, reason text, request_key text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tx "better_supabase"."credit_transactions"%rowtype;
  v_out jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff adjust credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if nullif(trim(adjust_credits.reason), '') is null then
    raise exception 'an adjustment needs a reason' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount is null or adjust_credits.amount = 0 then
    raise exception 'amount must not be zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if adjust_credits.amount > 0 then
    return "better_supabase"."grant_credits"(adjust_credits.tenant, jsonb_build_object('kind', 'adjustment', 'amount', adjust_credits.amount,
      'reason', adjust_credits.reason, 'requestKey', adjust_credits.request_key));
  end if;
  if adjust_credits.request_key is not null then
    select * into v_tx from "better_supabase"."credit_transactions" x where x."org_id" = adjust_credits.tenant and x."request_key" = adjust_credits.request_key;
    if found then
      return jsonb_build_object('transaction', jsonb_build_object('id', v_tx."id", 'organizationId', v_tx."org_id", 'kind', v_tx."kind", 'amount', v_tx."amount"::text,
      'uncovered', v_tx."uncovered"::text, 'grantId', v_tx."grant_id", 'meter', v_tx."meter", 'quantity', v_tx."quantity"::text,
      'slices', v_tx."slices", 'balanceAfter', v_tx."balance_after"::text, 'reason', v_tx."reason", 'actorId', v_tx."actor_id",
      'createdAt', v_tx."created_at"), 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
    end if;
  end if;
  perform "better_supabase"."credit_lock"(adjust_credits.tenant);
  perform "better_supabase"."credit_sync"(adjust_credits.tenant);
  v_out := "better_supabase"."credit_debit"(adjust_credits.tenant, round(ceil((-adjust_credits.amount) * 100) / 100, 2), null, null, 'adjust', trim(adjust_credits.reason), adjust_credits.request_key, true);
  return jsonb_build_object('transaction', v_out, 'balance', "better_supabase"."credit_available"(adjust_credits.tenant)::text);
end;
$$;
revoke execute on function "better_supabase"."adjust_credits"(uuid, numeric, text, text) from public, anon;
grant execute on function "better_supabase"."adjust_credits"(uuid, numeric, text, text) to authenticated, service_role;

-- Revokes a grant, such as a refunded top-up: what is left of it leaves the
-- balance. Service role or platform staff with credits.grant.
create or replace function "better_supabase"."revoke_credit_grant"(grant_id uuid, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_grant "better_supabase"."credit_grants"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff revoke credits' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  if not found then
    raise exception 'no such credit grant' using errcode = 'P0002', hint = 'CREDITS_NOT_FOUND';
  end if;
  perform "better_supabase"."credit_lock"(v_grant."org_id");
  perform "better_supabase"."credit_grant_close"(v_grant."id", 'revoked', nullif(trim(revoke_credit_grant.reason), ''));
  select * into v_grant from "better_supabase"."credit_grants" x where x."id" = revoke_credit_grant.grant_id;
  return jsonb_build_object('grant', jsonb_build_object('id', v_grant."id", 'organizationId', v_grant."org_id", 'kind', v_grant."kind", 'amount', v_grant."amount"::text,
      'remaining', v_grant."remaining"::text, 'expiresAt', v_grant."expires_at", 'periodStart', v_grant."period_starts_at", 'status', v_grant."status",
      'reason', v_grant."reason", 'referenceType', v_grant."reference_type", 'referenceId', v_grant."reference_id", 'createdBy', v_grant."created_by",
      'createdAt', v_grant."created_at"), 'balance', "better_supabase"."credit_available"(v_grant."org_id")::text);
end;
$$;
revoke execute on function "better_supabase"."revoke_credit_grant"(uuid, text) from public, anon;
grant execute on function "better_supabase"."revoke_credit_grant"(uuid, text) to authenticated, service_role;

-- The job that expires grants past their date, up to max_rows tenants a
-- run, and returns how many grants it expired. Reads already leave expired
-- grants out; the job writes their expire transactions and events.
create or replace function "better_supabase"."expire_credits"(max_rows integer default 500)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_count integer := 0;
  v_before integer;
begin
  for v_tenant in
    select distinct x."org_id" from "better_supabase"."credit_grants" x
    where x."status" = 'active' and x."expires_at" <= now()
    limit greatest(coalesce(max_rows, 500), 1)
  loop
    select count(*) into v_before from "better_supabase"."credit_grants" x
      where x."org_id" = v_tenant and x."status" = 'active' and x."expires_at" <= now();
    perform "better_supabase"."credit_lock"(v_tenant);
    perform "better_supabase"."credit_sync"(v_tenant);
    v_count := v_count + v_before;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."expire_credits"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."expire_credits"(integer) to service_role;

-- Tenant's grants, newest first: the active ones, or all with
-- include_closed. Needs credits.read.
create or replace function "better_supabase"."list_credit_grants"(tenant uuid, include_closed boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_grants.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'kind', x."kind", 'amount', x."amount"::text,
      'remaining', x."remaining"::text, 'expiresAt', x."expires_at", 'periodStart', x."period_starts_at", 'status', x."status",
      'reason', x."reason", 'referenceType', x."reference_type", 'referenceId', x."reference_id", 'createdBy', x."created_by",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from "better_supabase"."credit_grants" x
    where x."org_id" = list_credit_grants.tenant
      and (coalesce(list_credit_grants.include_closed, false) or x."status" = 'active')
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_grants"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."list_credit_grants"(uuid, boolean) to authenticated, service_role;

-- Tenant's credit history, newest first: grants, consumption, adjustments,
-- expiries and revocations, max_rows at a time (default 50, at most 500),
-- before a time for the next page. Needs credits.read.
create or replace function "better_supabase"."list_credit_transactions"(tenant uuid, max_rows integer default 50, before timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_credit_transactions.tenant, 'credits.read'), false)) then
    raise exception 'not allowed to read credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'kind', x."kind", 'amount', x."amount"::text,
      'uncovered', x."uncovered"::text, 'grantId', x."grant_id", 'meter', x."meter", 'quantity', x."quantity"::text,
      'slices', x."slices", 'balanceAfter', x."balance_after"::text, 'reason', x."reason", 'actorId', x."actor_id",
      'createdAt', x."created_at") order by x."created_at" desc, x."id")
    from (
      select * from "better_supabase"."credit_transactions" y
      where y."org_id" = list_credit_transactions.tenant
        and (list_credit_transactions.before is null or y."created_at" < list_credit_transactions.before)
      order by y."created_at" desc, y."id"
      limit least(greatest(coalesce(list_credit_transactions.max_rows, 50), 1), 500)
    ) x
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_transactions"(uuid, integer, timestamptz) from public, anon;
grant execute on function "better_supabase"."list_credit_transactions"(uuid, integer, timestamptz) to authenticated, service_role;

-- Sets the balance under which tenant's credit managers are notified; null
-- goes back to the module's lowBalance option. Needs credits.manage.
create or replace function "better_supabase"."set_credit_threshold"(tenant uuid, threshold numeric, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account "better_supabase"."credit_accounts"%rowtype;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_credit_threshold.tenant, 'credits.manage'), false)) then
    raise exception 'not allowed to manage credits in this tenant' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_threshold.threshold < 0 then
    raise exception 'threshold must be zero or more' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_accounts" x where x."org_id" = set_credit_threshold.tenant for update;
  if set_credit_threshold.expected_version is not null and found and v_seen is distinct from set_credit_threshold.expected_version then
    raise exception 'the credit account changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_accounts" as x ("org_id", "low_threshold") values (set_credit_threshold.tenant, set_credit_threshold.threshold)
  on conflict ("org_id") do update set "low_threshold" = excluded."low_threshold", "low_notified_at" = null, "updated_at" = now()
  returning * into v_account;
  null;
  perform "better_supabase"."credit_low_check"(set_credit_threshold.tenant);
  return jsonb_build_object('organizationId', set_credit_threshold.tenant, 'threshold', coalesce(v_account."low_threshold", 0)::text,
    'balance', "better_supabase"."credit_available"(set_credit_threshold.tenant)::text, 'updatedAt', v_account."updated_at");
end;
$$;
revoke execute on function "better_supabase"."set_credit_threshold"(uuid, numeric, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_threshold"(uuid, numeric, timestamptz) to authenticated, service_role;


-- Sets what one use of meter costs: credits per "per" units (default 1),
-- with an optional unit and label for price lists. A meter outside the
-- usage meter catalog is refused when the catalog lists any. expected_version
-- is the rate's updatedAt as the caller read it: a rate changed since is
-- refused with STALE_WRITE. Service role or platform staff with credits.grant.
create or replace function "better_supabase"."set_credit_rate"(meter text, credits numeric, per numeric default 1, unit text default null, label text default null, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_new boolean;
  v_seen timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_rate.credits is null or set_credit_rate.credits < 0 or coalesce(set_credit_rate.per, 1) <= 0 then
    raise exception 'credits must be zero or more and per above zero' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  if "better_supabase"."usage_meters"() <> '{}'::jsonb and not ("better_supabase"."usage_meters"() ? set_credit_rate.meter) then
    raise exception 'the meter is not in the usage meter catalog' using errcode = '22023', hint = 'CREDITS_METER_UNKNOWN';
  end if;
  select x."updated_at" into v_seen from "better_supabase"."credit_rates" x where x."meter" = set_credit_rate.meter for update;
  v_new := not found;
  if set_credit_rate.expected_version is not null and not v_new and v_seen is distinct from set_credit_rate.expected_version then
    raise exception 'the credit rate changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  insert into "better_supabase"."credit_rates" as x ("meter", "credits", "per", "unit", "label")
  values (set_credit_rate.meter, set_credit_rate.credits, coalesce(set_credit_rate.per, 1), set_credit_rate.unit, set_credit_rate.label)
  on conflict ("meter") do update set "credits" = excluded."credits", "per" = excluded."per",
    "unit" = excluded."unit", "label" = excluded."label", "updated_at" = now()
  returning * into v_rate;
  if v_new then
    null;
  else
    null;
  end if;
  return jsonb_build_object('meter', v_rate."meter", 'credits', v_rate."credits"::text, 'per', v_rate."per"::text,
      'unit', coalesce(v_rate."unit", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'unit'),
      'label', coalesce(v_rate."label", "better_supabase"."usage_meters"() -> v_rate."meter" ->> 'label'), 'updatedAt', v_rate."updated_at");
exception
  when check_violation then
    raise exception 'a meter is lowercase letters, digits and . _ : -, and a unit or label is short text' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_rate"(text, numeric, numeric, text, text, timestamptz) to authenticated, service_role;

-- Removes meter from the rate card: its usage costs nothing from then on.
-- Service role or platform staff with credits.grant.
create or replace function "better_supabase"."delete_credit_rate"(meter text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_rate "better_supabase"."credit_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit rates' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_rates" x where x."meter" = delete_credit_rate.meter returning * into v_rate;
  if v_rate."meter" is null then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_credit_rate"(text) from public, anon;
grant execute on function "better_supabase"."delete_credit_rate"(text) to authenticated, service_role;

-- The rate card, by meter, with each meter's unit and label. Every signed-in
-- user may read it.
create or replace function "better_supabase"."list_credit_rates"()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('meter', x."meter", 'credits', x."credits"::text, 'per', x."per"::text,
      'unit', coalesce(x."unit", "better_supabase"."usage_meters"() -> x."meter" ->> 'unit'),
      'label', coalesce(x."label", "better_supabase"."usage_meters"() -> x."meter" ->> 'label'), 'updatedAt', x."updated_at") order by x."meter"), '[]'::jsonb) from "better_supabase"."credit_rates" x
$$;
revoke execute on function "better_supabase"."list_credit_rates"() from public, anon;
grant execute on function "better_supabase"."list_credit_rates"() to authenticated, service_role;

-- Sets the credits plan grants each period (day, week, month, year or
-- billing, the subscription's period), or with tenant set, that tenant's own
-- allowance (plan names it). A change applies from the next period.
-- expected_version is the allowance's updatedAt as the caller read it: one
-- changed since is refused with STALE_WRITE. Service role or platform staff
-- with credits.grant.
create or replace function "better_supabase"."set_credit_allowance"(tenant uuid, plan text, amount numeric, period text default 'billing', expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
  v_new boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff set credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  if set_credit_allowance.amount is null or set_credit_allowance.amount <= 0
    or coalesce(set_credit_allowance.period, 'billing') not in ('day', 'week', 'month', 'year', 'billing') then
    raise exception 'an allowance needs an amount above zero and a period of day, week, month, year or billing' using errcode = '22023', hint = 'CREDITS_INVALID';
  end if;
  select * into v_row from "better_supabase"."credit_allowances" x
    where (x."org_id" = set_credit_allowance.tenant or (x."org_id" is null and set_credit_allowance.tenant is null))
      and x."plan" = set_credit_allowance.plan
    for update;
  v_new := not found;
  if set_credit_allowance.expected_version is not null and not v_new
    and v_row."updated_at" is distinct from set_credit_allowance.expected_version then
    raise exception 'the credit allowance changed since it was read' using errcode = 'BS409', hint = 'STALE_WRITE';
  end if;
  if v_new then
    insert into "better_supabase"."credit_allowances" ("org_id", "plan", "amount", "period")
    values (set_credit_allowance.tenant, set_credit_allowance.plan, set_credit_allowance.amount, coalesce(set_credit_allowance.period, 'billing'))
    returning * into v_row;
    null;
  else
    update "better_supabase"."credit_allowances" x set "amount" = set_credit_allowance.amount, "period" = coalesce(set_credit_allowance.period, 'billing'),
      "updated_at" = now()
      where x."id" = v_row."id"
      returning * into v_row;
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'plan', v_row."plan", 'amount', v_row."amount"::text,
      'period', v_row."period", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
exception
  when check_violation then
    raise exception 'a plan is 1 to 100 characters' using errcode = '22023', hint = 'CREDITS_INVALID';
end;
$$;
revoke execute on function "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) from public, anon;
grant execute on function "better_supabase"."set_credit_allowance"(uuid, text, numeric, text, timestamptz) to authenticated, service_role;

-- Removes an allowance; grants already made stay until they expire. Service
-- role or platform staff with credits.grant.
create or replace function "better_supabase"."delete_credit_allowance"(tenant uuid, plan text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."credit_allowances"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff remove credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  delete from "better_supabase"."credit_allowances" x
    where (x."org_id" = delete_credit_allowance.tenant or (x."org_id" is null and delete_credit_allowance.tenant is null))
      and x."plan" = delete_credit_allowance.plan
    returning * into v_row;
  if v_row."id" is null then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_credit_allowance"(uuid, text) from public, anon;
grant execute on function "better_supabase"."delete_credit_allowance"(uuid, text) to authenticated, service_role;

-- The allowances: every plan's and every tenant's, or with tenant set, the
-- plans' and that tenant's own. Service role or platform staff with
-- credits.grant.
create or replace function "better_supabase"."list_credit_allowances"(tenant uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select coalesce(better_supabase.is_platform('credits.grant'), false))) then
    raise exception 'only the service role or platform staff read credit allowances' using errcode = '42501', hint = 'CREDITS_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'plan', x."plan", 'amount', x."amount"::text,
      'period', x."period", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."org_id" nulls first, x."plan")
    from "better_supabase"."credit_allowances" x
    where list_credit_allowances.tenant is null or x."org_id" is null or x."org_id" = list_credit_allowances.tenant
  ), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."list_credit_allowances"(uuid) from public, anon;
grant execute on function "better_supabase"."list_credit_allowances"(uuid) to authenticated, service_role;

-- Pays for usage in credits: an increase of a usage counter on a meter with
-- a rate debits what it costs, rounded up, from the tenant's grants.
create or replace function "better_supabase"."credit_usage_consume"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_delta numeric;
  v_rate "better_supabase"."credit_rates"%rowtype;
  v_cost numeric;
begin
  v_delta := new."value" - case when tg_op = 'UPDATE' then old."value" else 0 end;
  if v_delta <= 0 then
    return null;
  end if;
  select * into v_rate from "better_supabase"."credit_rates" x where x."meter" = new."meter";
  if not found then
    return null;
  end if;
  v_cost := round(ceil(v_delta * v_rate."credits" / v_rate."per" * 100) / 100, 2);
  if v_cost <= 0 then
    return null;
  end if;
  perform "better_supabase"."credit_lock"(new."org_id");
  perform "better_supabase"."credit_sync"(new."org_id");
  perform "better_supabase"."credit_debit"(new."org_id", v_cost, new."meter", v_delta, 'consume', null, null, true);
  return null;
end;
$$;
revoke execute on function "better_supabase"."credit_usage_consume"() from public, anon, authenticated;
-- No column list: a trigger on a column blocks the usage block from changing that column's type.
-- The function returns early when the value did not grow.

create trigger "bsb_credit_usage_consume" after insert or update on "better_supabase"."usage_counters"
  for each row execute function "better_supabase"."credit_usage_consume"();

-- The credit_grant status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_credit_grant_status"()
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
  v_move := (case v_from || '>' || v_to when 'active>exhausted' then 'exhaust' when 'active>expired' then 'expire' when 'active>revoked' then 'revoke' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the credit grant can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."guard_credit_grant_status"() from public, anon, authenticated;
create trigger "bsb_credit_grant_status_guard" after update on "better_supabase"."credit_grants"
for each row when (old."status" is distinct from new."status")
execute function "better_supabase"."guard_credit_grant_status"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."credit_accounts" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_accounts" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_accounts" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_accounts" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."credit_grants" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_grants" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_grants" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_grants" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."credit_transactions" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('credits.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."credit_transactions" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."credit_transactions" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."credit_transactions" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."credit_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."credit_rates"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."credit_allowances"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What credits declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_credits"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"credits","level":4,"operations":{"read":"credits.read","manage":"credits.manage","grant":"credits.grant"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_credits"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_credits"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_210_credits.sql
-- better-supabase module: credits
-- @bsb-block-data credits
-- @bsb-hash sha256:b011fc86bc90099f21db6bd8afa3987cc97945e971640b2440ad890306c213ab
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('credits', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
