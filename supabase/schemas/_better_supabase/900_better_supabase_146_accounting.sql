-- better-supabase module: accounting
-- @bsb-block accounting@1 managed
-- @bsb-hash sha256:7c425656f85406b523ebca76c9ec627f2a72050aa18d527168fc9ceb41c4542e
-- Double-entry books: a chart of accounts with account roles, journals, fiscal years of periods, balanced journal entries numbered per journal and year, dimensions, exchange rates, tax codes, the trial balance, profit and loss, balance sheet and general ledger, the period and year-end close, entries booked from invoices, expenses, stock, rent and gifts, tax reports and budgets.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Accounting: a chart of accounts with roles, journals, fiscal periods, and
-- balanced journal entries in minor units of the organization's functional
-- currency, with dimensions, exchange rates, tax codes, reports and the
-- period and year-end close, the documents other blocks book, tax reports
-- and budgets.

create table "better_supabase"."accounting_settings" (
  "tenant_id"               uuid        primary key,
  -- Every debit and credit is in minor units of this currency.
  "functional_currency" text not null constraint bsb_accounting_settings_functional_currency_check
    check ("functional_currency" ~ '^[A-Z]{3}$'),
  "fiscal_year_start_month" smallint    not null default 1
    constraint bsb_accounting_settings_fiscal_year_start_month_check
    check ("fiscal_year_start_month" >= 1 and "fiscal_year_start_month" <= 12),
  -- Nothing posts on or before this date, whatever the period's status.
  "lock_date" date,
  "created_at"              timestamptz not null default now(),
  "updated_at"              timestamptz not null default now()
);

alter table "better_supabase"."accounting_settings"
  add column "chart_variant" text;

alter table "better_supabase"."accounting_settings"
  enable row level security;

revoke all on "better_supabase"."accounting_settings" from public, anon, authenticated;

grant select on "better_supabase"."accounting_settings" to authenticated;

grant all on "better_supabase"."accounting_settings" to service_role;

create policy bsb_accounting_settings_read on "better_supabase"."accounting_settings"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_accounts" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "code"         text        not null constraint bsb_accounting_accounts_code_check
    check (length("code") >= 1 and length("code") <= 50),
  "name"         text        not null constraint bsb_accounting_accounts_name_check
    check (length("name") >= 1 and length("name") <= 200),
  "type"         text        not null constraint bsb_accounting_accounts_type_check
    check ("type" in ('asset', 'liability', 'equity', 'income', 'expense')),
  "subtype"      text,
  "parent_id"    uuid        references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  -- Lines on the account must be in this currency; null takes any.
  "currency" text constraint bsb_accounting_accounts_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "reconcilable" boolean     not null default false,
  -- The side a positive balance sits on; reports show it next to the amount.
  "normal_side" text not null default 'debit' constraint bsb_accounting_accounts_normal_side_check
    check ("normal_side" in ('debit', 'credit')),
  -- 1 for a top-level account, one more than the parent's for the rest.
  "level" smallint not null default 1 constraint bsb_accounting_accounts_level_check
    check ("level" >= 1),
  -- The tax code a line on this account takes when it names none.
  "default_tax_code_id" uuid references "better_supabase"."tax_codes" ("id") on delete set null,
  -- An inactive account stays on the chart and in reports but takes no new lines.
  "active" boolean not null default true,
  "archived_at"  timestamptz,
  "created_at"   timestamptz not null default now(),
  "updated_at"   timestamptz not null default now(),
  unique ("tenant_id", "code")
);

create index "accounting_accounts_parent_idx"
  on "better_supabase"."accounting_accounts" ("parent_id")
  where "parent_id" is not null;

create index "accounting_accounts_tax_idx"
  on "better_supabase"."accounting_accounts" ("default_tax_code_id")
  where "default_tax_code_id" is not null;

alter table "better_supabase"."accounting_accounts"
  enable row level security;

revoke all on "better_supabase"."accounting_accounts" from public, anon, authenticated;

grant select on "better_supabase"."accounting_accounts" to authenticated;

grant all on "better_supabase"."accounting_accounts" to service_role;

create policy bsb_accounting_accounts_read on "better_supabase"."accounting_accounts"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_account_roles" (
  "tenant_id"  uuid        not null,
  "role"       text        not null constraint bsb_accounting_account_roles_role_check
    check
    ("role" in ('receivable', 'payable', 'bank', 'revenue', 'cogs', 'inventory', 'work_in_progress',
    'tax_payable',
    'tax_receivable',
    'deferred_revenue',
    'retained_earnings',
    'fx_gain',
    'fx_loss',
    'fixed_asset',
    'accumulated_depreciation',
    'depreciation_expense', 'disposal_gain', 'disposal_loss', 'expense', 'suspense')),
  "account_id" uuid        not null references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  "updated_at" timestamptz not null default now(),
  primary key ("tenant_id", "role")
);

create index "accounting_account_roles_account_idx"
  on "better_supabase"."accounting_account_roles" ("account_id");

alter table "better_supabase"."accounting_account_roles"
  enable row level security;

revoke all on "better_supabase"."accounting_account_roles" from public, anon, authenticated;

grant select on "better_supabase"."accounting_account_roles" to authenticated;

grant all on "better_supabase"."accounting_account_roles" to service_role;

create policy bsb_accounting_account_roles_read on "better_supabase"."accounting_account_roles"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_journals" (
  "id"         uuid        primary key default gen_random_uuid(),
  "tenant_id"  uuid        not null,
  "code"       text        not null constraint bsb_accounting_journals_code_check
    check ("code" ~ '^[A-Z0-9][A-Z0-9_-]{0,15}$'),
  "name"       text        not null constraint bsb_accounting_journals_name_check
    check (length("name") >= 1 and length("name") <= 200),
  "type"       text        not null constraint bsb_accounting_journals_type_check
    check ("type" in ('sales', 'purchase', 'bank', 'cash', 'general')),
  -- The bank or cash account a bank or cash journal posts against.
  "default_account_id" uuid references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  "currency"   text        constraint bsb_accounting_journals_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  -- The counter account a bank or cash journal's lines offset by default.
  "contra_account_id" uuid references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  -- The bank account (banking block) the journal books; its statements post here.
  "bank_account_id" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "code")
);

create index "accounting_journals_account_idx"
  on "better_supabase"."accounting_journals" ("default_account_id")
  where "default_account_id" is not null;

create index "accounting_journals_contra_idx"
  on "better_supabase"."accounting_journals" ("contra_account_id")
  where "contra_account_id" is not null;

alter table "better_supabase"."accounting_journals"
  enable row level security;

revoke all on "better_supabase"."accounting_journals" from public, anon, authenticated;

grant select on "better_supabase"."accounting_journals" to authenticated;

grant all on "better_supabase"."accounting_journals" to service_role;

create policy bsb_accounting_journals_read on "better_supabase"."accounting_journals"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_periods" (
  "id"         uuid        primary key default gen_random_uuid(),
  "tenant_id"  uuid        not null,
  -- The calendar year the fiscal year starts in.
  "fiscal_year" integer not null constraint bsb_accounting_periods_fiscal_year_check
    check ("fiscal_year" >= 1900 and "fiscal_year" <= 9999),
  "number"     smallint    not null constraint bsb_accounting_periods_number_check
    check ("number" >= 1 and "number" <= 12),
  "starts_on"  date        not null,
  "ends_on"    date        not null,
  "status"     text        not null default 'open' constraint bsb_accounting_periods_status_check
    check ("status" in ('open', 'closed', 'locked')),
  "closed_at"  timestamptz,
  "closed_by"  uuid,
  -- A locked period takes no posting at all, not even an import.
  "locked_at" timestamptz,
  "locked_by"  uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_accounting_periods_check check ("ends_on" >= "starts_on"),
  unique ("tenant_id", "fiscal_year", "number")
);

create index "accounting_periods_dates_idx"
  on "better_supabase"."accounting_periods" ("tenant_id", "starts_on", "ends_on");

alter table "better_supabase"."accounting_periods"
  enable row level security;

revoke all on "better_supabase"."accounting_periods" from public, anon, authenticated;

grant select on "better_supabase"."accounting_periods" to authenticated;

grant all on "better_supabase"."accounting_periods" to service_role;

create policy bsb_accounting_periods_read on "better_supabase"."accounting_periods"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_entries" (
  "id"          uuid        primary key default gen_random_uuid(),
  "tenant_id"   uuid        not null,
  "journal_id"  uuid        not null references "better_supabase"."accounting_journals" ("id")
    on delete restrict,
  "fiscal_year" integer,
  -- The entry's place in its journal and fiscal year, set when it posts.
  "sequence" integer,
  "number"      text,
  "entry_date"  date        not null,
  "period_id"   uuid        references "better_supabase"."accounting_periods" ("id")
    on delete restrict,
  "status"      text        not null default 'draft' constraint bsb_accounting_entries_status_check
    check ("status" in ('draft', 'posted', 'reversed')),
  "reference"   text        constraint bsb_accounting_entries_reference_check
    check ("reference" is null or length("reference") <= 200),
  -- The document the entry books, such as invoice and its id.
  "source_type" text constraint bsb_accounting_entries_source_type_check
    check ("source_type" is null or "source_type" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "source_id"   text,
  "reverses_id" uuid        references "better_supabase"."accounting_entries" ("id")
    on delete restrict,
  "memo"        text        constraint bsb_accounting_entries_memo_check
    check ("memo" is null or length("memo") <= 2000),
  "posted_at"   timestamptz,
  "posted_by"   uuid,
  "created_by"  uuid,
  "created_at"  timestamptz not null default now(),
  "updated_at"  timestamptz not null default now(),
  constraint bsb_accounting_entries_check check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_accounting_entries_check1 check ("status" = 'draft' or ("number" is
    not null and "period_id" is not null and "posted_at" is not null))
);

alter table "better_supabase"."accounting_entries"
  add column "memo_key" text;

alter table "better_supabase"."accounting_entries"
  add column "memo_params" jsonb;

create unique index "accounting_entries_number_idx"
  on "better_supabase"."accounting_entries" ("journal_id", "fiscal_year", "sequence")
  where "sequence" is not null;

-- A document books once: a second entry for it waits until the first is reversed.
create unique index "accounting_entries_source_idx"
  on "better_supabase"."accounting_entries" ("tenant_id", "source_type", "source_id")
  where "source_type" is not null and "status" <> 'reversed';

create unique index "accounting_entries_reverses_idx"
  on "better_supabase"."accounting_entries" ("reverses_id")
  where "reverses_id" is not null;

create index "accounting_entries_date_idx"
  on "better_supabase"."accounting_entries" ("tenant_id", "entry_date" desc);

create index "accounting_entries_period_idx"
  on "better_supabase"."accounting_entries" ("period_id", "status");

alter table "better_supabase"."accounting_entries"
  enable row level security;

revoke all on "better_supabase"."accounting_entries" from public, anon, authenticated;

grant select on "better_supabase"."accounting_entries" to authenticated;

grant all on "better_supabase"."accounting_entries" to service_role;

create policy bsb_accounting_entries_read on "better_supabase"."accounting_entries"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_dimensions" (
  "id"         uuid        primary key default gen_random_uuid(),
  "tenant_id"  uuid        not null,
  -- The key lines use in their dimensions object, such as project or department.
  "key" text not null constraint bsb_accounting_dimensions_key_check
    check ("key" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "name"       text        not null constraint bsb_accounting_dimensions_name_check
    check (length("name") >= 1 and length("name") <= 200),
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "key")
);

alter table "better_supabase"."accounting_dimensions"
  enable row level security;

revoke all on "better_supabase"."accounting_dimensions" from public, anon, authenticated;

grant select on "better_supabase"."accounting_dimensions" to authenticated;

grant all on "better_supabase"."accounting_dimensions" to service_role;

create policy bsb_accounting_dimensions_read on "better_supabase"."accounting_dimensions"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_dimension_values" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "dimension_id" uuid        not null references "better_supabase"."accounting_dimensions" ("id")
    on delete cascade,
  "code"         text        not null constraint bsb_accounting_dimension_values_code_check
    check (length("code") >= 1 and length("code") <= 100),
  "name"         text        not null constraint bsb_accounting_dimension_values_name_check
    check (length("name") >= 1 and length("name") <= 200),
  "archived_at"  timestamptz,
  unique ("dimension_id", "code")
);

alter table "better_supabase"."accounting_dimension_values"
  enable row level security;

revoke all on "better_supabase"."accounting_dimension_values" from public, anon, authenticated;

grant select on "better_supabase"."accounting_dimension_values" to authenticated;

grant all on "better_supabase"."accounting_dimension_values" to service_role;

create policy bsb_accounting_dimension_values_read
  on "better_supabase"."accounting_dimension_values"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_fx_rates" (
  "tenant_id"  uuid        not null,
  "base"       text        not null constraint bsb_accounting_fx_rates_base_check
    check ("base" ~ '^[A-Z]{3}$'),
  "quote"      text        not null constraint bsb_accounting_fx_rates_quote_check
    check ("quote" ~ '^[A-Z]{3}$'),
  "on_date"    date        not null,
  -- One unit of base costs rate units of quote.
  "rate" numeric not null constraint bsb_accounting_fx_rates_rate_check check ("rate" > 0),
  "created_at" timestamptz not null default now(),
  primary key ("tenant_id", "base", "quote", "on_date"),
  constraint bsb_accounting_fx_rates_check check ("base" <> "quote")
);

alter table "better_supabase"."accounting_fx_rates"
  enable row level security;

revoke all on "better_supabase"."accounting_fx_rates" from public, anon, authenticated;

grant select on "better_supabase"."accounting_fx_rates" to authenticated;

grant all on "better_supabase"."accounting_fx_rates" to service_role;

create policy bsb_accounting_fx_rates_read on "better_supabase"."accounting_fx_rates"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_entry_lines" (
  "id"              uuid     primary key default gen_random_uuid(),
  "tenant_id"       uuid     not null,
  "entry_id"        uuid     not null references "better_supabase"."accounting_entries" ("id")
    on delete cascade,
  "position"        smallint not null default 0,
  "account_id"      uuid     not null references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  -- Minor units of the functional currency; a line has one side.
  "debit" bigint not null default 0 constraint bsb_accounting_entry_lines_debit_check
    check ("debit" >= 0),
  "credit"          bigint   not null default 0 constraint bsb_accounting_entry_lines_credit_check
    check ("credit" >= 0),
  -- The transaction currency and its signed amount (positive is a debit).
  "currency" text not null constraint bsb_accounting_entry_lines_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "amount_currency" bigint   not null,
  "fx_rate"         numeric  constraint bsb_accounting_entry_lines_fx_rate_check
    check ("fx_rate" is null or "fx_rate" > 0),
  "tax_code_id"     uuid     references "better_supabase"."tax_codes" ("id") on delete restrict,
  -- The part of the line that is tax, in minor units of the functional currency.
  "tax_amount" bigint not null default 0 constraint bsb_accounting_entry_lines_tax_amount_check
    check ("tax_amount" >= 0),
  -- The customer, supplier or employee the line concerns.
  "party_id" uuid,
  "dimensions"      jsonb    not null default '{}'::jsonb
    constraint bsb_accounting_entry_lines_dimensions_check
    check (jsonb_typeof("dimensions") = 'object'),
  "description"     text     constraint bsb_accounting_entry_lines_description_check
    check ("description" is null or length("description") <= 500),
  constraint bsb_accounting_entry_lines_check check (("debit" = 0) <> ("credit" = 0)),
  constraint bsb_accounting_entry_lines_check1 check ("tax_amount" <= "debit" + "credit")
);

create index "accounting_entry_lines_entry_idx"
  on "better_supabase"."accounting_entry_lines" ("entry_id", "position");

create index "accounting_entry_lines_account_idx"
  on "better_supabase"."accounting_entry_lines" ("account_id");

create index "accounting_entry_lines_party_idx"
  on "better_supabase"."accounting_entry_lines" ("tenant_id", "party_id")
  where "party_id" is not null;

create index "accounting_entry_lines_tax_idx"
  on "better_supabase"."accounting_entry_lines" ("tax_code_id")
  where "tax_code_id" is not null;

alter table "better_supabase"."accounting_entry_lines"
  enable row level security;

revoke all on "better_supabase"."accounting_entry_lines" from public, anon, authenticated;

grant select on "better_supabase"."accounting_entry_lines" to authenticated;

grant all on "better_supabase"."accounting_entry_lines" to service_role;

create policy bsb_accounting_entry_lines_read on "better_supabase"."accounting_entry_lines"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_opening_balances" (
  "id"          uuid        primary key default gen_random_uuid(),
  "tenant_id"   uuid        not null,
  "fiscal_year" integer     not null constraint bsb_accounting_opening_balances_fiscal_year_check
    check ("fiscal_year" >= 1900 and "fiscal_year" <= 9999),
  "account_id"  uuid        not null references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  "party_id"    uuid,
  -- Signed minor units of the functional currency; a debit balance is positive.
  "amount" bigint not null constraint bsb_accounting_opening_balances_amount_check
    check ("amount" <> 0),
  -- imported rows come from the old books, carried rows from close_fiscal_year.
  "source" text not null default 'imported' constraint bsb_accounting_opening_balances_source_check
    check ("source" in ('imported', 'carried')),
  "created_at"  timestamptz not null default now(),
  "updated_at"  timestamptz not null default now()
);

create unique index "accounting_opening_balances_key_idx"
  on "better_supabase"."accounting_opening_balances"
  ("tenant_id", "fiscal_year", "account_id", coalesce("party_id",
  '00000000-0000-0000-0000-000000000000'::uuid));

create index "accounting_opening_balances_account_idx"
  on "better_supabase"."accounting_opening_balances" ("account_id");

alter table "better_supabase"."accounting_opening_balances"
  enable row level security;

revoke all on "better_supabase"."accounting_opening_balances" from public, anon, authenticated;

grant select on "better_supabase"."accounting_opening_balances" to authenticated;

grant all on "better_supabase"."accounting_opening_balances" to service_role;

create policy bsb_accounting_opening_balances_read
  on "better_supabase"."accounting_opening_balances"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

-- An account's level follows its parent's; moving an account moves its children.
create or replace function "better_supabase"."accounting_account_level"()
  returns trigger
  language plpgsql
  set search_path = ''
  as $$
begin
  if tg_op = 'INSERT' or new."parent_id" is distinct from old."parent_id" then
    new."level" := coalesce((select y."level" from "better_supabase"."accounting_accounts" y where y."id" = new."parent_id"), 0) + 1;
  end if;
  return new;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_account_level"()
  from public, anon, authenticated;

create trigger "bsb_accounting_accounts_level"
  before insert or update of "parent_id" on "better_supabase"."accounting_accounts"
  for each row
  execute function "better_supabase"."accounting_account_level"();

create or replace function "better_supabase"."accounting_account_level_children"()
  returns trigger
  language plpgsql
  set search_path = ''
  as $$
begin
  with recursive down (id, level) as (
    select y."id", new."level" + 1 from "better_supabase"."accounting_accounts" y where y."parent_id" = new."id"
    union all
    select y."id", down.level + 1 from "better_supabase"."accounting_accounts" y join down on y."parent_id" = down.id
  )
  update "better_supabase"."accounting_accounts" y set "level" = down.level from down where y."id" = down.id and y."level" <> down.level;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_account_level_children"()
  from public, anon, authenticated;

create trigger "bsb_accounting_accounts_level_children"
  after update of "parent_id" on "better_supabase"."accounting_accounts"
  for each row
  when (old."parent_id" is distinct from new."parent_id")
  execute function "better_supabase"."accounting_account_level_children"();

-- A posted entry changes only from posted to reversed; its lines never change.
create or replace function "better_supabase"."accounting_entry_guard"()
  returns trigger
  language plpgsql
  set search_path = ''
  as $$
begin
  if tg_op = 'DELETE' and current_setting('better_supabase.purge_tenant', true) = to_jsonb(old) ->> tg_argv[0] then
    if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
      select 1 from "better_supabase"."organization_deletions" x
      where x."tenant_id"::text = to_jsonb(old) ->> tg_argv[0]
        and x."cancelled_at" is null and x."purged_at" is null and x."purge_at" <= now()
    ) then
      return old;
    end if;
  end if;
  if tg_op = 'UPDATE' and old."status" = 'draft' then
    return new;
  end if;
  if tg_op = 'DELETE' and old."status" = 'draft' then
    return old;
  end if;
  if tg_op = 'UPDATE' and old."status" = 'posted' and new."status" = 'reversed'
    and (to_jsonb(new) - 'status' - 'updated_at')
      = (to_jsonb(old) - 'status' - 'updated_at') then
    return new;
  end if;
  raise exception 'a posted entry can''t be changed or deleted; reverse it' using errcode = '55000', hint = 'ACCOUNTING_ENTRY_POSTED';
end;
$$;

revoke execute
  on function "better_supabase"."accounting_entry_guard"()
  from public, anon, authenticated;

create trigger "bsb_accounting_entries_guard"
  before update or delete on "better_supabase"."accounting_entries"
  for each row
  execute function "better_supabase"."accounting_entry_guard"('tenant_id');

create or replace function "better_supabase"."accounting_entry_line_guard"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_entry uuid := case when tg_op = 'DELETE' then old."entry_id" else new."entry_id" end;
begin
  if tg_op = 'DELETE' and current_setting('better_supabase.purge_tenant', true) = to_jsonb(old) ->> tg_argv[0] then
    if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
      select 1 from "better_supabase"."organization_deletions" x
      where x."tenant_id"::text = to_jsonb(old) ->> tg_argv[0]
        and x."cancelled_at" is null and x."purged_at" is null and x."purge_at" <= now()
    ) then
      return old;
    end if;
  end if;
  if exists (select 1 from "better_supabase"."accounting_entries" y where y."id" = v_entry and y."status" <> 'draft')
    or (tg_op = 'UPDATE' and exists (select 1 from "better_supabase"."accounting_entries" y where y."id" = old."entry_id" and y."status" <> 'draft')) then
    raise exception 'the lines of a posted entry can''t change; reverse it' using errcode = '55000', hint = 'ACCOUNTING_ENTRY_POSTED';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_entry_line_guard"()
  from public, anon, authenticated;

create trigger "bsb_accounting_entry_lines_guard"
  before insert or update or delete on "better_supabase"."accounting_entry_lines"
  for each row
  execute function "better_supabase"."accounting_entry_line_guard"('tenant_id');

-- Dimension hierarchies, defaults, rules, blocked pairs and allocations.
alter table "better_supabase"."accounting_dimension_values"
  add column "parent_value_id" uuid
    references "better_supabase"."accounting_dimension_values" ("id") on delete set null;

create index "accounting_dimension_values_parent_idx"
  on "better_supabase"."accounting_dimension_values" ("parent_value_id")
  where "parent_value_id" is not null;

alter table "better_supabase"."accounting_dimension_values"
  add constraint bsb_accounting_dimension_values_parent_self_check
    check ("parent_value_id" is null or "parent_value_id" <> "id");

create table "better_supabase"."accounting_dimension_defaults" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  -- Where the default comes from: an account, a party (customer, supplier or
  -- employee) or another dimension value (a relationship default).
  "source_kind" text not null constraint bsb_accounting_dimension_defaults_source_kind_check
    check ("source_kind" in ('account', 'party', 'dimension_value')),
  -- The account or party id, or the dimension value id, as text.
  "source_key" text not null constraint bsb_accounting_dimension_defaults_source_key_check
    check (length("source_key") >= 1 and length("source_key") <= 100),
  "dimension_id" uuid        not null references "better_supabase"."accounting_dimensions" ("id")
    on delete cascade,
  "value_id"     uuid        not null
    references "better_supabase"."accounting_dimension_values" ("id") on delete cascade,
  -- Lower wins when two sources default the same dimension of a line.
  "priority" smallint not null default 10
    constraint bsb_accounting_dimension_defaults_priority_check
    check ("priority" >= 1 and "priority" <= 100),
  "created_at"   timestamptz not null default now(),
  unique ("tenant_id", "source_kind", "source_key", "dimension_id")
);

create index "accounting_dimension_defaults_value_idx"
  on "better_supabase"."accounting_dimension_defaults" ("value_id");

create index "accounting_dimension_defaults_dimension_idx"
  on "better_supabase"."accounting_dimension_defaults" ("dimension_id");

alter table "better_supabase"."accounting_dimension_defaults"
  enable row level security;

revoke all on "better_supabase"."accounting_dimension_defaults" from public, anon, authenticated;

grant select on "better_supabase"."accounting_dimension_defaults" to authenticated;

grant all on "better_supabase"."accounting_dimension_defaults" to service_role;

create policy bsb_accounting_dimension_defaults_read
  on "better_supabase"."accounting_dimension_defaults"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_dimension_rules" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "scope_kind"   text        not null constraint bsb_accounting_dimension_rules_scope_kind_check
    check ("scope_kind" in ('account', 'account_type')),
  -- The account id, or the account type, as text.
  "scope_key" text not null constraint bsb_accounting_dimension_rules_scope_key_check
    check (length("scope_key") >= 1 and length("scope_key") <= 100),
  "dimension_id" uuid        not null references "better_supabase"."accounting_dimensions" ("id")
    on delete cascade,
  "mode"         text        not null constraint bsb_accounting_dimension_rules_mode_check
    check ("mode" in ('code_mandatory', 'same_code', 'no_code')),
  -- The one value a same_code rule allows.
  "value_id" uuid references "better_supabase"."accounting_dimension_values" ("id")
    on delete cascade,
  "created_at"   timestamptz not null default now(),
  constraint bsb_accounting_dimension_rules_check check (("mode" = 'same_code') = ("value_id" is
    not null)),
  unique ("tenant_id", "scope_kind", "scope_key", "dimension_id")
);

create index "accounting_dimension_rules_dimension_idx"
  on "better_supabase"."accounting_dimension_rules" ("dimension_id");

create index "accounting_dimension_rules_value_idx"
  on "better_supabase"."accounting_dimension_rules" ("value_id")
  where "value_id" is not null;

alter table "better_supabase"."accounting_dimension_rules"
  enable row level security;

revoke all on "better_supabase"."accounting_dimension_rules" from public, anon, authenticated;

grant select on "better_supabase"."accounting_dimension_rules" to authenticated;

grant all on "better_supabase"."accounting_dimension_rules" to service_role;

create policy bsb_accounting_dimension_rules_read on "better_supabase"."accounting_dimension_rules"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_dimension_blocks" (
  "id"         uuid        primary key default gen_random_uuid(),
  "tenant_id"  uuid        not null,
  -- Two values of different dimensions that no line may carry together.
  "value_a_id" uuid not null references "better_supabase"."accounting_dimension_values" ("id")
    on delete cascade,
  "value_b_id" uuid        not null
    references "better_supabase"."accounting_dimension_values" ("id") on delete cascade,
  "created_at" timestamptz not null default now(),
  constraint bsb_accounting_dimension_blocks_check check ("value_a_id" < "value_b_id"),
  unique ("tenant_id", "value_a_id", "value_b_id")
);

create index "accounting_dimension_blocks_value_a_idx"
  on "better_supabase"."accounting_dimension_blocks" ("value_a_id");

create index "accounting_dimension_blocks_value_b_idx"
  on "better_supabase"."accounting_dimension_blocks" ("value_b_id");

alter table "better_supabase"."accounting_dimension_blocks"
  enable row level security;

revoke all on "better_supabase"."accounting_dimension_blocks" from public, anon, authenticated;

grant select on "better_supabase"."accounting_dimension_blocks" to authenticated;

grant all on "better_supabase"."accounting_dimension_blocks" to service_role;

create policy bsb_accounting_dimension_blocks_read
  on "better_supabase"."accounting_dimension_blocks"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_allocation_rules" (
  "id"                uuid        primary key default gen_random_uuid(),
  "tenant_id"         uuid        not null,
  "name"              text        not null constraint bsb_accounting_allocation_rules_name_check
    check (length("name") >= 1 and length("name") <= 200),
  -- The cost that is spread: the net debit on this account in the period, on
  -- lines that carry the source dimensions and none of the target dimension.
  "source_account_id" uuid not null references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  "source_dimensions" jsonb       not null default '{}'::jsonb
    constraint bsb_accounting_allocation_rules_source_dimensions_check
    check (jsonb_typeof("source_dimensions") = 'object'),
  -- The dimension whose values receive the cost.
  "dimension_id" uuid not null references "better_supabase"."accounting_dimensions" ("id")
    on delete restrict,
  -- percentage weights add up to 100; statistical weights are any basis, such as square meters.
  "basis" text not null default 'statistical' constraint bsb_accounting_allocation_rules_basis_check
    check ("basis" in ('percentage', 'statistical')),
  "active"            boolean     not null default true,
  "created_at"        timestamptz not null default now(),
  "updated_at"        timestamptz not null default now(),
  unique ("tenant_id", "name")
);

create index "accounting_allocation_rules_source_account_idx"
  on "better_supabase"."accounting_allocation_rules" ("source_account_id");

create index "accounting_allocation_rules_dimension_idx"
  on "better_supabase"."accounting_allocation_rules" ("dimension_id");

alter table "better_supabase"."accounting_allocation_rules"
  enable row level security;

revoke all on "better_supabase"."accounting_allocation_rules" from public, anon, authenticated;

grant select on "better_supabase"."accounting_allocation_rules" to authenticated;

grant all on "better_supabase"."accounting_allocation_rules" to service_role;

create policy bsb_accounting_allocation_rules_read
  on "better_supabase"."accounting_allocation_rules"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_allocation_targets" (
  "id"        uuid    primary key default gen_random_uuid(),
  "tenant_id" uuid    not null,
  "rule_id"   uuid    not null references "better_supabase"."accounting_allocation_rules" ("id")
    on delete cascade,
  "value_id"  uuid    not null references "better_supabase"."accounting_dimension_values" ("id")
    on delete restrict,
  "weight"    numeric not null constraint bsb_accounting_allocation_targets_weight_check
    check ("weight" > 0),
  unique ("rule_id", "value_id")
);

create index "accounting_allocation_targets_value_idx"
  on "better_supabase"."accounting_allocation_targets" ("value_id");

alter table "better_supabase"."accounting_allocation_targets"
  enable row level security;

revoke all on "better_supabase"."accounting_allocation_targets" from public, anon, authenticated;

grant select on "better_supabase"."accounting_allocation_targets" to authenticated;

grant all on "better_supabase"."accounting_allocation_targets" to service_role;

create policy bsb_accounting_allocation_targets_read
  on "better_supabase"."accounting_allocation_targets"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_allocation_runs" (
  "id"         uuid        primary key default gen_random_uuid(),
  "tenant_id"  uuid        not null,
  "rule_id"    uuid        not null
    references "better_supabase"."accounting_allocation_rules" ("id") on delete restrict,
  "period_id"  uuid        not null references "better_supabase"."accounting_periods" ("id")
    on delete restrict,
  -- Null when there was nothing to allocate.
  "entry_id" uuid references "better_supabase"."accounting_entries" ("id") on delete restrict,
  "amount"     bigint      not null,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  unique ("rule_id", "period_id")
);

create index "accounting_allocation_runs_period_idx"
  on "better_supabase"."accounting_allocation_runs" ("period_id");

create index "accounting_allocation_runs_entry_idx"
  on "better_supabase"."accounting_allocation_runs" ("entry_id")
  where "entry_id" is not null;

alter table "better_supabase"."accounting_allocation_runs"
  enable row level security;

revoke all on "better_supabase"."accounting_allocation_runs" from public, anon, authenticated;

grant select on "better_supabase"."accounting_allocation_runs" to authenticated;

grant all on "better_supabase"."accounting_allocation_runs" to service_role;

create policy bsb_accounting_allocation_runs_read on "better_supabase"."accounting_allocation_runs"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

-- Puts a dimension value under another value of the same dimension, or at the
-- top when parent_value_id is null. A value can't sit under itself or under
-- one of its own descendants. Needs accounting.manage.
create or replace function "better_supabase"."set_accounting_dimension_value_parent" (
  value_id        uuid,
  parent_value_id uuid default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_value "better_supabase"."accounting_dimension_values"%rowtype;
  v_parent "better_supabase"."accounting_dimension_values"%rowtype;
  v_dimension "better_supabase"."accounting_dimensions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_value from "better_supabase"."accounting_dimension_values" y where y."id" = set_accounting_dimension_value_parent.value_id for update;
  if not found then
    raise exception 'dimension value not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_value."tenant_id", 'accounting.read'), false)) then
    raise exception 'dimension value not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_value."tenant_id", 'accounting.manage'), false)) then
    raise exception 'not allowed to manage dimensions' using errcode = '42501', hint = 'ACCOUNTING_DIMENSION_FORBIDDEN';
  end if;
  if set_accounting_dimension_value_parent.parent_value_id is not null then
    select * into v_parent from "better_supabase"."accounting_dimension_values" y where y."id" = set_accounting_dimension_value_parent.parent_value_id;
    if not found or v_parent."dimension_id" <> v_value."dimension_id" then
      raise exception 'a parent is a value of the same dimension' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_INVALID';
    end if;
    if v_parent."id" = v_value."id" or exists (
      with recursive up (id) as (
        select v_parent."id"
        union
        select y."parent_value_id" from "better_supabase"."accounting_dimension_values" y join up on y."id" = up.id where y."parent_value_id" is not null
      )
      select 1 from up where up.id = v_value."id"
    ) then
      raise exception 'a dimension value can''t sit under itself or its own descendants' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_INVALID';
    end if;
  end if;
  update "better_supabase"."accounting_dimension_values" y set "parent_value_id" = set_accounting_dimension_value_parent.parent_value_id where y."id" = v_value."id";
  select * into v_dimension from "better_supabase"."accounting_dimensions" y where y."id" = v_value."dimension_id";
  return jsonb_build_object('id', v_value."id", 'dimensionId', v_value."dimension_id", 'dimensionKey', v_dimension."key", 'code', v_value."code",
    'parentId', set_accounting_dimension_value_parent.parent_value_id);
end;
$$;

revoke execute
  on function "better_supabase"."set_accounting_dimension_value_parent"(uuid, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."set_accounting_dimension_value_parent"(uuid, uuid)
  to authenticated, service_role;

-- The value and every value below it, as codes. A value with no hierarchy
-- returns itself, and an unknown value returns an empty array.
create or replace function "better_supabase"."accounting_dimension_value_family" (
  tenant        uuid,
  dimension_key text,
  code          text
)
  returns text[]
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  with recursive down (id, code) as (
    select w."id", w."code" from "better_supabase"."accounting_dimension_values" w join "better_supabase"."accounting_dimensions" z on z."id" = w."dimension_id"
    where z."tenant_id" = accounting_dimension_value_family.tenant and z."key" = accounting_dimension_value_family.dimension_key
      and w."code" = accounting_dimension_value_family.code
    union
    select c."id", c."code" from "better_supabase"."accounting_dimension_values" c join down on c."parent_value_id" = down.id
  )
  select coalesce(array_agg(down.code order by down.code), '{}'::text[]) from down
$$;

revoke execute
  on function "better_supabase"."accounting_dimension_value_family"(uuid, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_dimension_value_family"(uuid, text, text)
  to authenticated, service_role;

-- Turns a dimensions filter into the filters a report matches with @>. A key
-- whose value is { "rollup": "code" } stands for that value and every value
-- below it; any other filter comes back as it is.
create or replace function "better_supabase"."accounting_expand_dimension_filter" (
  tenant uuid,
  filter jsonb
)
  returns jsonb[]
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
declare
  v_result jsonb[] := array[coalesce(accounting_expand_dimension_filter.filter, '{}'::jsonb)];
  v_item record;
  v_codes text[];
  v_next jsonb[];
  v_one jsonb;
begin
  if accounting_expand_dimension_filter.filter is null or not exists (
    select 1 from jsonb_each(accounting_expand_dimension_filter.filter) q where jsonb_typeof(q.value) = 'object'
  ) then
    return v_result;
  end if;
  for v_item in select q.key, q.value from jsonb_each(accounting_expand_dimension_filter.filter) q where jsonb_typeof(q.value) = 'object' loop
    v_codes := "better_supabase"."accounting_dimension_value_family"(accounting_expand_dimension_filter.tenant, v_item.key, v_item.value ->> 'rollup');
    if cardinality(v_codes) = 0 then
      v_codes := array[coalesce(v_item.value ->> 'rollup', '')];
    end if;
    v_next := '{}'::jsonb[];
    foreach v_one in array v_result loop
      v_next := v_next || array(select (v_one - v_item.key) || jsonb_build_object(v_item.key, c) from unnest(v_codes) c);
    end loop;
    v_result := v_next;
  end loop;
  return v_result;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_expand_dimension_filter"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_expand_dimension_filter"(uuid, jsonb)
  to authenticated, service_role;

-- Fills the dimensions the lines of a draft entry omit from the defaults, then
-- checks the required, same code and no code rules and the blocked pairs.
-- Called by accounting_post; exempt skips both.
create or replace function "better_supabase"."accounting_apply_dimension_rules" (
  entry_id uuid,
  exempt   boolean
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_entry "better_supabase"."accounting_entries"%rowtype;
  v_line record;
  v_pick record;
  v_dims jsonb;
  v_bad record;
begin
  if coalesce(accounting_apply_dimension_rules.exempt, false) then
    return;
  end if;
  select * into v_entry from "better_supabase"."accounting_entries" y where y."id" = accounting_apply_dimension_rules.entry_id;
  if not found then
    return;
  end if;
  for v_line in select y."id" as id, y."account_id" as account, y."party_id" as party, y."dimensions" as dimensions
    from "better_supabase"."accounting_entry_lines" y where y."entry_id" = v_entry."id" order by y."position", y."id"
  loop
    v_dims := v_line.dimensions;
    for v_pick in
      select distinct on (z."key") z."key" as key, w."code" as code
      from "better_supabase"."accounting_dimension_defaults" y
      join "better_supabase"."accounting_dimensions" z on z."id" = y."dimension_id"
      join "better_supabase"."accounting_dimension_values" w on w."id" = y."value_id"
      where y."tenant_id" = v_entry."tenant_id" and y."source_kind" in ('account', 'party') and w."archived_at" is null
        and ((y."source_kind" = 'party' and y."source_key" = v_line.party::text)
          or (y."source_kind" = 'account' and y."source_key" = v_line.account::text))
      order by z."key", y."priority", y."source_kind"
    loop
      if not v_dims ? v_pick.key then
        v_dims := v_dims || jsonb_build_object(v_pick.key, v_pick.code);
      end if;
    end loop;
    for v_pick in
      select distinct on (tz."key") tz."key" as key, tw."code" as code
      from jsonb_each_text(v_dims) cur
      join "better_supabase"."accounting_dimensions" sz on sz."tenant_id" = v_entry."tenant_id" and sz."key" = cur.key
      join "better_supabase"."accounting_dimension_values" sw on sw."dimension_id" = sz."id" and sw."code" = cur.value
      join "better_supabase"."accounting_dimension_defaults" y on y."tenant_id" = v_entry."tenant_id" and y."source_kind" = 'dimension_value' and y."source_key" = sw."id"::text
      join "better_supabase"."accounting_dimensions" tz on tz."id" = y."dimension_id"
      join "better_supabase"."accounting_dimension_values" tw on tw."id" = y."value_id"
      where tw."archived_at" is null
      order by tz."key", y."priority"
    loop
      if not v_dims ? v_pick.key then
        v_dims := v_dims || jsonb_build_object(v_pick.key, v_pick.code);
      end if;
    end loop;
    if v_dims is distinct from v_line.dimensions then
      update "better_supabase"."accounting_entry_lines" y set "dimensions" = v_dims where y."id" = v_line.id;
    end if;
  end loop;
  select q.account_code, q.dim_key, q.mode into v_bad
  from (
    select ac."code" as account_code, z."key" as dim_key, r."mode" as mode,
      y."dimensions" as dims, w."code" as same_code
    from "better_supabase"."accounting_entry_lines" y
    join "better_supabase"."accounting_accounts" ac on ac."id" = y."account_id"
    join "better_supabase"."accounting_dimension_rules" r on r."tenant_id" = v_entry."tenant_id"
      and ((r."scope_kind" = 'account' and r."scope_key" = ac."id"::text)
        or (r."scope_kind" = 'account_type' and r."scope_key" = ac."type"
          and not exists (
            select 1 from "better_supabase"."accounting_dimension_rules" o
            where o."tenant_id" = r."tenant_id" and o."dimension_id" = r."dimension_id"
              and o."scope_kind" = 'account' and o."scope_key" = ac."id"::text
          )))
    join "better_supabase"."accounting_dimensions" z on z."id" = r."dimension_id"
    left join "better_supabase"."accounting_dimension_values" w on w."id" = r."value_id"
    where y."entry_id" = v_entry."id"
  ) q
  where (q.mode = 'code_mandatory' and not q.dims ? q.dim_key)
    or (q.mode = 'no_code' and q.dims ? q.dim_key)
    or (q.mode = 'same_code' and q.dims ->> q.dim_key is distinct from q.same_code)
  order by q.account_code, q.dim_key
  limit 1;
  if found then
    if v_bad.mode = 'no_code' then
      raise exception 'account % takes no % dimension', v_bad.account_code, v_bad.dim_key using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_NOT_ALLOWED';
    end if;
    raise exception 'account % needs the % dimension', v_bad.account_code, v_bad.dim_key using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_REQUIRED';
  end if;
  if exists (
    select 1 from "better_supabase"."accounting_entry_lines" y
    join "better_supabase"."accounting_dimension_blocks" b on b."tenant_id" = v_entry."tenant_id"
    join "better_supabase"."accounting_dimension_values" wa on wa."id" = b."value_a_id"
    join "better_supabase"."accounting_dimensions" za on za."id" = wa."dimension_id"
    join "better_supabase"."accounting_dimension_values" wb on wb."id" = b."value_b_id"
    join "better_supabase"."accounting_dimensions" zb on zb."id" = wb."dimension_id"
    where y."entry_id" = v_entry."id"
      and y."dimensions" ->> za."key" = wa."code"
      and y."dimensions" ->> zb."key" = wb."code"
  ) then
    raise exception 'a line carries dimension values that are blocked together' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_BLOCKED';
  end if;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_apply_dimension_rules"(uuid, boolean)
  from public, anon, authenticated;

-- Sets the dimension value a source defaults on a line that omits the dimension.
-- sourceKind is account, party or dimension_value (a relationship default: a
-- customer presets a location, a location presets a region); source_key is the
-- account, party or value id. A lower priority wins. A null value_code removes
-- the default. Needs accounting.manage.
create or replace function "better_supabase"."upsert_accounting_dimension_default" (
  tenant        uuid,
  source_kind   text,
  source_key    text,
  dimension_key text,
  value_code    text,
  priority      integer default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_dimension uuid;
  v_value uuid;
  v_row "better_supabase"."accounting_dimension_defaults"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_dimension_default.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage dimension defaults' using errcode = '42501', hint = 'ACCOUNTING_DIMENSION_FORBIDDEN';
  end if;
  if upsert_accounting_dimension_default.source_kind is null or upsert_accounting_dimension_default.source_kind not in ('account', 'party', 'dimension_value')
    or length(coalesce(upsert_accounting_dimension_default.source_key, '')) not between 1 and 100
    or coalesce(upsert_accounting_dimension_default.priority, 10) not between 1 and 100 then
    raise exception 'a default needs a source kind of account, party or dimension_value, a source key and a priority from 1 to 100' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_INVALID';
  end if;
  select y."id" into v_dimension from "better_supabase"."accounting_dimensions" y where y."tenant_id" = upsert_accounting_dimension_default.tenant and y."key" = upsert_accounting_dimension_default.dimension_key;
  if v_dimension is null then
    raise exception 'dimension not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  if upsert_accounting_dimension_default.value_code is null then
    delete from "better_supabase"."accounting_dimension_defaults" y
    where y."tenant_id" = upsert_accounting_dimension_default.tenant and y."source_kind" = upsert_accounting_dimension_default.source_kind
      and y."source_key" = upsert_accounting_dimension_default.source_key and y."dimension_id" = v_dimension
    returning * into v_row;
    return case when v_row."id" is null then null else jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'sourceKind', v_row."source_kind", 'sourceKey', v_row."source_key", 'dimensionId', v_row."dimension_id", 'valueId', v_row."value_id", 'priority', v_row."priority") end;
  end if;
  select y."id" into v_value from "better_supabase"."accounting_dimension_values" y where y."dimension_id" = v_dimension and y."code" = upsert_accounting_dimension_default.value_code;
  if v_value is null then
    raise exception 'dimension value not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  insert into "better_supabase"."accounting_dimension_defaults" ("tenant_id", "source_kind", "source_key", "dimension_id", "value_id", "priority")
  values (upsert_accounting_dimension_default.tenant, upsert_accounting_dimension_default.source_kind, upsert_accounting_dimension_default.source_key,
    v_dimension, v_value, coalesce(upsert_accounting_dimension_default.priority, 10))
  on conflict ("tenant_id", "source_kind", "source_key", "dimension_id") do update
    set "value_id" = excluded."value_id", "priority" = excluded."priority"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'sourceKind', v_row."source_kind", 'sourceKey', v_row."source_key", 'dimensionId', v_row."dimension_id", 'valueId', v_row."value_id", 'priority', v_row."priority");
end;
$$;

revoke execute
  on function
    "better_supabase"."upsert_accounting_dimension_default"(uuid, text, text, text, text, integer)
  from public, anon;

grant execute
  on function
    "better_supabase"."upsert_accounting_dimension_default"(uuid, text, text, text, text, integer)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_dimension_defaults" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'sourceKind', x."source_kind", 'sourceKey', x."source_key", 'dimensionId', x."dimension_id", 'valueId', x."value_id", 'priority', x."priority") order by x."source_kind", x."source_key", x."dimension_id"), '[]'::jsonb)
  from "better_supabase"."accounting_dimension_defaults" x
  where x."tenant_id" = list_accounting_dimension_defaults.tenant
$$;

revoke execute
  on function "better_supabase"."list_accounting_dimension_defaults"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_dimension_defaults"(uuid)
  to authenticated, service_role;

-- Sets how a dimension is used on an account (scope_kind account, scope_key its
-- id) or on every account of a type (scope_kind account_type, scope_key such as
-- expense). mode is code_mandatory, same_code (value_code is the only value) or
-- no_code; a null mode removes the rule. A rule on an account wins over one on
-- its type. Posting checks it; system postings, year-end closes and ledger
-- imports are exempt. Needs accounting.manage.
create or replace function "better_supabase"."upsert_accounting_dimension_rule" (
  tenant        uuid,
  scope_kind    text,
  scope_key     text,
  dimension_key text,
  mode          text,
  value_code    text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_dimension uuid;
  v_value uuid;
  v_row "better_supabase"."accounting_dimension_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_dimension_rule.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage dimension rules' using errcode = '42501', hint = 'ACCOUNTING_DIMENSION_FORBIDDEN';
  end if;
  if upsert_accounting_dimension_rule.scope_kind is null or upsert_accounting_dimension_rule.scope_kind not in ('account', 'account_type')
    or length(coalesce(upsert_accounting_dimension_rule.scope_key, '')) not between 1 and 100
    or (upsert_accounting_dimension_rule.mode is not null and upsert_accounting_dimension_rule.mode not in ('code_mandatory', 'same_code', 'no_code'))
    or coalesce(upsert_accounting_dimension_rule.mode = 'same_code', false) <> (upsert_accounting_dimension_rule.value_code is not null) then
    raise exception 'a rule needs a scope of account or account_type, a scope key, a mode of code_mandatory, same_code or no_code, and a value code only for same_code' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_INVALID';
  end if;
  if upsert_accounting_dimension_rule.scope_kind = 'account_type' and upsert_accounting_dimension_rule.scope_key not in ('asset', 'liability', 'equity', 'income', 'expense') then
    raise exception 'an account type is asset, liability, equity, income or expense' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_INVALID';
  end if;
  select y."id" into v_dimension from "better_supabase"."accounting_dimensions" y where y."tenant_id" = upsert_accounting_dimension_rule.tenant and y."key" = upsert_accounting_dimension_rule.dimension_key;
  if v_dimension is null then
    raise exception 'dimension not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  if upsert_accounting_dimension_rule.mode is null then
    delete from "better_supabase"."accounting_dimension_rules" y
    where y."tenant_id" = upsert_accounting_dimension_rule.tenant and y."scope_kind" = upsert_accounting_dimension_rule.scope_kind
      and y."scope_key" = upsert_accounting_dimension_rule.scope_key and y."dimension_id" = v_dimension
    returning * into v_row;
    return case when v_row."id" is null then null else jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'scopeKind', v_row."scope_kind", 'scopeKey', v_row."scope_key", 'dimensionId', v_row."dimension_id", 'mode', v_row."mode", 'valueId', v_row."value_id") end;
  end if;
  if upsert_accounting_dimension_rule.value_code is not null then
    select y."id" into v_value from "better_supabase"."accounting_dimension_values" y where y."dimension_id" = v_dimension and y."code" = upsert_accounting_dimension_rule.value_code;
  if v_value is null then
    raise exception 'dimension value not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  end if;
  insert into "better_supabase"."accounting_dimension_rules" ("tenant_id", "scope_kind", "scope_key", "dimension_id", "mode", "value_id")
  values (upsert_accounting_dimension_rule.tenant, upsert_accounting_dimension_rule.scope_kind, upsert_accounting_dimension_rule.scope_key,
    v_dimension, upsert_accounting_dimension_rule.mode, v_value)
  on conflict ("tenant_id", "scope_kind", "scope_key", "dimension_id") do update
    set "mode" = excluded."mode", "value_id" = excluded."value_id"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'scopeKind', v_row."scope_kind", 'scopeKey', v_row."scope_key", 'dimensionId', v_row."dimension_id", 'mode', v_row."mode", 'valueId', v_row."value_id");
end;
$$;

revoke execute
  on function
    "better_supabase"."upsert_accounting_dimension_rule"(uuid, text, text, text, text, text)
  from public, anon;

grant execute
  on function
    "better_supabase"."upsert_accounting_dimension_rule"(uuid, text, text, text, text, text)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_dimension_rules" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'scopeKind', x."scope_kind", 'scopeKey', x."scope_key", 'dimensionId', x."dimension_id", 'mode', x."mode", 'valueId', x."value_id") order by x."scope_kind", x."scope_key", x."dimension_id"), '[]'::jsonb)
  from "better_supabase"."accounting_dimension_rules" x
  where x."tenant_id" = list_accounting_dimension_rules.tenant
$$;

revoke execute
  on function "better_supabase"."list_accounting_dimension_rules"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_dimension_rules"(uuid)
  to authenticated, service_role;

-- Blocks (blocked true) or allows (false) a line carrying both values, which
-- belong to two different dimensions. Needs accounting.manage.
create or replace function "better_supabase"."upsert_accounting_dimension_block" (
  tenant      uuid,
  dimension_a text,
  code_a      text,
  dimension_b text,
  code_b      text,
  blocked     boolean default true
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_dimension_a uuid;
  v_dimension_b uuid;
  v_a uuid;
  v_b uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_dimension_block.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage dimension rules' using errcode = '42501', hint = 'ACCOUNTING_DIMENSION_FORBIDDEN';
  end if;
  select y."id" into v_dimension_a from "better_supabase"."accounting_dimensions" y where y."tenant_id" = upsert_accounting_dimension_block.tenant and y."key" = upsert_accounting_dimension_block.dimension_a;
  if v_dimension_a is null then
    raise exception 'dimension not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  select y."id" into v_dimension_b from "better_supabase"."accounting_dimensions" y where y."tenant_id" = upsert_accounting_dimension_block.tenant and y."key" = upsert_accounting_dimension_block.dimension_b;
  if v_dimension_b is null then
    raise exception 'dimension not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  if v_dimension_a = v_dimension_b then
    raise exception 'a blocked pair is two values of different dimensions' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_INVALID';
  end if;
  select y."id" into v_a from "better_supabase"."accounting_dimension_values" y where y."dimension_id" = v_dimension_a and y."code" = upsert_accounting_dimension_block.code_a;
  if v_a is null then
    raise exception 'dimension value not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  select y."id" into v_b from "better_supabase"."accounting_dimension_values" y where y."dimension_id" = v_dimension_b and y."code" = upsert_accounting_dimension_block.code_b;
  if v_b is null then
    raise exception 'dimension value not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  if coalesce(upsert_accounting_dimension_block.blocked, true) then
    insert into "better_supabase"."accounting_dimension_blocks" ("tenant_id", "value_a_id", "value_b_id")
    values (upsert_accounting_dimension_block.tenant, least(v_a, v_b), greatest(v_a, v_b))
    on conflict do nothing;
  else
    delete from "better_supabase"."accounting_dimension_blocks" y
    where y."tenant_id" = upsert_accounting_dimension_block.tenant and y."value_a_id" = least(v_a, v_b) and y."value_b_id" = greatest(v_a, v_b);
  end if;
  return jsonb_build_object('dimensionA', upsert_accounting_dimension_block.dimension_a, 'codeA', upsert_accounting_dimension_block.code_a,
    'dimensionB', upsert_accounting_dimension_block.dimension_b, 'codeB', upsert_accounting_dimension_block.code_b,
    'blocked', coalesce(upsert_accounting_dimension_block.blocked, true));
end;
$$;

revoke execute
  on function
    "better_supabase"."upsert_accounting_dimension_block"(uuid, text, text, text, text, boolean)
  from public, anon;

grant execute
  on function
    "better_supabase"."upsert_accounting_dimension_block"(uuid, text, text, text, text, boolean)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_dimension_blocks" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('dimensionA', za."key", 'codeA', wa."code", 'dimensionB', zb."key", 'codeB', wb."code")
    order by za."key", wa."code", zb."key", wb."code"), '[]'::jsonb)
  from "better_supabase"."accounting_dimension_blocks" x
  join "better_supabase"."accounting_dimension_values" wa on wa."id" = x."value_a_id"
  join "better_supabase"."accounting_dimensions" za on za."id" = wa."dimension_id"
  join "better_supabase"."accounting_dimension_values" wb on wb."id" = x."value_b_id"
  join "better_supabase"."accounting_dimensions" zb on zb."id" = wb."dimension_id"
  where x."tenant_id" = list_accounting_dimension_blocks.tenant
$$;

revoke execute
  on function "better_supabase"."list_accounting_dimension_blocks"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_dimension_blocks"(uuid)
  to authenticated, service_role;

-- Adds or changes an allocation rule that spreads the net debit on an account
-- over the values of a dimension. targets is an array of { code, weight }; the
-- weights of a percentage rule add up to 100. source_dimensions narrows the
-- lines that count. Needs accounting.manage.
create or replace function "better_supabase"."upsert_accounting_allocation_rule" (
  tenant            uuid,
  name              text,
  source_account_id uuid,
  dimension_key     text,
  targets           jsonb,
  source_dimensions jsonb   default '{}'::jsonb,
  basis             text    default 'statistical',
  active            boolean default true,
  rule_id           uuid    default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_dimension uuid;
  v_value uuid;
  v_target record;
  v_row "better_supabase"."accounting_allocation_rules"%rowtype;
  v_total numeric := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_allocation_rule.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage allocation rules' using errcode = '42501', hint = 'ACCOUNTING_DIMENSION_FORBIDDEN';
  end if;
  if length(trim(coalesce(upsert_accounting_allocation_rule.name, ''))) not between 1 and 200
    or coalesce(upsert_accounting_allocation_rule.basis, 'statistical') not in ('percentage', 'statistical')
    or jsonb_typeof(upsert_accounting_allocation_rule.targets) is distinct from 'array'
    or jsonb_array_length(upsert_accounting_allocation_rule.targets) < 1
    or jsonb_typeof(coalesce(upsert_accounting_allocation_rule.source_dimensions, '{}'::jsonb)) <> 'object' then
    raise exception 'a rule needs a name, a basis of percentage or statistical, source dimensions as an object and at least one target' using errcode = '22023', hint = 'ACCOUNTING_ALLOCATION_INVALID';
  end if;
  if not exists (select 1 from "better_supabase"."accounting_accounts" y where y."id" = upsert_accounting_allocation_rule.source_account_id and y."tenant_id" = upsert_accounting_allocation_rule.tenant) then
    raise exception 'the source account doesn''t exist here' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
  end if;
  select y."id" into v_dimension from "better_supabase"."accounting_dimensions" y where y."tenant_id" = upsert_accounting_allocation_rule.tenant and y."key" = upsert_accounting_allocation_rule.dimension_key;
  if v_dimension is null then
    raise exception 'dimension not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  for v_target in select q.value from jsonb_array_elements(upsert_accounting_allocation_rule.targets) q loop
    if jsonb_typeof(v_target.value) is distinct from 'object' or coalesce(v_target.value ->> 'code', '') = ''
      or coalesce(v_target.value ->> 'weight', '') !~ '^[0-9]+(\.[0-9]+)?$' or (v_target.value ->> 'weight')::numeric <= 0 then
      raise exception 'every target has a code and a weight above zero' using errcode = '22023', hint = 'ACCOUNTING_ALLOCATION_INVALID';
    end if;
    select y."id" into v_value from "better_supabase"."accounting_dimension_values" y where y."dimension_id" = v_dimension and y."code" = v_target.value ->> 'code';
  if v_value is null then
    raise exception 'dimension value not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
    v_total := v_total + (v_target.value ->> 'weight')::numeric;
  end loop;
  if coalesce(upsert_accounting_allocation_rule.basis, 'statistical') = 'percentage' and v_total <> 100 then
    raise exception 'the weights of a percentage rule add up to 100' using errcode = '22023', hint = 'ACCOUNTING_ALLOCATION_INVALID';
  end if;
  if upsert_accounting_allocation_rule.rule_id is null then
    insert into "better_supabase"."accounting_allocation_rules" ("tenant_id", "name", "source_account_id", "source_dimensions", "dimension_id", "basis", "active")
    values (upsert_accounting_allocation_rule.tenant, trim(upsert_accounting_allocation_rule.name), upsert_accounting_allocation_rule.source_account_id,
      coalesce(upsert_accounting_allocation_rule.source_dimensions, '{}'::jsonb), v_dimension, coalesce(upsert_accounting_allocation_rule.basis, 'statistical'),
      coalesce(upsert_accounting_allocation_rule.active, true))
    returning * into v_row;
  else
    update "better_supabase"."accounting_allocation_rules" y set "name" = trim(upsert_accounting_allocation_rule.name), "source_account_id" = upsert_accounting_allocation_rule.source_account_id,
      "source_dimensions" = coalesce(upsert_accounting_allocation_rule.source_dimensions, '{}'::jsonb), "dimension_id" = v_dimension,
      "basis" = coalesce(upsert_accounting_allocation_rule.basis, 'statistical'), "active" = coalesce(upsert_accounting_allocation_rule.active, true), "updated_at" = now()
    where y."id" = upsert_accounting_allocation_rule.rule_id and y."tenant_id" = upsert_accounting_allocation_rule.tenant
    returning * into v_row;
    if not found then
      raise exception 'allocation rule not found' using errcode = 'P0002', hint = 'ACCOUNTING_ALLOCATION_NOT_FOUND';
    end if;
    delete from "better_supabase"."accounting_allocation_targets" y where y."rule_id" = v_row."id";
  end if;
  insert into "better_supabase"."accounting_allocation_targets" ("tenant_id", "rule_id", "value_id", "weight")
  select v_row."tenant_id", v_row."id", w."id", (q.value ->> 'weight')::numeric
  from jsonb_array_elements(upsert_accounting_allocation_rule.targets) q
  join "better_supabase"."accounting_dimension_values" w on w."dimension_id" = v_dimension and w."code" = q.value ->> 'code';
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'sourceAccountId', v_row."source_account_id", 'sourceDimensions', v_row."source_dimensions", 'dimensionId', v_row."dimension_id", 'basis', v_row."basis", 'active', v_row."active", 'targets', coalesce((select jsonb_agg(jsonb_build_object('valueId', tg."value_id", 'code', tv."code", 'weight', tg."weight"::text) order by tv."code") from "better_supabase"."accounting_allocation_targets" tg join "better_supabase"."accounting_dimension_values" tv on tv."id" = tg."value_id" where tg."rule_id" = v_row."id"), '[]'::jsonb), 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function
    "better_supabase"."upsert_accounting_allocation_rule"(uuid, text, uuid, text, jsonb, jsonb,
    text, boolean, uuid)
  from public, anon;

grant execute
  on function
    "better_supabase"."upsert_accounting_allocation_rule"(uuid, text, uuid, text, jsonb, jsonb,
    text, boolean, uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_allocation_rules" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'sourceAccountId', x."source_account_id", 'sourceDimensions', x."source_dimensions", 'dimensionId', x."dimension_id", 'basis', x."basis", 'active', x."active", 'targets', coalesce((select jsonb_agg(jsonb_build_object('valueId', tg."value_id", 'code', tv."code", 'weight', tg."weight"::text) order by tv."code") from "better_supabase"."accounting_allocation_targets" tg join "better_supabase"."accounting_dimension_values" tv on tv."id" = tg."value_id" where tg."rule_id" = x."id"), '[]'::jsonb), 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."name"), '[]'::jsonb)
  from "better_supabase"."accounting_allocation_rules" x
  where x."tenant_id" = list_accounting_allocation_rules.tenant
$$;

revoke execute
  on function "better_supabase"."list_accounting_allocation_rules"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_allocation_rules"(uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_allocation_runs" (
  tenant  uuid,
  rule_id uuid default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'periodId', x."period_id", 'entryId', x."entry_id", 'amount', x."amount"::text, 'createdAt', x."created_at") order by x."created_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."accounting_allocation_runs" x
  where x."tenant_id" = list_accounting_allocation_runs.tenant
    and (list_accounting_allocation_runs.rule_id is null or x."rule_id" = list_accounting_allocation_runs.rule_id)
$$;

revoke execute
  on function "better_supabase"."list_accounting_allocation_runs"(uuid, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_allocation_runs"(uuid, uuid)
  to authenticated, service_role;

-- Runs an allocation rule for one accounting period. It books one entry dated
-- on the period's last day in the general journal (or journal_id): a credit on
-- the source account for what was spread, and a debit on it per target
-- tagged with the target value, split by weight with the remainder on the last
-- target. The entry carries the source type allocation and the rule and period
-- ids, so a rule runs once per period: a second call returns the first run
-- with alreadyRun true and books nothing. A period with nothing to allocate
-- records a run with no entry. Needs accounting.post.
-- @bsb-human-only
create or replace function "better_supabase"."run_accounting_allocation" (
  rule_id    uuid,
  period_id  uuid,
  journal_id uuid default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_rule "better_supabase"."accounting_allocation_rules"%rowtype;
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_run "better_supabase"."accounting_allocation_runs"%rowtype;
  v_journal uuid := run_accounting_allocation.journal_id;
  v_dimension "better_supabase"."accounting_dimensions"%rowtype;
  v_net numeric;
  v_amount bigint;
  v_total_weight numeric;
  v_lines jsonb := '[]'::jsonb;
  v_left bigint;
  v_part bigint;
  v_target record;
  v_count integer;
  v_index integer := 0;
  v_entry jsonb;
  v_debit boolean;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_rule from "better_supabase"."accounting_allocation_rules" y where y."id" = run_accounting_allocation.rule_id for update;
  if not found then
    raise exception 'allocation rule not found' using errcode = 'P0002', hint = 'ACCOUNTING_ALLOCATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'accounting.read'), false)) then
    raise exception 'allocation rule not found' using errcode = 'P0002', hint = 'ACCOUNTING_ALLOCATION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_rule."tenant_id", 'accounting.post'), false)) then
    raise exception 'not allowed to run allocations' using errcode = '42501', hint = 'ACCOUNTING_ALLOCATION_FORBIDDEN';
  end if;
  select * into v_period from "better_supabase"."accounting_periods" y where y."id" = run_accounting_allocation.period_id and y."tenant_id" = v_rule."tenant_id";
  if not found then
    raise exception 'period not found' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  select * into v_run from "better_supabase"."accounting_allocation_runs" y where y."rule_id" = v_rule."id" and y."period_id" = v_period."id";
  if found then
    return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'ruleId', v_run."rule_id", 'periodId', v_run."period_id", 'entryId', v_run."entry_id", 'amount', v_run."amount"::text, 'createdAt', v_run."created_at") || jsonb_build_object('alreadyRun', true);
  end if;
  if not v_rule."active" then
    raise exception 'the allocation rule is not active' using errcode = '22023', hint = 'ACCOUNTING_ALLOCATION_INVALID';
  end if;
  select * into v_dimension from "better_supabase"."accounting_dimensions" y where y."id" = v_rule."dimension_id";
  select coalesce(sum(y."debit" - y."credit"), 0) into v_net
  from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
  where y."account_id" = v_rule."source_account_id" and z."tenant_id" = v_rule."tenant_id"
    and z."status" in ('posted', 'reversed') and z."source_type" is distinct from 'fiscal_year'
    and z."entry_date" between v_period."starts_on" and v_period."ends_on"
    and y."dimensions" @> v_rule."source_dimensions" and not y."dimensions" ? v_dimension."key";
  v_amount := abs(v_net)::bigint;
  if v_amount = 0 then
    insert into "better_supabase"."accounting_allocation_runs" ("tenant_id", "rule_id", "period_id", "amount", "created_by")
    values (v_rule."tenant_id", v_rule."id", v_period."id", 0, auth.uid())
    returning * into v_run;
    return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'ruleId', v_run."rule_id", 'periodId', v_run."period_id", 'entryId', v_run."entry_id", 'amount', v_run."amount"::text, 'createdAt', v_run."created_at") || jsonb_build_object('alreadyRun', false);
  end if;
  if v_journal is null then
    select y."id" into v_journal from "better_supabase"."accounting_journals" y
    where y."tenant_id" = v_rule."tenant_id" and y."type" = 'general'
    order by y."code" limit 1;
  end if;
  if v_journal is null then
    raise exception 'the books have no general journal to post the allocation in' using errcode = 'BSCFG', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
  end if;
  select sum(t."weight"), count(*) into v_total_weight, v_count from "better_supabase"."accounting_allocation_targets" t where t."rule_id" = v_rule."id";
  v_debit := v_net > 0;
  -- The spread cost leaves the source lines as they were tagged...
  v_lines := jsonb_build_array(jsonb_build_object('accountId', v_rule."source_account_id",
    case when v_debit then 'credit' else 'debit' end, v_amount::text, 'dimensions', v_rule."source_dimensions"));
  v_left := v_amount;
  -- ...and lands on the targets by weight.
  for v_target in
    select t."weight" as weight, w."code" as code from "better_supabase"."accounting_allocation_targets" t join "better_supabase"."accounting_dimension_values" w on w."id" = t."value_id"
    where t."rule_id" = v_rule."id" order by w."code"
  loop
    v_index := v_index + 1;
    v_part := case when v_index = v_count then v_left else floor(v_amount * v_target.weight / v_total_weight)::bigint end;
    v_left := v_left - v_part;
    if v_part > 0 then
      v_lines := v_lines || jsonb_build_array(jsonb_build_object('accountId', v_rule."source_account_id",
        case when v_debit then 'debit' else 'credit' end, v_part::text,
        'dimensions', v_rule."source_dimensions" || jsonb_build_object(v_dimension."key", v_target.code),
        'description', 'allocation: ' || v_rule."name"));
    end if;
  end loop;
  v_entry := "better_supabase"."upsert_accounting_entry"(v_journal, v_period."ends_on", v_lines, 'Allocation ' || v_rule."name", null,
    'allocation', v_rule."id"::text || ':' || v_period."id"::text);
  v_entry := "better_supabase"."post_accounting_entry"((v_entry ->> 'id')::uuid);
  insert into "better_supabase"."accounting_allocation_runs" ("tenant_id", "rule_id", "period_id", "entry_id", "amount", "created_by")
  values (v_rule."tenant_id", v_rule."id", v_period."id", (v_entry ->> 'id')::uuid, v_amount, auth.uid())
  returning * into v_run;
  return jsonb_build_object('id', v_run."id", 'organizationId', v_run."tenant_id", 'ruleId', v_run."rule_id", 'periodId', v_run."period_id", 'entryId', v_run."entry_id", 'amount', v_run."amount"::text, 'createdAt', v_run."created_at") || jsonb_build_object('alreadyRun', false);
end;
$$;

revoke execute
  on function "better_supabase"."run_accounting_allocation"(uuid, uuid, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."run_accounting_allocation"(uuid, uuid, uuid)
  to authenticated, service_role;

-- The posting setup matrix: for a customer group and a product group, the
-- accounts a document line posts to. An empty group is the default for every
-- group, so a row with both groups empty is the default for the organization.
create table "better_supabase"."accounting_posting_setup" (
  "tenant_id"                 uuid        not null,
  "customer_group"            text        not null default ''
    constraint bsb_accounting_posting_setup_customer_group_check
    check (length("customer_group") <= 100 and "customer_group" = trim("customer_group")),
  "product_group"             text        not null default ''
    constraint bsb_accounting_posting_setup_product_group_check
    check (length("product_group") <= 100 and "product_group" = trim("product_group")),
  "sales_account_id"          uuid        references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  "sales_discount_account_id" uuid        references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  "cogs_account_id"           uuid        references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  "purchase_account_id"       uuid        references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  "created_at"                timestamptz not null default now(),
  "updated_at"                timestamptz not null default now(),
  primary key ("tenant_id", "customer_group", "product_group")
);

create index "accounting_posting_setup_sales_account_idx"
  on "better_supabase"."accounting_posting_setup" ("sales_account_id")
  where "sales_account_id" is not null;

create index "accounting_posting_setup_sales_discount_account_idx"
  on "better_supabase"."accounting_posting_setup" ("sales_discount_account_id")
  where "sales_discount_account_id" is not null;

create index "accounting_posting_setup_cogs_account_idx"
  on "better_supabase"."accounting_posting_setup" ("cogs_account_id")
  where "cogs_account_id" is not null;

create index "accounting_posting_setup_purchase_account_idx"
  on "better_supabase"."accounting_posting_setup" ("purchase_account_id")
  where "purchase_account_id" is not null;

alter table "better_supabase"."accounting_posting_setup"
  enable row level security;

revoke all on "better_supabase"."accounting_posting_setup" from public, anon, authenticated;

grant select on "better_supabase"."accounting_posting_setup" to authenticated;

grant all on "better_supabase"."accounting_posting_setup" to service_role;

create policy bsb_accounting_posting_setup_read on "better_supabase"."accounting_posting_setup"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

-- The combinations a line asked for that no setup row covered, so the setup
-- page can list them. A row stays until a setup covers its kind.
create table "better_supabase"."accounting_posting_gaps" (
  "tenant_id"      uuid        not null,
  "customer_group" text        not null default ''
    constraint bsb_accounting_posting_gaps_customer_group_check
    check (length("customer_group") <= 100 and "customer_group" = trim("customer_group")),
  "product_group"  text        not null default ''
    constraint bsb_accounting_posting_gaps_product_group_check
    check (length("product_group") <= 100 and "product_group" = trim("product_group")),
  "kind"           text        not null constraint bsb_accounting_posting_gaps_kind_check
    check ("kind" in ('sales', 'sales_discount', 'cogs', 'purchase')),
  "uses"           bigint      not null default 1,
  "first_seen_at"  timestamptz not null default now(),
  "last_seen_at"   timestamptz not null default now(),
  primary key ("tenant_id", "customer_group", "product_group", "kind")
);

alter table "better_supabase"."accounting_posting_gaps"
  enable row level security;

revoke all on "better_supabase"."accounting_posting_gaps" from public, anon, authenticated;

grant select on "better_supabase"."accounting_posting_gaps" to authenticated;

grant all on "better_supabase"."accounting_posting_gaps" to service_role;

create policy bsb_accounting_posting_gaps_read on "better_supabase"."accounting_posting_gaps"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

-- The Dutch reference chart of accounts (RGS) code of each account, for the
-- annual accounts and the tax filings. An account has at most one code; a code
-- can sit on several accounts.
create table "better_supabase"."accounting_rgs_mappings" (
  "tenant_id"  uuid        not null,
  "account_id" uuid        not null references "better_supabase"."accounting_accounts" ("id")
    on delete cascade,
  "rgs_code"   text        not null constraint bsb_accounting_rgs_mappings_rgs_code_check
    check ("rgs_code" ~ '^[BW][A-Za-z]{2,29}$'),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  primary key ("tenant_id", "account_id")
);

create index "accounting_rgs_mappings_code_idx"
  on "better_supabase"."accounting_rgs_mappings" ("tenant_id", "rgs_code");

create index "accounting_rgs_mappings_account_idx"
  on "better_supabase"."accounting_rgs_mappings" ("account_id");

alter table "better_supabase"."accounting_rgs_mappings"
  enable row level security;

revoke all on "better_supabase"."accounting_rgs_mappings" from public, anon, authenticated;

grant select on "better_supabase"."accounting_rgs_mappings" to authenticated;

grant all on "better_supabase"."accounting_rgs_mappings" to service_role;

create policy bsb_accounting_rgs_mappings_read on "better_supabase"."accounting_rgs_mappings"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

-- One automatic posting run of imported transactions. posted holds
-- { transactionId, entryId, ruleId } and skipped holds
-- { transactionId, reason, detail }. A report is never changed.
create table "better_supabase"."accounting_import_reports" (
  "id"          uuid        primary key default gen_random_uuid(),
  "tenant_id"   uuid        not null,
  "report_date" date        not null,
  "source"      text        not null constraint bsb_accounting_import_reports_source_check
    check (length("source") >= 1 and length("source") <= 50),
  "posted"      jsonb       not null default '[]'::jsonb
    constraint bsb_accounting_import_reports_posted_check check (jsonb_typeof("posted") = 'array'),
  "skipped"     jsonb       not null default '[]'::jsonb
    constraint bsb_accounting_import_reports_skipped_check
    check (jsonb_typeof("skipped") = 'array'),
  "created_by"  uuid,
  "created_at"  timestamptz not null default now()
);

create index "accounting_import_reports_tenant_date_idx"
  on "better_supabase"."accounting_import_reports" ("tenant_id", "report_date" desc);

alter table "better_supabase"."accounting_import_reports"
  enable row level security;

revoke all on "better_supabase"."accounting_import_reports" from public, anon, authenticated;

grant select on "better_supabase"."accounting_import_reports" to authenticated;

grant all on "better_supabase"."accounting_import_reports" to service_role;

create policy bsb_accounting_import_reports_read on "better_supabase"."accounting_import_reports"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create or replace function "better_supabase"."ensure_accounting_defaults" (
  tenant  uuid,
  variant text default null
)
  returns void
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_account uuid;
  v_code text;
  v_journal record;
  v_n integer;
  v_variant text;
  v_suspense record;
begin
  v_variant := coalesce(ensure_accounting_defaults.variant, (select st."chart_variant" from "better_supabase"."accounting_settings" st where st."tenant_id" = ensure_accounting_defaults.tenant));
  if v_variant is null or v_variant not in ('generic', 'nl-rgs') then
    select q.variant into v_variant from (values
        ('generic', 0, (select count(*) from "better_supabase"."accounting_accounts" y where y."tenant_id" = ensure_accounting_defaults.tenant and lower(y."name") in ('bank', 'cash', 'accounts receivable', 'inventory', 'work in progress', 'tax receivable', 'fixed assets', 'accumulated depreciation', 'suspense', 'accounts payable', 'tax payable', 'deferred revenue', 'share capital', 'retained earnings', 'revenue', 'exchange gains', 'gains on asset disposals', 'cost of goods sold', 'operating expenses', 'depreciation', 'exchange losses', 'losses on asset disposals'))
      + (select count(*) from "better_supabase"."accounting_journals" y where y."tenant_id" = ensure_accounting_defaults.tenant and y."code" in ('SAL', 'PUR', 'BNK', 'CSH', 'GEN'))),
      ('nl-rgs', 1, (select count(*) from "better_supabase"."accounting_accounts" y where y."tenant_id" = ensure_accounting_defaults.tenant and lower(y."name") in ('vaste activa', 'cumulatieve afschrijvingen', 'kas', 'bank', 'debiteuren', 'voorraad', 'onderhanden werk', 'te vorderen btw', 'kruisposten', 'eigen vermogen', 'overige reserves', 'crediteuren', 'te betalen btw', 'vooruitontvangen opbrengsten', 'bedrijfskosten', 'afschrijvingen', 'kostprijs van de omzet', 'omzet', 'koerswinsten', 'boekwinst op verkoop van activa', 'koersverliezen', 'boekverlies op verkoop van activa'))
      + (select count(*) from "better_supabase"."accounting_journals" y where y."tenant_id" = ensure_accounting_defaults.tenant and y."code" in ('VK', 'IK', 'BNK', 'KAS', 'MEM')))) q(variant, n, score)
    order by q.score desc, q.n limit 1;
  end if;
  if not exists (
    select 1 from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
    where z."tenant_id" = ensure_accounting_defaults.tenant and z."role" = 'suspense' and y."archived_at" is null
  ) then
    select q.code, q.name, q.subtype into v_suspense from (values ('generic', '1900', 'Suspense', 'current_asset'), ('nl-rgs', '1900', 'Kruisposten', 'current_asset')) q(variant, code, name, subtype)
    where q.variant = v_variant;
    select q.code into v_code from unnest(array[v_suspense.code, '9999', 'SUSPENSE']) with ordinality q(code, n)
    where not exists (select 1 from "better_supabase"."accounting_accounts" y where y."tenant_id" = ensure_accounting_defaults.tenant and y."code" = q.code)
    order by q.n limit 1;
    v_code := coalesce(v_code, 'SUSPENSE-' || left(replace(gen_random_uuid()::text, '-', ''), 8));
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "normal_side")
    values (ensure_accounting_defaults.tenant, v_code, v_suspense.name, 'asset', v_suspense.subtype, 'debit')
    returning "id" into v_account;
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    values (ensure_accounting_defaults.tenant, 'suspense', v_account)
    on conflict ("tenant_id", "role") do update set "account_id" = excluded."account_id", "updated_at" = now();
  end if;
  for v_journal in select q.code, q.name, q.type from (values ('generic', 0, 'SAL', 'Sales', 'sales'), ('generic', 1, 'PUR', 'Purchases', 'purchase'), ('generic', 2, 'BNK', 'Bank', 'bank'), ('generic', 3, 'CSH', 'Cash', 'cash'), ('generic', 4, 'GEN', 'General', 'general'), ('nl-rgs', 0, 'VK', 'Verkoop', 'sales'), ('nl-rgs', 1, 'IK', 'Inkoop', 'purchase'), ('nl-rgs', 2, 'BNK', 'Bank', 'bank'), ('nl-rgs', 3, 'KAS', 'Kas', 'cash'), ('nl-rgs', 4, 'MEM', 'Memoriaal', 'general')) q(variant, n, code, name, type)
    where q.variant = v_variant order by q.n loop
    continue when exists (
      select 1 from "better_supabase"."accounting_journals" y where y."tenant_id" = ensure_accounting_defaults.tenant and y."type" = v_journal.type
    );
    v_code := v_journal.code;
    v_n := 1;
    while exists (select 1 from "better_supabase"."accounting_journals" y where y."tenant_id" = ensure_accounting_defaults.tenant and y."code" = v_code) loop
      v_n := v_n + 1;
      v_code := v_journal.code || v_n::text;
    end loop;
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    values (ensure_accounting_defaults.tenant, v_code, v_journal.name, v_journal.type,
      case when v_journal.type = 'bank' then (
        select z."account_id" from "better_supabase"."accounting_account_roles" z where z."tenant_id" = ensure_accounting_defaults.tenant and z."role" = 'bank'
      ) end);
  end loop;
end;
$$;

revoke execute
  on function "better_supabase"."ensure_accounting_defaults"(uuid, text)
  from public, anon, authenticated;

-- Sets up accounting for an organization: its functional currency and the
-- month its fiscal year starts, then the generic chart, its account roles and the default journals when it has none.
-- Neither setting changes once entries post or periods exist.
create or replace function "better_supabase"."setup_accounting" (
  tenant                  uuid,
  functional_currency     text,
  fiscal_year_start_month integer,
  chart                   text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_settings"%rowtype;
  v_currency text := upper(coalesce(nullif(trim(setup_accounting.functional_currency), ''), 'EUR'));
  v_month integer := coalesce(setup_accounting.fiscal_year_start_month, 1);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', setup_accounting.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage accounting' using errcode = '42501', hint = 'ACCOUNTING_SETTING_FORBIDDEN';
  end if;
  if v_currency !~ '^[A-Z]{3}$' then
    raise exception 'the functional currency must be an ISO 4217 code such as EUR' using errcode = '22023', hint = 'ACCOUNTING_SETTING_INVALID';
  end if;
  if v_month < 1 or v_month > 12 then
    raise exception 'the fiscal year starts in a month from 1 to 12' using errcode = '22023', hint = 'ACCOUNTING_SETTING_INVALID';
  end if;
  if setup_accounting.chart is not null and setup_accounting.chart not in ('generic', 'nl-rgs') then
    raise exception 'the chart is a variant of accounting.seeds, such as generic or nl-rgs' using errcode = '22023', hint = 'ACCOUNTING_SETTING_INVALID';
  end if;
  select * into v_row from "better_supabase"."accounting_settings" y where y."tenant_id" = setup_accounting.tenant for update;
  if found then
    if setup_accounting.functional_currency is not null and v_row."functional_currency" <> v_currency
      and exists (select 1 from "better_supabase"."accounting_entries" y where y."tenant_id" = setup_accounting.tenant and y."status" <> 'draft') then
      raise exception 'the functional currency can''t change once entries are posted' using errcode = '22023', hint = 'ACCOUNTING_SETTING_INVALID';
    end if;
    if setup_accounting.fiscal_year_start_month is not null and v_row."fiscal_year_start_month" <> v_month
      and exists (select 1 from "better_supabase"."accounting_periods" y where y."tenant_id" = setup_accounting.tenant) then
      raise exception 'the fiscal year start can''t change once periods exist' using errcode = '22023', hint = 'ACCOUNTING_SETTING_INVALID';
    end if;
    update "better_supabase"."accounting_settings" y set
      "functional_currency" = case when setup_accounting.functional_currency is null then y."functional_currency" else v_currency end,
      "fiscal_year_start_month" = case when setup_accounting.fiscal_year_start_month is null then y."fiscal_year_start_month" else v_month end,
      "chart_variant" = coalesce(setup_accounting.chart, y."chart_variant"),
      "updated_at" = now()
    where y."tenant_id" = setup_accounting.tenant
    returning * into v_row;
  else
    insert into "better_supabase"."accounting_settings" ("tenant_id", "functional_currency", "fiscal_year_start_month", "chart_variant")
    values (setup_accounting.tenant, v_currency, v_month, setup_accounting.chart)
    returning * into v_row;
  end if;
  -- Cost center and cost object are built in: every organization has both.
  insert into "better_supabase"."accounting_dimensions" ("tenant_id", "key", "name")
  values (setup_accounting.tenant, 'cost_center', 'Cost center'), (setup_accounting.tenant, 'cost_object', 'Cost object')
  on conflict ("tenant_id", "key") do nothing;
  if not exists (select 1 from "better_supabase"."accounting_accounts" y where y."tenant_id" = setup_accounting.tenant) then
    perform "better_supabase"."seed_accounting_defaults"(setup_accounting.tenant, coalesce(setup_accounting.chart, 'generic'));
  end if;
  perform "better_supabase"."ensure_accounting_defaults"(setup_accounting.tenant, setup_accounting.chart);
  return jsonb_build_object('organizationId', v_row."tenant_id", 'functionalCurrency', v_row."functional_currency", 'fiscalYearStartMonth', v_row."fiscal_year_start_month", 'lockDate', v_row."lock_date", 'chart', v_row."chart_variant", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."setup_accounting"(uuid, text, integer, text)
  from public, anon;

grant execute
  on function "better_supabase"."setup_accounting"(uuid, text, integer, text)
  to authenticated, service_role;

create or replace function "better_supabase"."setup_accounting" (
  tenant                  uuid,
  functional_currency     text    default null,
  fiscal_year_start_month integer default null
)
  returns jsonb
  language plpgsql
  security invoker
  set search_path = ''
  as $$
begin
  return "better_supabase"."setup_accounting"(setup_accounting.tenant, setup_accounting.functional_currency, setup_accounting.fiscal_year_start_month, null::text);
end;
$$;

revoke execute
  on function "better_supabase"."setup_accounting"(uuid, text, integer)
  from public, anon;

grant execute
  on function "better_supabase"."setup_accounting"(uuid, text, integer)
  to authenticated, service_role;

create or replace function "better_supabase"."get_accounting_settings" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select jsonb_build_object('organizationId', x."tenant_id", 'functionalCurrency', x."functional_currency", 'fiscalYearStartMonth', x."fiscal_year_start_month", 'lockDate', x."lock_date", 'chart', x."chart_variant", 'createdAt', x."created_at", 'updatedAt', x."updated_at") from "better_supabase"."accounting_settings" x where x."tenant_id" = get_accounting_settings.tenant
$$;

revoke execute on function "better_supabase"."get_accounting_settings"(uuid) from public, anon;

grant execute
  on function "better_supabase"."get_accounting_settings"(uuid)
  to authenticated, service_role;

-- Nothing posts on or before the lock date; null unlocks.
create or replace function "better_supabase"."set_accounting_lock_date" (
  tenant    uuid,
  lock_date date
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_settings "better_supabase"."accounting_settings"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_accounting_lock_date.tenant, 'accounting.close'), false)) then
    raise exception 'not allowed to close accounting periods' using errcode = '42501', hint = 'ACCOUNTING_SETTING_FORBIDDEN';
  end if;
  select * into v_settings from "better_supabase"."accounting_settings" st where st."tenant_id" = set_accounting_lock_date.tenant;
  if not found then
    raise exception 'accounting isn''t set up for this organization; call setup_accounting first' using errcode = 'P0002', hint = 'ACCOUNTING_SETTING_NOT_FOUND';
  end if;
  update "better_supabase"."accounting_settings" y set "lock_date" = set_accounting_lock_date.lock_date, "updated_at" = now()
  where y."tenant_id" = set_accounting_lock_date.tenant
  returning * into v_settings;
  return jsonb_build_object('organizationId', v_settings."tenant_id", 'functionalCurrency', v_settings."functional_currency", 'fiscalYearStartMonth', v_settings."fiscal_year_start_month", 'lockDate', v_settings."lock_date", 'chart', v_settings."chart_variant", 'createdAt', v_settings."created_at", 'updatedAt', v_settings."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."set_accounting_lock_date"(uuid, date)
  from public, anon;

grant execute
  on function "better_supabase"."set_accounting_lock_date"(uuid, date)
  to authenticated, service_role;

-- Creates an account, or changes one (account_id, or the account with the code).
-- An account with posted lines keeps its type. The normal side defaults to
-- debit for assets and expenses and credit for the rest; the level follows
-- the parent; the default tax code is the code a line on the account takes
-- when it names none.

create or replace function "better_supabase"."upsert_accounting_account" (
  tenant              uuid,
  code                text,
  name                text,
  type                text,
  subtype             text    default null,
  parent_id           uuid    default null,
  currency            text    default null,
  reconcilable        boolean default false,
  account_id          uuid    default null,
  normal_side         text    default null,
  default_tax_code_id uuid    default null,
  active              boolean default true
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_accounts"%rowtype;
  v_id uuid := upsert_accounting_account.account_id;
  v_currency text := upper(nullif(trim(upsert_accounting_account.currency), ''));
  v_side text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_account.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage the chart of accounts' using errcode = '42501', hint = 'ACCOUNTING_ACCOUNT_FORBIDDEN';
  end if;
  if nullif(trim(upsert_accounting_account.code), '') is null or nullif(trim(upsert_accounting_account.name), '') is null then
    raise exception 'an account needs a code and a name' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  if upsert_accounting_account.type is null or upsert_accounting_account.type not in ('asset', 'liability', 'equity', 'income', 'expense') then
    raise exception 'the account type is asset, liability, equity, income or expense' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  if upsert_accounting_account.subtype is not null and upsert_accounting_account.subtype not in ('bank', 'cash', 'receivable', 'inventory', 'current_asset', 'fixed_asset', 'payable', 'tax', 'current_liability', 'long_term_liability', 'equity', 'revenue', 'other_income', 'cogs', 'operating_expense', 'other_expense') then
    raise exception 'the subtype isn''t one of blocks.accounting.options.subtypes' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  if v_currency is not null and v_currency !~ '^[A-Z]{3}$' then
    raise exception 'the currency must be an ISO 4217 code such as EUR' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  v_side := coalesce(upsert_accounting_account.normal_side, case when upsert_accounting_account.type in ('asset', 'expense') then 'debit' else 'credit' end);
  if v_side not in ('debit', 'credit') then
    raise exception 'the normal side is debit or credit' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  if upsert_accounting_account.default_tax_code_id is not null and not exists (
    select 1 from "better_supabase"."tax_codes" y where y."id" = upsert_accounting_account.default_tax_code_id and y."tenant_id" = upsert_accounting_account.tenant
  ) then
    raise exception 'tax code not found' using errcode = 'P0002', hint = 'ACCOUNTING_TAX_CODE_NOT_FOUND';
  end if;
  if v_id is null then
    select y."id" into v_id from "better_supabase"."accounting_accounts" y
    where y."tenant_id" = upsert_accounting_account.tenant and y."code" = trim(upsert_accounting_account.code);
  end if;
  if upsert_accounting_account.parent_id is not null then
    if not exists (select 1 from "better_supabase"."accounting_accounts" y where y."id" = upsert_accounting_account.parent_id and y."tenant_id" = upsert_accounting_account.tenant) then
      raise exception 'parent account not found' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
    end if;
    if v_id is not null and exists (
      with recursive up (id) as (
        select upsert_accounting_account.parent_id
        union
        select y."parent_id" from "better_supabase"."accounting_accounts" y join up on y."id" = up.id where y."parent_id" is not null
      )
      select 1 from up where up.id = v_id
    ) then
      raise exception 'an account can''t be its own parent' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
    end if;
  end if;
  if v_id is null then
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "parent_id", "currency", "reconcilable",
      "normal_side", "default_tax_code_id", "active")
    values (upsert_accounting_account.tenant, trim(upsert_accounting_account.code), trim(upsert_accounting_account.name), upsert_accounting_account.type,
      upsert_accounting_account.subtype, upsert_accounting_account.parent_id, v_currency, coalesce(upsert_accounting_account.reconcilable, false),
      v_side, upsert_accounting_account.default_tax_code_id, coalesce(upsert_accounting_account.active, true))
    returning * into v_row;
  else
    select * into v_row from "better_supabase"."accounting_accounts" y where y."id" = v_id and y."tenant_id" = upsert_accounting_account.tenant for update;
    if not found then
      raise exception 'account not found' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
    end if;
    if exists (
      select 1 from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
      where y."account_id" = v_id and z."status" <> 'draft'
        and (v_row."type" <> upsert_accounting_account.type or (v_currency is not null and y."currency" <> v_currency))
    ) then
      raise exception 'the account has posted lines, so its type and currency stay' using errcode = '55000', hint = 'ACCOUNTING_ACCOUNT_IN_USE';
    end if;
    update "better_supabase"."accounting_accounts" y set "code" = trim(upsert_accounting_account.code), "name" = trim(upsert_accounting_account.name),
      "type" = upsert_accounting_account.type, "subtype" = upsert_accounting_account.subtype, "parent_id" = upsert_accounting_account.parent_id,
      "currency" = v_currency, "reconcilable" = coalesce(upsert_accounting_account.reconcilable, false),
      "normal_side" = v_side, "default_tax_code_id" = upsert_accounting_account.default_tax_code_id,
      "active" = coalesce(upsert_accounting_account.active, true), "updated_at" = now()
    where y."id" = v_id
    returning * into v_row;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'type', v_row."type", 'subtype', v_row."subtype", 'parentId', v_row."parent_id", 'currency', v_row."currency", 'reconcilable', v_row."reconcilable", 'normalSide', v_row."normal_side", 'level', v_row."level", 'defaultTaxCodeId', v_row."default_tax_code_id", 'active', v_row."active", 'roles', coalesce((select jsonb_agg(ar."role" order by ar."role") from "better_supabase"."accounting_account_roles" ar where ar."account_id" = v_row."id"), '[]'::jsonb), 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function
    "better_supabase"."upsert_accounting_account"(uuid, text, text, text, text, uuid, text, boolean,
    uuid, text, uuid, boolean)
  from public, anon;

grant execute
  on function
    "better_supabase"."upsert_accounting_account"(uuid, text, text, text, text, uuid, text, boolean,
    uuid, text, uuid, boolean)
  to authenticated, service_role;

-- Archives an account (nothing posts to it), or restores it. An account
-- mapped to a role, a journal or a tax code stays.
create or replace function "better_supabase"."archive_accounting_account" (
  account_id uuid,
  archived   boolean default true
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_accounts"%rowtype;
  v_was timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."accounting_accounts" y where y."id" = archive_accounting_account.account_id for update;
  if not found then
    raise exception 'account not found' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'accounting.read'), false)) then
    raise exception 'account not found' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'accounting.manage'), false)) then
    raise exception 'not allowed to manage the chart of accounts' using errcode = '42501', hint = 'ACCOUNTING_ACCOUNT_FORBIDDEN';
  end if;
  if coalesce(archive_accounting_account.archived, true)
    and exists (select 1 from "better_supabase"."accounting_account_roles" y where y."account_id" = v_row."id" and y."role" = 'suspense') then
    raise exception 'the account plays suspense; map suspense to another account first' using errcode = 'BSCFG', hint = 'ACCOUNTING_SUSPENSE_REQUIRED';
  end if;
  if coalesce(archive_accounting_account.archived, true) and (
    exists (select 1 from "better_supabase"."accounting_account_roles" y where y."account_id" = v_row."id")
    or exists (select 1 from "better_supabase"."accounting_journals" y where y."default_account_id" = v_row."id")
    or exists (select 1 from "better_supabase"."tax_codes" y where (y."sales_account_id" = v_row."id" or y."purchase_account_id" = v_row."id") and y."archived_at" is null)
  ) then
    raise exception 'the account is mapped to a role, a journal or a tax code' using errcode = '55000', hint = 'ACCOUNTING_ACCOUNT_IN_USE';
  end if;
  v_was := v_row."archived_at";
  update "better_supabase"."accounting_accounts" y set "archived_at" = case when coalesce(archive_accounting_account.archived, true) then coalesce(y."archived_at", now()) end,
    "updated_at" = now()
  where y."id" = v_row."id"
  returning * into v_row;
  if coalesce(archive_accounting_account.archived, true) and v_was is null then
    perform "better_supabase".emit_event('accounting_account.archived', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'code', v_row."code", 'name', v_row."name"), 'accounting-accounts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_account.archived',
    category => 'data',
    target_type => 'accounting_account',
    record_id => v_row."id"::text,
    target_label => v_row."code",
    summary => 'archived account ' || v_row."code",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'code', v_row."code", 'name', v_row."name")
  );
  elsif not coalesce(archive_accounting_account.archived, true) and v_was is not null then
    perform "better_supabase".emit_event('accounting_account.restored', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'code', v_row."code", 'name', v_row."name"), 'accounting-accounts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_account.restored',
    category => 'data',
    target_type => 'accounting_account',
    record_id => v_row."id"::text,
    target_label => v_row."code",
    summary => 'restored account ' || v_row."code",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'code', v_row."code", 'name', v_row."name")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'type', v_row."type", 'subtype', v_row."subtype", 'parentId', v_row."parent_id", 'currency', v_row."currency", 'reconcilable', v_row."reconcilable", 'normalSide', v_row."normal_side", 'level', v_row."level", 'defaultTaxCodeId', v_row."default_tax_code_id", 'active', v_row."active", 'roles', coalesce((select jsonb_agg(ar."role" order by ar."role") from "better_supabase"."accounting_account_roles" ar where ar."account_id" = v_row."id"), '[]'::jsonb), 'archivedAt', v_row."archived_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."archive_accounting_account"(uuid, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."archive_accounting_account"(uuid, boolean)
  to authenticated, service_role;

-- Maps a role (receivable, bank, retained_earnings) to an account; null unmaps it.
create or replace function "better_supabase"."set_accounting_account_role" (
  tenant     uuid,
  role       text,
  account_id uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_accounting_account_role.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage the chart of accounts' using errcode = '42501', hint = 'ACCOUNTING_ACCOUNT_FORBIDDEN';
  end if;
  if set_accounting_account_role.role is null or set_accounting_account_role.role not in ('receivable', 'payable', 'bank', 'revenue', 'cogs', 'inventory', 'work_in_progress', 'tax_payable', 'tax_receivable', 'deferred_revenue', 'retained_earnings', 'fx_gain', 'fx_loss', 'fixed_asset', 'accumulated_depreciation', 'depreciation_expense', 'disposal_gain', 'disposal_loss', 'expense', 'suspense') then
    raise exception 'unknown account role' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_ROLE_INVALID';
  end if;
  if set_accounting_account_role.account_id is null and set_accounting_account_role.role = 'suspense' then
    raise exception 'suspense can''t be unmapped; map it to another account instead' using errcode = 'BSCFG', hint = 'ACCOUNTING_SUSPENSE_REQUIRED';
  end if;
  if set_accounting_account_role.account_id is null then
    delete from "better_supabase"."accounting_account_roles" y where y."tenant_id" = set_accounting_account_role.tenant and y."role" = set_accounting_account_role.role;
  else
    if not exists (
      select 1 from "better_supabase"."accounting_accounts" y where y."id" = set_accounting_account_role.account_id
        and y."tenant_id" = set_accounting_account_role.tenant and y."archived_at" is null
    ) then
      raise exception 'account not found' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
    end if;
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    values (set_accounting_account_role.tenant, set_accounting_account_role.role, set_accounting_account_role.account_id)
    on conflict ("tenant_id", "role") do update set "account_id" = excluded."account_id", "updated_at" = now();
  end if;
  return coalesce((
    select jsonb_object_agg(y."role", y."account_id") from "better_supabase"."accounting_account_roles" y where y."tenant_id" = set_accounting_account_role.tenant
  ), '{}'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."set_accounting_account_role"(uuid, text, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."set_accounting_account_role"(uuid, text, uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_accounts" (
  tenant           uuid,
  include_archived boolean default false
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'type', x."type", 'subtype', x."subtype", 'parentId', x."parent_id", 'currency', x."currency", 'reconcilable', x."reconcilable", 'normalSide', x."normal_side", 'level', x."level", 'defaultTaxCodeId', x."default_tax_code_id", 'active', x."active", 'roles', coalesce((select jsonb_agg(ar."role" order by ar."role") from "better_supabase"."accounting_account_roles" ar where ar."account_id" = x."id"), '[]'::jsonb), 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."code"), '[]'::jsonb)
  from "better_supabase"."accounting_accounts" x
  where x."tenant_id" = list_accounting_accounts.tenant
    and (coalesce(list_accounting_accounts.include_archived, false) or x."archived_at" is null)
$$;

revoke execute
  on function "better_supabase"."list_accounting_accounts"(uuid, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_accounts"(uuid, boolean)
  to authenticated, service_role;

-- One keyset page of the chart of accounts by code: { items, next, more,
-- total?, facets?, count? }. Filters: type, active (lists), archived (["true"]
-- lists only the archived ones), q (code, name). Row level security decides who
-- reads.
create or replace function "better_supabase"."page_accounting_accounts" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_accounting_accounts.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 100), 1), 500);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('type', 'active') then
      raise exception 'facet is one of type, active' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'type' then (x."type")::text when 'active' then (x."active"::text)::text end) as v
      from "better_supabase"."accounting_accounts" x
      where x."tenant_id" = page_accounting_accounts.tenant
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or (x."type")::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'active' is not null and jsonb_typeof(v_filters -> 'active') <> 'null' and not (jsonb_typeof(v_filters -> 'active') = 'array' and jsonb_array_length(v_filters -> 'active') = 0)) or x."active"::text = any((case when jsonb_typeof(v_filters -> 'active') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'active')) else array[v_filters ->> 'active'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_search is null or x."code" ilike v_search or x."name" ilike v_search)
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
      select 1 from "better_supabase"."accounting_accounts" x
      where x."tenant_id" = page_accounting_accounts.tenant
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or (x."type")::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'active' is not null and jsonb_typeof(v_filters -> 'active') <> 'null' and not (jsonb_typeof(v_filters -> 'active') = 'array' and jsonb_array_length(v_filters -> 'active') = 0)) or x."active"::text = any((case when jsonb_typeof(v_filters -> 'active') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'active')) else array[v_filters ->> 'active'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_search is null or x."code" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('code', 'name') then
    raise exception 'sort is one of code, name' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'type', x."type", 'subtype', x."subtype", 'parentId', x."parent_id", 'currency', x."currency", 'reconcilable', x."reconcilable", 'normalSide', x."normal_side", 'level', x."level", 'defaultTaxCodeId', x."default_tax_code_id", 'active', x."active", 'roles', coalesce((select jsonb_agg(ar."role" order by ar."role") from "better_supabase"."accounting_account_roles" ar where ar."account_id" = x."id"), '[]'::jsonb), 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_accounts" x
      where x."tenant_id" = page_accounting_accounts.tenant
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or (x."type")::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'active' is not null and jsonb_typeof(v_filters -> 'active') <> 'null' and not (jsonb_typeof(v_filters -> 'active') = 'array' and jsonb_array_length(v_filters -> 'active') = 0)) or x."active"::text = any((case when jsonb_typeof(v_filters -> 'active') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'active')) else array[v_filters ->> 'active'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_search is null or x."code" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (x."code", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'type', x."type", 'subtype', x."subtype", 'parentId', x."parent_id", 'currency', x."currency", 'reconcilable', x."reconcilable", 'normalSide', x."normal_side", 'level', x."level", 'defaultTaxCodeId', x."default_tax_code_id", 'active', x."active", 'roles', coalesce((select jsonb_agg(ar."role" order by ar."role") from "better_supabase"."accounting_account_roles" ar where ar."account_id" = x."id"), '[]'::jsonb), 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_accounts" x
      where x."tenant_id" = page_accounting_accounts.tenant
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or (x."type")::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'active' is not null and jsonb_typeof(v_filters -> 'active') <> 'null' and not (jsonb_typeof(v_filters -> 'active') = 'array' and jsonb_array_length(v_filters -> 'active') = 0)) or x."active"::text = any((case when jsonb_typeof(v_filters -> 'active') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'active')) else array[v_filters ->> 'active'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_search is null or x."code" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (x."code" <= (v_after ->> 0)::text and ((x."code" < (v_after ->> 0)::text) or (x."code" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."code" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'type', x."type", 'subtype', x."subtype", 'parentId', x."parent_id", 'currency', x."currency", 'reconcilable', x."reconcilable", 'normalSide', x."normal_side", 'level', x."level", 'defaultTaxCodeId', x."default_tax_code_id", 'active', x."active", 'roles', coalesce((select jsonb_agg(ar."role" order by ar."role") from "better_supabase"."accounting_account_roles" ar where ar."account_id" = x."id"), '[]'::jsonb), 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_accounts" x
      where x."tenant_id" = page_accounting_accounts.tenant
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or (x."type")::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'active' is not null and jsonb_typeof(v_filters -> 'active') <> 'null' and not (jsonb_typeof(v_filters -> 'active') = 'array' and jsonb_array_length(v_filters -> 'active') = 0)) or x."active"::text = any((case when jsonb_typeof(v_filters -> 'active') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'active')) else array[v_filters ->> 'active'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_search is null or x."code" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (x."code", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."code" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'code' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'type', x."type", 'subtype', x."subtype", 'parentId', x."parent_id", 'currency', x."currency", 'reconcilable', x."reconcilable", 'normalSide', x."normal_side", 'level', x."level", 'defaultTaxCodeId', x."default_tax_code_id", 'active', x."active", 'roles', coalesce((select jsonb_agg(ar."role" order by ar."role") from "better_supabase"."accounting_account_roles" ar where ar."account_id" = x."id"), '[]'::jsonb), 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."code")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_accounts" x
      where x."tenant_id" = page_accounting_accounts.tenant
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or (x."type")::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'active' is not null and jsonb_typeof(v_filters -> 'active') <> 'null' and not (jsonb_typeof(v_filters -> 'active') = 'array' and jsonb_array_length(v_filters -> 'active') = 0)) or x."active"::text = any((case when jsonb_typeof(v_filters -> 'active') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'active')) else array[v_filters ->> 'active'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_search is null or x."code" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (x."code" <= (v_after ->> 0)::text and ((x."code" < (v_after ->> 0)::text) or (x."code" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by x."code" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'type', x."type", 'subtype', x."subtype", 'parentId', x."parent_id", 'currency', x."currency", 'reconcilable', x."reconcilable", 'normalSide', x."normal_side", 'level', x."level", 'defaultTaxCodeId', x."default_tax_code_id", 'active', x."active", 'roles', coalesce((select jsonb_agg(ar."role" order by ar."role") from "better_supabase"."accounting_account_roles" ar where ar."account_id" = x."id"), '[]'::jsonb), 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_accounts" x
      where x."tenant_id" = page_accounting_accounts.tenant
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or (x."type")::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'active' is not null and jsonb_typeof(v_filters -> 'active') <> 'null' and not (jsonb_typeof(v_filters -> 'active') = 'array' and jsonb_array_length(v_filters -> 'active') = 0)) or x."active"::text = any((case when jsonb_typeof(v_filters -> 'active') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'active')) else array[v_filters ->> 'active'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_search is null or x."code" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'type', x."type", 'subtype', x."subtype", 'parentId', x."parent_id", 'currency', x."currency", 'reconcilable', x."reconcilable", 'normalSide', x."normal_side", 'level', x."level", 'defaultTaxCodeId', x."default_tax_code_id", 'active', x."active", 'roles', coalesce((select jsonb_agg(ar."role" order by ar."role") from "better_supabase"."accounting_account_roles" ar where ar."account_id" = x."id"), '[]'::jsonb), 'archivedAt', x."archived_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_accounts" x
      where x."tenant_id" = page_accounting_accounts.tenant
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or (x."type")::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'active' is not null and jsonb_typeof(v_filters -> 'active') <> 'null' and not (jsonb_typeof(v_filters -> 'active') = 'array' and jsonb_array_length(v_filters -> 'active') = 0)) or x."active"::text = any((case when jsonb_typeof(v_filters -> 'active') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'active')) else array[v_filters ->> 'active'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_search is null or x."code" ilike v_search or x."name" ilike v_search)
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."accounting_accounts" x
      where x."tenant_id" = page_accounting_accounts.tenant
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or (x."type")::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'active' is not null and jsonb_typeof(v_filters -> 'active') <> 'null' and not (jsonb_typeof(v_filters -> 'active') = 'array' and jsonb_array_length(v_filters -> 'active') = 0)) or x."active"::text = any((case when jsonb_typeof(v_filters -> 'active') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'active')) else array[v_filters ->> 'active'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else x."archived_at" is null end)
        and (v_search is null or x."code" ilike v_search or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;

revoke execute
  on function "better_supabase"."page_accounting_accounts"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."page_accounting_accounts"(uuid, jsonb)
  to authenticated, service_role;

-- Creates a journal, or changes one (journal_id, or the journal with the code).

create or replace function "better_supabase"."upsert_accounting_journal" (
  tenant             uuid,
  code               text,
  name               text,
  type               text,
  default_account_id uuid default null,
  currency           text default null,
  journal_id         uuid default null,
  contra_account_id  uuid default null,
  bank_account_id    uuid default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_journals"%rowtype;
  v_id uuid := upsert_accounting_journal.journal_id;
  v_code text := upper(trim(upsert_accounting_journal.code));
  v_currency text := upper(nullif(trim(upsert_accounting_journal.currency), ''));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_journal.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage journals' using errcode = '42501', hint = 'ACCOUNTING_JOURNAL_FORBIDDEN';
  end if;
  if v_code is null or v_code !~ '^[A-Z0-9][A-Z0-9_-]{0,15}$' or nullif(trim(upsert_accounting_journal.name), '') is null then
    raise exception 'a journal needs a short code (letters, digits, - and _) and a name' using errcode = '22023', hint = 'ACCOUNTING_JOURNAL_INVALID';
  end if;
  if upsert_accounting_journal.type is null or upsert_accounting_journal.type not in ('sales', 'purchase', 'bank', 'cash', 'general') then
    raise exception 'the journal type is sales, purchase, bank, cash or general' using errcode = '22023', hint = 'ACCOUNTING_JOURNAL_INVALID';
  end if;
  if v_currency is not null and v_currency !~ '^[A-Z]{3}$' then
    raise exception 'the currency must be an ISO 4217 code such as EUR' using errcode = '22023', hint = 'ACCOUNTING_JOURNAL_INVALID';
  end if;
  if upsert_accounting_journal.default_account_id is not null and not exists (
    select 1 from "better_supabase"."accounting_accounts" y where y."id" = upsert_accounting_journal.default_account_id
      and y."tenant_id" = upsert_accounting_journal.tenant and y."archived_at" is null
  ) then
    raise exception 'account not found' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
  end if;
  if upsert_accounting_journal.contra_account_id is not null and not exists (
    select 1 from "better_supabase"."accounting_accounts" y where y."id" = upsert_accounting_journal.contra_account_id
      and y."tenant_id" = upsert_accounting_journal.tenant and y."archived_at" is null
  ) then
    raise exception 'contra account not found' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
  end if;
  if v_id is null then
    select y."id" into v_id from "better_supabase"."accounting_journals" y where y."tenant_id" = upsert_accounting_journal.tenant and y."code" = v_code;
  end if;
  if v_id is null then
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id", "currency", "contra_account_id", "bank_account_id")
    values (upsert_accounting_journal.tenant, v_code, trim(upsert_accounting_journal.name), upsert_accounting_journal.type, upsert_accounting_journal.default_account_id, v_currency,
      upsert_accounting_journal.contra_account_id, upsert_accounting_journal.bank_account_id)
    returning * into v_row;
  else
    update "better_supabase"."accounting_journals" y set "code" = v_code, "name" = trim(upsert_accounting_journal.name), "type" = upsert_accounting_journal.type,
      "default_account_id" = upsert_accounting_journal.default_account_id, "currency" = v_currency,
      "contra_account_id" = upsert_accounting_journal.contra_account_id, "bank_account_id" = upsert_accounting_journal.bank_account_id, "updated_at" = now()
    where y."id" = v_id and y."tenant_id" = upsert_accounting_journal.tenant
    returning * into v_row;
    if not found then
      raise exception 'journal not found' using errcode = 'P0002', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'type', v_row."type", 'defaultAccountId', v_row."default_account_id", 'currency', v_row."currency", 'contraAccountId', v_row."contra_account_id", 'bankAccountId', v_row."bank_account_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function
    "better_supabase"."upsert_accounting_journal"(uuid, text, text, text, uuid, text, uuid, uuid,
    uuid)
  from public, anon;

grant execute
  on function
    "better_supabase"."upsert_accounting_journal"(uuid, text, text, text, uuid, text, uuid, uuid,
    uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_journals" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'code', x."code", 'name', x."name", 'type', x."type", 'defaultAccountId', x."default_account_id", 'currency', x."currency", 'contraAccountId', x."contra_account_id", 'bankAccountId', x."bank_account_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."code"), '[]'::jsonb)
  from "better_supabase"."accounting_journals" x
  where x."tenant_id" = list_accounting_journals.tenant
$$;

revoke execute on function "better_supabase"."list_accounting_journals"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_accounting_journals"(uuid)
  to authenticated, service_role;

-- Creates the twelve monthly periods of a fiscal year, from the start month of
-- the calendar year fiscal_year. Periods that exist stay as they are.
create or replace function "better_supabase"."open_fiscal_year" (
  tenant      uuid,
  fiscal_year integer
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_settings "better_supabase"."accounting_settings"%rowtype;
  v_start date;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_fiscal_year.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage accounting periods' using errcode = '42501', hint = 'ACCOUNTING_PERIOD_FORBIDDEN';
  end if;
  if open_fiscal_year.fiscal_year is null or open_fiscal_year.fiscal_year < 1900 or open_fiscal_year.fiscal_year > 9998 then
    raise exception 'the fiscal year is a calendar year such as 2026' using errcode = '22023', hint = 'ACCOUNTING_PERIOD_INVALID';
  end if;
  select * into v_settings from "better_supabase"."accounting_settings" st where st."tenant_id" = open_fiscal_year.tenant;
  if not found then
    raise exception 'accounting isn''t set up for this organization; call setup_accounting first' using errcode = 'P0002', hint = 'ACCOUNTING_SETTING_NOT_FOUND';
  end if;
  v_start := make_date(open_fiscal_year.fiscal_year, v_settings."fiscal_year_start_month", 1);
  insert into "better_supabase"."accounting_periods" ("tenant_id", "fiscal_year", "number", "starts_on", "ends_on")
  select open_fiscal_year.tenant, open_fiscal_year.fiscal_year, n,
    (v_start + make_interval(months => n - 1))::date,
    (v_start + make_interval(months => n) - interval '1 day')::date
  from generate_series(1, 12) n
  on conflict ("tenant_id", "fiscal_year", "number") do nothing;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'fiscalYear', y."fiscal_year", 'number', y."number", 'startsOn', y."starts_on", 'endsOn', y."ends_on", 'status', y."status", 'closedAt', y."closed_at", 'closedBy', y."closed_by", 'lockedAt', y."locked_at", 'lockedBy', y."locked_by") order by y."number") from "better_supabase"."accounting_periods" y
    where y."tenant_id" = open_fiscal_year.tenant and y."fiscal_year" = open_fiscal_year.fiscal_year
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."open_fiscal_year"(uuid, integer) from public, anon;

grant execute
  on function "better_supabase"."open_fiscal_year"(uuid, integer)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_periods" (
  tenant      uuid,
  fiscal_year integer default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'fiscalYear', x."fiscal_year", 'number', x."number", 'startsOn', x."starts_on", 'endsOn', x."ends_on", 'status', x."status", 'closedAt', x."closed_at", 'closedBy', x."closed_by", 'lockedAt', x."locked_at", 'lockedBy', x."locked_by") order by x."starts_on"), '[]'::jsonb)
  from "better_supabase"."accounting_periods" x
  where x."tenant_id" = list_accounting_periods.tenant
    and (list_accounting_periods.fiscal_year is null or x."fiscal_year" = list_accounting_periods.fiscal_year)
$$;

revoke execute
  on function "better_supabase"."list_accounting_periods"(uuid, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_periods"(uuid, integer)
  to authenticated, service_role;

-- Creates or renames a dimension (project, department, cost center) by key.
create or replace function "better_supabase"."upsert_accounting_dimension" (
  tenant uuid,
  key    text,
  name   text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_dimensions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_dimension.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage dimensions' using errcode = '42501', hint = 'ACCOUNTING_DIMENSION_FORBIDDEN';
  end if;
  if coalesce(upsert_accounting_dimension.key, '') !~ '^[a-z][a-z0-9_]{0,62}$' or nullif(trim(upsert_accounting_dimension.name), '') is null then
    raise exception 'a dimension needs a lower-case key and a name' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_INVALID';
  end if;
  insert into "better_supabase"."accounting_dimensions" ("tenant_id", "key", "name")
  values (upsert_accounting_dimension.tenant, upsert_accounting_dimension.key, trim(upsert_accounting_dimension.name))
  on conflict ("tenant_id", "key") do update set "name" = excluded."name"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'key', v_row."key", 'name', v_row."name", 'values', coalesce((select jsonb_agg(jsonb_build_object('id', dv."id", 'code', dv."code", 'name', dv."name", 'parentId', dv."parent_value_id", 'archivedAt', dv."archived_at") order by dv."code") from "better_supabase"."accounting_dimension_values" dv where dv."dimension_id" = v_row."id"), '[]'::jsonb), 'createdAt', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."upsert_accounting_dimension"(uuid, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."upsert_accounting_dimension"(uuid, text, text)
  to authenticated, service_role;

-- Adds or renames a value of a dimension by code; archived values take no new lines.
create or replace function "better_supabase"."upsert_accounting_dimension_value" (
  dimension_id uuid,
  code         text,
  name         text,
  archived     boolean default false
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_dimension "better_supabase"."accounting_dimensions"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_dimension from "better_supabase"."accounting_dimensions" y where y."id" = upsert_accounting_dimension_value.dimension_id;
  if not found then
    raise exception 'dimension not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_dimension."tenant_id", 'accounting.read'), false)) then
    raise exception 'dimension not found' using errcode = 'P0002', hint = 'ACCOUNTING_DIMENSION_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_dimension."tenant_id", 'accounting.manage'), false)) then
    raise exception 'not allowed to manage dimensions' using errcode = '42501', hint = 'ACCOUNTING_DIMENSION_FORBIDDEN';
  end if;
  if nullif(trim(upsert_accounting_dimension_value.code), '') is null or nullif(trim(upsert_accounting_dimension_value.name), '') is null then
    raise exception 'a dimension value needs a code and a name' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_INVALID';
  end if;
  insert into "better_supabase"."accounting_dimension_values" as y ("tenant_id", "dimension_id", "code", "name", "archived_at")
  values (v_dimension."tenant_id", v_dimension."id", trim(upsert_accounting_dimension_value.code), trim(upsert_accounting_dimension_value.name),
    case when coalesce(upsert_accounting_dimension_value.archived, false) then now() end)
  on conflict ("dimension_id", "code") do update
    set "name" = excluded."name", "archived_at" = case when excluded."archived_at" is null then null else coalesce(y."archived_at", excluded."archived_at") end;
  return jsonb_build_object('id', v_dimension."id", 'organizationId', v_dimension."tenant_id", 'key', v_dimension."key", 'name', v_dimension."name", 'values', coalesce((select jsonb_agg(jsonb_build_object('id', dv."id", 'code', dv."code", 'name', dv."name", 'parentId', dv."parent_value_id", 'archivedAt', dv."archived_at") order by dv."code") from "better_supabase"."accounting_dimension_values" dv where dv."dimension_id" = v_dimension."id"), '[]'::jsonb), 'createdAt', v_dimension."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."upsert_accounting_dimension_value"(uuid, text, text, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."upsert_accounting_dimension_value"(uuid, text, text, boolean)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_dimensions" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'key', x."key", 'name', x."name", 'values', coalesce((select jsonb_agg(jsonb_build_object('id', dv."id", 'code', dv."code", 'name', dv."name", 'parentId', dv."parent_value_id", 'archivedAt', dv."archived_at") order by dv."code") from "better_supabase"."accounting_dimension_values" dv where dv."dimension_id" = x."id"), '[]'::jsonb), 'createdAt', x."created_at") order by x."key"), '[]'::jsonb)
  from "better_supabase"."accounting_dimensions" x
  where x."tenant_id" = list_accounting_dimensions.tenant
$$;

revoke execute on function "better_supabase"."list_accounting_dimensions"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_accounting_dimensions"(uuid)
  to authenticated, service_role;

-- Records what one unit of base costs in quote on a date.
create or replace function "better_supabase"."set_accounting_fx_rate" (
  tenant  uuid,
  base    text,
  quote   text,
  on_date date,
  rate    numeric
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_base text := upper(trim(set_accounting_fx_rate.base));
  v_quote text := upper(trim(set_accounting_fx_rate.quote));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_accounting_fx_rate.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage exchange rates' using errcode = '42501', hint = 'ACCOUNTING_FX_RATE_FORBIDDEN';
  end if;
  if coalesce(v_base, '') !~ '^[A-Z]{3}$' or coalesce(v_quote, '') !~ '^[A-Z]{3}$' or v_base = v_quote
    or set_accounting_fx_rate.on_date is null or coalesce(set_accounting_fx_rate.rate, 0) <= 0 then
    raise exception 'a rate needs two different ISO 4217 codes, a date and a positive rate' using errcode = '22023', hint = 'ACCOUNTING_FX_RATE_INVALID';
  end if;
  insert into "better_supabase"."accounting_fx_rates" ("tenant_id", "base", "quote", "on_date", "rate")
  values (set_accounting_fx_rate.tenant, v_base, v_quote, set_accounting_fx_rate.on_date, set_accounting_fx_rate.rate)
  on conflict ("tenant_id", "base", "quote", "on_date") do update set "rate" = excluded."rate";
  return jsonb_build_object('organizationId', set_accounting_fx_rate.tenant, 'base', v_base, 'quote', v_quote,
    'onDate', set_accounting_fx_rate.on_date, 'rate', set_accounting_fx_rate.rate::text);
end;
$$;

revoke execute
  on function "better_supabase"."set_accounting_fx_rate"(uuid, text, text, date, numeric)
  from public, anon;

grant execute
  on function "better_supabase"."set_accounting_fx_rate"(uuid, text, text, date, numeric)
  to authenticated, service_role;

-- The rate on the date or the latest before it, or the inverse of the
-- opposite pair's; ACCOUNTING_FX_RATE_MISSING when neither has one.
create or replace function "better_supabase"."accounting_fx_rate" (
  tenant  uuid,
  base    text,
  quote   text,
  on_date date
)
  returns numeric
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_base text := upper(trim(accounting_fx_rate.base));
  v_quote text := upper(trim(accounting_fx_rate.quote));
  v_rate numeric;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', accounting_fx_rate.tenant, 'accounting.read'), false)) then
    raise exception 'not allowed to read accounting' using errcode = '42501', hint = 'ACCOUNTING_FX_RATE_FORBIDDEN';
  end if;
  if v_base = v_quote then
    return 1;
  end if;
  select y."rate" into v_rate from "better_supabase"."accounting_fx_rates" y
  where y."tenant_id" = accounting_fx_rate.tenant and y."base" = v_base and y."quote" = v_quote and y."on_date" <= accounting_fx_rate.on_date
  order by y."on_date" desc limit 1;
  if v_rate is null then
    select 1 / y."rate" into v_rate from "better_supabase"."accounting_fx_rates" y
    where y."tenant_id" = accounting_fx_rate.tenant and y."base" = v_quote and y."quote" = v_base and y."on_date" <= accounting_fx_rate.on_date
    order by y."on_date" desc limit 1;
  end if;
  if v_rate is null then
    raise exception 'no exchange rate for the currency pair on or before the date' using errcode = 'P0002', hint = 'ACCOUNTING_FX_RATE_MISSING';
  end if;
  return v_rate;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_fx_rate"(uuid, text, text, date)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_fx_rate"(uuid, text, text, date)
  to authenticated, service_role;

-- The account a line of this kind posts to: the most specific setup row that
-- names one. A row for the product group beats a row for the customer group
-- only, and both beat the default row. Returns null when no row names an
-- account of the kind, which makes posting fall back to the role's account.
create or replace function "better_supabase"."accounting_posting_account" (
  tenant         uuid,
  customer_group text,
  product_group  text,
  kind           text
)
  returns uuid
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select case accounting_posting_account.kind when 'sales' then y."sales_account_id" when 'sales_discount' then y."sales_discount_account_id" when 'cogs' then y."cogs_account_id" when 'purchase' then y."purchase_account_id" end
  from "better_supabase"."accounting_posting_setup" y
  where y."tenant_id" = accounting_posting_account.tenant
    and y."customer_group" in ('', coalesce(trim(accounting_posting_account.customer_group), ''))
    and y."product_group" in ('', coalesce(trim(accounting_posting_account.product_group), ''))
    and case accounting_posting_account.kind when 'sales' then y."sales_account_id" when 'sales_discount' then y."sales_discount_account_id" when 'cogs' then y."cogs_account_id" when 'purchase' then y."purchase_account_id" end is not null
  order by (y."product_group" <> '') desc, (y."customer_group" <> '') desc
  limit 1
$$;

revoke execute
  on function "better_supabase"."accounting_posting_account"(uuid, text, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_posting_account"(uuid, text, text, text)
  to authenticated, service_role;

-- Saves the accounts for a customer group and a product group (null is the
-- default for every group). Saving a pair again replaces its accounts, and a
-- null account clears that kind. Posted entries keep the accounts they used.
create or replace function "better_supabase"."upsert_accounting_posting_setup" (
  tenant                    uuid,
  customer_group            text default null,
  product_group             text default null,
  sales_account_id          uuid default null,
  sales_discount_account_id uuid default null,
  cogs_account_id           uuid default null,
  purchase_account_id       uuid default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_customer text := coalesce(trim(upsert_accounting_posting_setup.customer_group), '');
  v_product text := coalesce(trim(upsert_accounting_posting_setup.product_group), '');
  v_row "better_supabase"."accounting_posting_setup"%rowtype;
  v_id uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_posting_setup.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage the posting setup' using errcode = '42501', hint = 'ACCOUNTING_POSTING_SETUP_FORBIDDEN';
  end if;
  if length(v_customer) > 100 or length(v_product) > 100 then
    raise exception 'a group is at most 100 characters' using errcode = '22023', hint = 'ACCOUNTING_POSTING_SETUP_INVALID';
  end if;
  if upsert_accounting_posting_setup.sales_account_id is null and upsert_accounting_posting_setup.sales_discount_account_id is null
    and upsert_accounting_posting_setup.cogs_account_id is null and upsert_accounting_posting_setup.purchase_account_id is null then
    raise exception 'a setup names at least one account; delete the setup to clear it' using errcode = '22023', hint = 'ACCOUNTING_POSTING_SETUP_INVALID';
  end if;
  for v_id in select q.id from unnest(array[upsert_accounting_posting_setup.sales_account_id, upsert_accounting_posting_setup.sales_discount_account_id,
    upsert_accounting_posting_setup.cogs_account_id, upsert_accounting_posting_setup.purchase_account_id]) q(id) where q.id is not null loop
    if not exists (
      select 1 from "better_supabase"."accounting_accounts" y where y."id" = v_id
        and y."tenant_id" = upsert_accounting_posting_setup.tenant and y."archived_at" is null
    ) then
      raise exception 'account not found' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
    end if;
  end loop;
  insert into "better_supabase"."accounting_posting_setup" ("tenant_id", "customer_group", "product_group", "sales_account_id", "sales_discount_account_id", "cogs_account_id", "purchase_account_id")
  values (upsert_accounting_posting_setup.tenant, v_customer, v_product, upsert_accounting_posting_setup.sales_account_id,
    upsert_accounting_posting_setup.sales_discount_account_id, upsert_accounting_posting_setup.cogs_account_id, upsert_accounting_posting_setup.purchase_account_id)
  on conflict ("tenant_id", "customer_group", "product_group") do update set
    "sales_account_id" = excluded."sales_account_id", "sales_discount_account_id" = excluded."sales_discount_account_id",
    "cogs_account_id" = excluded."cogs_account_id", "purchase_account_id" = excluded."purchase_account_id", "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('organizationId', v_row."tenant_id", 'customerGroup', nullif(v_row."customer_group", ''), 'productGroup', nullif(v_row."product_group", ''), 'salesAccountId', v_row."sales_account_id", 'salesDiscountAccountId', v_row."sales_discount_account_id", 'cogsAccountId', v_row."cogs_account_id", 'purchaseAccountId', v_row."purchase_account_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function
    "better_supabase"."upsert_accounting_posting_setup"(uuid, text, text, uuid, uuid, uuid, uuid)
  from public, anon;

grant execute
  on function
    "better_supabase"."upsert_accounting_posting_setup"(uuid, text, text, uuid, uuid, uuid, uuid)
  to authenticated, service_role;

-- Deletes the setup of a customer group and a product group (null is the
-- default). Posted entries are not touched.
create or replace function "better_supabase"."delete_accounting_posting_setup" (
  tenant         uuid,
  customer_group text default null,
  product_group  text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_posting_setup"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', delete_accounting_posting_setup.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage the posting setup' using errcode = '42501', hint = 'ACCOUNTING_POSTING_SETUP_FORBIDDEN';
  end if;
  delete from "better_supabase"."accounting_posting_setup" y
  where y."tenant_id" = delete_accounting_posting_setup.tenant
    and y."customer_group" = coalesce(trim(delete_accounting_posting_setup.customer_group), '')
    and y."product_group" = coalesce(trim(delete_accounting_posting_setup.product_group), '')
  returning * into v_row;
  if not found then
    raise exception 'posting setup not found' using errcode = 'P0002', hint = 'ACCOUNTING_POSTING_SETUP_NOT_FOUND';
  end if;
  return jsonb_build_object('organizationId', v_row."tenant_id", 'customerGroup', nullif(v_row."customer_group", ''), 'productGroup', nullif(v_row."product_group", ''), 'salesAccountId', v_row."sales_account_id", 'salesDiscountAccountId', v_row."sales_discount_account_id", 'cogsAccountId', v_row."cogs_account_id", 'purchaseAccountId', v_row."purchase_account_id", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."delete_accounting_posting_setup"(uuid, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."delete_accounting_posting_setup"(uuid, text, text)
  to authenticated, service_role;

-- Every setup row of the organization: the default first, then by group.
create or replace function "better_supabase"."list_accounting_posting_setup" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('organizationId', x."tenant_id", 'customerGroup', nullif(x."customer_group", ''), 'productGroup', nullif(x."product_group", ''), 'salesAccountId', x."sales_account_id", 'salesDiscountAccountId', x."sales_discount_account_id", 'cogsAccountId', x."cogs_account_id", 'purchaseAccountId', x."purchase_account_id", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."customer_group", x."product_group"), '[]'::jsonb)
  from "better_supabase"."accounting_posting_setup" x
  where x."tenant_id" = list_accounting_posting_setup.tenant
$$;

revoke execute on function "better_supabase"."list_accounting_posting_setup"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_accounting_posting_setup"(uuid)
  to authenticated, service_role;

-- The combinations in use that no setup row covers yet, most used first.
create or replace function "better_supabase"."list_accounting_posting_gaps" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('customerGroup', nullif(x."customer_group", ''), 'productGroup', nullif(x."product_group", ''), 'kind', x."kind", 'uses', x."uses"::text, 'firstSeenAt', x."first_seen_at", 'lastSeenAt', x."last_seen_at")
    order by x."uses" desc, x."customer_group", x."product_group", x."kind"), '[]'::jsonb)
  from "better_supabase"."accounting_posting_gaps" x
  where x."tenant_id" = list_accounting_posting_gaps.tenant
    and "better_supabase"."accounting_posting_account"(x."tenant_id", x."customer_group", x."product_group", x."kind") is null
$$;

revoke execute on function "better_supabase"."list_accounting_posting_gaps"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_accounting_posting_gaps"(uuid)
  to authenticated, service_role;

-- Records that a line asked for a combination no setup row covered. Called by
-- accounting_post_source; the setup page reads what it collects.
create or replace function "better_supabase"."accounting_posting_gap" (
  tenant         uuid,
  customer_group text,
  product_group  text,
  kind           text
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
begin
  if accounting_posting_gap.kind is null or accounting_posting_gap.kind not in ('sales', 'sales_discount', 'cogs', 'purchase') then
    raise exception 'unknown posting account kind' using errcode = '22023', hint = 'ACCOUNTING_POSTING_SETUP_INVALID';
  end if;
  insert into "better_supabase"."accounting_posting_gaps" ("tenant_id", "customer_group", "product_group", "kind")
  values (accounting_posting_gap.tenant, coalesce(trim(accounting_posting_gap.customer_group), ''), coalesce(trim(accounting_posting_gap.product_group), ''), accounting_posting_gap.kind)
  on conflict ("tenant_id", "customer_group", "product_group", "kind") do update set
    "uses" = "better_supabase"."accounting_posting_gaps"."uses" + 1, "last_seen_at" = now();
end;
$$;

revoke execute
  on function "better_supabase"."accounting_posting_gap"(uuid, text, text, text)
  from public, anon, authenticated;

-- Posts a draft entry: balanced in the functional currency, dated in an open
-- period after the lock date, with known dimension values; then numbers it per
-- journal and fiscal year. Called by the posting, reversal and year close
-- functions; closing skips the closed period and lock date checks. A locked
-- period refuses every post. A ledger import (import mode) may post into a
-- closed period, and the organization's lock date still applies to it.
create or replace function "better_supabase"."accounting_post" (
  entry_id uuid,
  closing  boolean default false
)
  returns "better_supabase"."accounting_entries"
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_entries"%rowtype;
  v_settings "better_supabase"."accounting_settings"%rowtype;
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_journal "better_supabase"."accounting_journals"%rowtype;
  v_total numeric;
  v_credits numeric;
  v_count integer;
  v_sequence integer;
begin
  select * into v_row from "better_supabase"."accounting_entries" y where y."id" = accounting_post.entry_id for update;
  if not found then
    raise exception 'entry not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTRY_NOT_FOUND';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'a posted entry can''t change; reverse it' using errcode = '55000', hint = 'ACCOUNTING_ENTRY_POSTED';
  end if;
  select * into v_settings from "better_supabase"."accounting_settings" st where st."tenant_id" = v_row."tenant_id";
  if not found then
    raise exception 'accounting isn''t set up for this organization; call setup_accounting first' using errcode = 'P0002', hint = 'ACCOUNTING_SETTING_NOT_FOUND';
  end if;
  select count(*), coalesce(sum(y."debit"), 0), coalesce(sum(y."credit"), 0) into v_count, v_total, v_credits
  from "better_supabase"."accounting_entry_lines" y where y."entry_id" = v_row."id";
  if v_count < 2 then
    raise exception 'an entry needs at least two lines' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  if v_total <> v_credits then
    raise exception 'the debits and credits of the entry differ in the functional currency' using errcode = '23514', hint = 'ACCOUNTING_ENTRY_UNBALANCED';
  end if;
  if exists (
    select 1 from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_accounts" z on z."id" = y."account_id"
    where y."entry_id" = v_row."id" and (z."archived_at" is not null or not z."active")
  ) then
    raise exception 'an account of the entry is archived or inactive' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
  end if;
  perform "better_supabase"."accounting_apply_dimension_rules"(v_row."id",
    coalesce(accounting_post.closing, false) or better_supabase.import_run() is not null
    or v_row."reverses_id" is not null
    or v_row."source_type" in ('fx_revaluation', 'fiscal_year', 'opening_balance', 'allocation'));
  if exists (
    select 1 from "better_supabase"."accounting_entry_lines" y, jsonb_each(y."dimensions") dim
    where y."entry_id" = v_row."id"
      and (jsonb_typeof(dim.value) <> 'string' or not exists (
        select 1 from "better_supabase"."accounting_dimensions" z join "better_supabase"."accounting_dimension_values" w on w."dimension_id" = z."id"
        where z."tenant_id" = v_row."tenant_id" and z."key" = dim.key
          and w."code" = dim.value #>> '{}' and w."archived_at" is null
      ))
  ) then
    raise exception 'a line names a dimension or value that doesn''t exist or is archived' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_INVALID';
  end if;
  select * into v_period from "better_supabase"."accounting_periods" y
  where y."tenant_id" = v_row."tenant_id" and v_row."entry_date" >= y."starts_on" and v_row."entry_date" <= y."ends_on";
  if not found then
    raise exception 'no period covers the entry date; open its fiscal year first' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  if v_period."status" = 'locked' then
    raise exception 'the entry date is in a locked period' using errcode = '55000', hint = 'ACCOUNTING_PERIOD_LOCKED';
  end if;
  if not coalesce(accounting_post.closing, false) and (
    (v_period."status" = 'closed' and better_supabase.import_run() is null)
    or (v_settings."lock_date" is not null and v_row."entry_date" <= v_settings."lock_date")
  ) then
    raise exception 'the entry date is in a closed period or on or before the lock date' using errcode = '55000', hint = 'ACCOUNTING_PERIOD_CLOSED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_accounting_entry_post"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  select * into v_journal from "better_supabase"."accounting_journals" y where y."id" = v_row."journal_id";
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_journal."id"::text || ':' || v_period."fiscal_year"::text, 0));
  select coalesce(max(y."sequence"), 0) + 1 into v_sequence from "better_supabase"."accounting_entries" y
  where y."journal_id" = v_journal."id" and y."fiscal_year" = v_period."fiscal_year";
  update "better_supabase"."accounting_entries" y set "status" = 'posted', "fiscal_year" = v_period."fiscal_year", "sequence" = v_sequence,
    "number" = v_journal."code" || '-' || v_period."fiscal_year"::text || '-' || lpad(v_sequence::text, 5, '0'),
    "period_id" = v_period."id", "posted_at" = now(), "posted_by" = auth.uid(), "updated_at" = now()
  where y."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('accounting_entry.posted', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'journalId', v_row."journal_id", 'number', v_row."number", 'entryDate', v_row."entry_date", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversesId', v_row."reverses_id", 'total', v_total::text), 'accounting-entries/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_entry.posted',
    category => 'data',
    target_type => 'accounting_entry',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'posted entry ' || v_row."number",
    summary_params => jsonb_build_object('number', v_row."number"),
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'journalId', v_row."journal_id", 'number', v_row."number", 'entryDate', v_row."entry_date", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversesId', v_row."reverses_id", 'total', v_total::text)
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_accounting_entry_post"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return v_row;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_post"(uuid, boolean)
  from public, anon, authenticated;

-- Creates a draft entry, or replaces a draft's header and lines (entry_id).
-- Each line names an account (accountId or accountCode) and a debit or a
-- credit in minor units of the functional currency. A line in another
-- currency gives amountCurrency (signed, positive is a debit) and either the
-- functional amount or an fxRate; without both, the rate on the entry date
-- converts it.

create or replace function "better_supabase"."upsert_accounting_entry" (
  journal_id  uuid,
  entry_date  date,
  lines       jsonb,
  memo        text  default null,
  reference   text  default null,
  source_type text  default null,
  source_id   text  default null,
  entry_id    uuid  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_journal "better_supabase"."accounting_journals"%rowtype;
  v_settings "better_supabase"."accounting_settings"%rowtype;
  v_row "better_supabase"."accounting_entries"%rowtype;
  v_line record;
  v_account "better_supabase"."accounting_accounts"%rowtype;
  v_currency text;
  v_debit bigint;
  v_credit bigint;
  v_amount bigint;
  v_rate numeric;
  v_functional bigint;
  v_tax uuid;
  v_party uuid;
  v_dimensions jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_journal from "better_supabase"."accounting_journals" y where y."id" = upsert_accounting_entry.journal_id;
  if not found then
    raise exception 'journal not found' using errcode = 'P0002', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_journal."tenant_id", 'accounting.read'), false)) then
    raise exception 'journal not found' using errcode = 'P0002', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_journal."tenant_id", 'accounting.write'), false)) then
    raise exception 'not allowed to write accounting entries' using errcode = '42501', hint = 'ACCOUNTING_ENTRY_FORBIDDEN';
  end if;
  select * into v_settings from "better_supabase"."accounting_settings" st where st."tenant_id" = v_journal."tenant_id";
  if not found then
    raise exception 'accounting isn''t set up for this organization; call setup_accounting first' using errcode = 'P0002', hint = 'ACCOUNTING_SETTING_NOT_FOUND';
  end if;
  if upsert_accounting_entry.entry_date is null then
    raise exception 'an entry needs a date' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  if jsonb_typeof(upsert_accounting_entry.lines) is distinct from 'array' or jsonb_array_length(upsert_accounting_entry.lines) < 2 then
    raise exception 'an entry needs at least two lines' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  if (upsert_accounting_entry.source_type is null) <> (upsert_accounting_entry.source_id is null)
    or coalesce(upsert_accounting_entry.source_type, 'x') !~ '^[a-z][a-z0-9_]{0,62}$' then
    raise exception 'source_type (lower-case) and source_id go together' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  if upsert_accounting_entry.source_type is not null and exists (
    select 1 from "better_supabase"."accounting_entries" y
    where y."tenant_id" = v_journal."tenant_id" and y."source_type" = upsert_accounting_entry.source_type
      and y."source_id" = upsert_accounting_entry.source_id and y."status" <> 'reversed'
      and y."id" is distinct from upsert_accounting_entry.entry_id
  ) then
    raise exception 'the source already has an entry; reverse it first' using errcode = '23505', hint = 'ACCOUNTING_ENTRY_DUPLICATE';
  end if;
  if upsert_accounting_entry.entry_id is null then
    insert into "better_supabase"."accounting_entries" ("tenant_id", "journal_id", "entry_date", "reference", "source_type", "source_id", "memo", "created_by", "period_id")
    values (v_journal."tenant_id", v_journal."id", upsert_accounting_entry.entry_date, nullif(trim(upsert_accounting_entry.reference), ''),
      upsert_accounting_entry.source_type, upsert_accounting_entry.source_id, nullif(trim(upsert_accounting_entry.memo), ''), auth.uid(),
      (select y."id" from "better_supabase"."accounting_periods" y where y."tenant_id" = v_journal."tenant_id" and upsert_accounting_entry.entry_date >= y."starts_on" and upsert_accounting_entry.entry_date <= y."ends_on"))
    returning * into v_row;
  else
    select * into v_row from "better_supabase"."accounting_entries" y where y."id" = upsert_accounting_entry.entry_id and y."tenant_id" = v_journal."tenant_id" for update;
    if not found then
      raise exception 'entry not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTRY_NOT_FOUND';
    end if;
    if v_row."status" <> 'draft' then
      raise exception 'a posted entry can''t change; reverse it' using errcode = '55000', hint = 'ACCOUNTING_ENTRY_POSTED';
    end if;
    delete from "better_supabase"."accounting_entry_lines" y where y."entry_id" = v_row."id";
    update "better_supabase"."accounting_entries" y set "journal_id" = v_journal."id", "entry_date" = upsert_accounting_entry.entry_date,
      "reference" = nullif(trim(upsert_accounting_entry.reference), ''), "source_type" = upsert_accounting_entry.source_type,
      "source_id" = upsert_accounting_entry.source_id, "memo" = nullif(trim(upsert_accounting_entry.memo), ''), "memo_key" = case when y."memo" is not distinct from nullif(trim(upsert_accounting_entry.memo), '') then y."memo_key" end, "memo_params" = case when y."memo" is not distinct from nullif(trim(upsert_accounting_entry.memo), '') then y."memo_params" end,
      "period_id" = (select z."id" from "better_supabase"."accounting_periods" z where z."tenant_id" = v_journal."tenant_id" and upsert_accounting_entry.entry_date >= z."starts_on" and upsert_accounting_entry.entry_date <= z."ends_on"),
      "updated_at" = now()
    where y."id" = v_row."id"
    returning * into v_row;
  end if;
  for v_line in select q.value, q.ordinality from jsonb_array_elements(upsert_accounting_entry.lines) with ordinality q loop
    if jsonb_typeof(v_line.value) is distinct from 'object' then
      raise exception 'every line is an object' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
    end if;
    if coalesce(v_line.value ->> 'accountId', '') ~ '^[0-9a-fA-F-]{36}$' then
      select * into v_account from "better_supabase"."accounting_accounts" y where y."id" = (v_line.value ->> 'accountId')::uuid and y."tenant_id" = v_journal."tenant_id";
    else
      select * into v_account from "better_supabase"."accounting_accounts" y where y."code" = v_line.value ->> 'accountCode' and y."tenant_id" = v_journal."tenant_id";
    end if;
    if v_account."id" is null or v_account."archived_at" is not null then
      raise exception 'a line''s account doesn''t exist here or is archived' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
    end if;
    if not v_account."active" then
      raise exception 'a line''s account is inactive' using errcode = '22023', hint = 'ACCOUNTING_ACCOUNT_INVALID';
    end if;
    if coalesce(v_line.value ->> 'debit', '0') !~ '^[0-9]{1,18}$' or coalesce(v_line.value ->> 'credit', '0') !~ '^[0-9]{1,18}$'
      or coalesce(v_line.value ->> 'amountCurrency', '0') !~ '^-?[0-9]{1,18}$'
      or coalesce(v_line.value ->> 'taxAmount', '0') !~ '^[0-9]{1,18}$'
      or coalesce(v_line.value ->> 'fxRate', '1') !~ '^[0-9]+(\.[0-9]+)?$' then
      raise exception 'debit and credit are non-negative integers, amountCurrency an integer and fxRate a positive decimal' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
    end if;
    v_debit := coalesce((v_line.value ->> 'debit')::bigint, 0);
    v_credit := coalesce((v_line.value ->> 'credit')::bigint, 0);
    v_currency := upper(coalesce(nullif(v_line.value ->> 'currency', ''), v_settings."functional_currency"));
    if v_currency !~ '^[A-Z]{3}$' then
      raise exception 'a line''s currency must be an ISO 4217 code such as EUR' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
    end if;
    if v_account."currency" is not null and v_account."currency" <> v_currency then
      raise exception 'the account takes lines in its own currency only' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
    end if;
    v_rate := null;
    if v_currency = v_settings."functional_currency" then
      v_amount := v_debit - v_credit;
    else
      v_amount := (v_line.value ->> 'amountCurrency')::bigint;
      if v_amount is null or v_amount = 0 then
        raise exception 'a line in another currency needs a non-zero amountCurrency' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
      end if;
      v_rate := coalesce((v_line.value ->> 'fxRate')::numeric,
        "better_supabase"."accounting_fx_rate"(v_journal."tenant_id", v_currency, v_settings."functional_currency", upsert_accounting_entry.entry_date));
      if v_rate <= 0 then
        raise exception 'fxRate must be positive' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
      end if;
      if v_debit = 0 and v_credit = 0 then
        v_functional := round(abs(v_amount) * v_rate)::bigint;
        if v_amount > 0 then
          v_debit := v_functional;
        else
          v_credit := v_functional;
        end if;
      elsif (v_amount > 0) <> (v_debit > 0) then
        raise exception 'amountCurrency and the functional amount must be on the same side' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
      end if;
    end if;
    if (v_debit = 0) = (v_credit = 0) then
      raise exception 'every line has either a debit or a credit' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
    end if;
    v_tax := case when v_line.value ? 'taxCodeId' then null else v_account."default_tax_code_id" end;
    if v_line.value ->> 'taxCodeId' is not null then
      select y."id" into v_tax from "better_supabase"."tax_codes" y
      where y."id"::text = v_line.value ->> 'taxCodeId' and y."tenant_id" = v_journal."tenant_id";
      if v_tax is null then
        raise exception 'tax code not found' using errcode = 'P0002', hint = 'ACCOUNTING_TAX_CODE_NOT_FOUND';
      end if;
    end if;
    if coalesce(v_line.value ->> 'partyId', '00000000-0000-0000-0000-000000000000') !~ '^[0-9a-fA-F-]{36}$' then
      raise exception 'partyId must be a uuid' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
    end if;
    v_party := (v_line.value ->> 'partyId')::uuid;
    if coalesce((v_line.value ->> 'taxAmount')::bigint, 0) > v_debit + v_credit then
      raise exception 'a line''s taxAmount can''t exceed its amount' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
    end if;
    v_dimensions := coalesce(v_line.value -> 'dimensions', '{}'::jsonb);
    if jsonb_typeof(v_dimensions) = 'null' then
      v_dimensions := '{}'::jsonb;
    end if;
    if jsonb_typeof(v_dimensions) <> 'object' then
      raise exception 'a line''s dimensions are an object of dimension keys to value codes' using errcode = '22023', hint = 'ACCOUNTING_DIMENSION_INVALID';
    end if;
    insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency",
      "amount_currency", "fx_rate", "tax_code_id", "tax_amount", "party_id", "dimensions", "description")
    values (v_journal."tenant_id", v_row."id", v_line.ordinality, v_account."id", v_debit, v_credit, v_currency,
      v_amount, v_rate, v_tax, coalesce((v_line.value ->> 'taxAmount')::bigint, 0), v_party, v_dimensions, nullif(trim(v_line.value ->> 'description'), ''));
  end loop;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'journalId', v_row."journal_id", 'number', v_row."number", 'fiscalYear', v_row."fiscal_year", 'entryDate', v_row."entry_date", 'periodId', v_row."period_id", 'status', v_row."status", 'reference', v_row."reference", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversesId', v_row."reverses_id", 'memo', v_row."memo", 'memoKey', v_row."memo_key", 'memoParams', v_row."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = v_row."id"), 0)::text, 'postedAt', v_row."posted_at", 'postedBy', v_row."posted_by", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'lines', coalesce((select jsonb_agg(jsonb_build_object('id', el."id", 'accountId', el."account_id", 'accountCode', ea."code", 'accountName', ea."name", 'debit', el."debit"::text, 'credit', el."credit"::text, 'currency', el."currency", 'amountCurrency', el."amount_currency"::text, 'fxRate', el."fx_rate"::text, 'taxCodeId', el."tax_code_id", 'taxAmount', el."tax_amount"::text, 'partyId', el."party_id", 'dimensions', el."dimensions", 'description', el."description") order by el."position", el."id") from "better_supabase"."accounting_entry_lines" el join "better_supabase"."accounting_accounts" ea on ea."id" = el."account_id" where el."entry_id" = v_row."id"), '[]'::jsonb));
end;
$$;

revoke execute
  on function
    "better_supabase"."upsert_accounting_entry"(uuid, date, jsonb, text, text, text, text, uuid)
  from public, anon;

grant execute
  on function
    "better_supabase"."upsert_accounting_entry"(uuid, date, jsonb, text, text, text, text, uuid)
  to authenticated, service_role;

-- @bsb-human-only
create or replace function "better_supabase"."post_accounting_entry" (
  entry_id uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_entries"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."accounting_entries" y where y."id" = post_accounting_entry.entry_id;
  if not found then
    raise exception 'entry not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTRY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'accounting.read'), false)) then
    raise exception 'entry not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTRY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'accounting.post'), false)) then
    raise exception 'not allowed to post accounting entries' using errcode = '42501', hint = 'ACCOUNTING_ENTRY_FORBIDDEN';
  end if;
  v_row := "better_supabase"."accounting_post"(v_row."id");
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'journalId', v_row."journal_id", 'number', v_row."number", 'fiscalYear', v_row."fiscal_year", 'entryDate', v_row."entry_date", 'periodId', v_row."period_id", 'status', v_row."status", 'reference', v_row."reference", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversesId', v_row."reverses_id", 'memo', v_row."memo", 'memoKey', v_row."memo_key", 'memoParams', v_row."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = v_row."id"), 0)::text, 'postedAt', v_row."posted_at", 'postedBy', v_row."posted_by", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'lines', coalesce((select jsonb_agg(jsonb_build_object('id', el."id", 'accountId', el."account_id", 'accountCode', ea."code", 'accountName', ea."name", 'debit', el."debit"::text, 'credit', el."credit"::text, 'currency', el."currency", 'amountCurrency', el."amount_currency"::text, 'fxRate', el."fx_rate"::text, 'taxCodeId', el."tax_code_id", 'taxAmount', el."tax_amount"::text, 'partyId', el."party_id", 'dimensions', el."dimensions", 'description', el."description") order by el."position", el."id") from "better_supabase"."accounting_entry_lines" el join "better_supabase"."accounting_accounts" ea on ea."id" = el."account_id" where el."entry_id" = v_row."id"), '[]'::jsonb));
end;
$$;

revoke execute on function "better_supabase"."post_accounting_entry"(uuid) from public, anon;

grant execute
  on function "better_supabase"."post_accounting_entry"(uuid)
  to authenticated, service_role;

-- Reverses a posted entry with a new entry of opposite lines, dated
-- entry_date (default the original's date), and marks the original reversed.
-- Called by reverse_accounting_entry and when a block undoes a document.
create or replace function "better_supabase"."accounting_reverse" (
  entry_id   uuid,
  entry_date date default null
)
  returns "better_supabase"."accounting_entries"
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_entries"%rowtype;
  v_reversal "better_supabase"."accounting_entries"%rowtype;
begin
  select * into v_row from "better_supabase"."accounting_entries" y where y."id" = accounting_reverse.entry_id for update;
  if not found then
    raise exception 'entry not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTRY_NOT_FOUND';
  end if;
  if v_row."status" = 'reversed' then
    raise exception 'the entry is already reversed' using errcode = 'PT409', hint = 'ACCOUNTING_ENTRY_REVERSED';
  end if;
  if v_row."status" <> 'posted' then
    raise exception 'only a posted entry can be reversed; delete a draft instead' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_accounting_entry_reverse"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  insert into "better_supabase"."accounting_entries" ("tenant_id", "journal_id", "entry_date", "reference", "reverses_id", "memo", "memo_key", "memo_params", "created_by")
  values (v_row."tenant_id", v_row."journal_id", coalesce(accounting_reverse.entry_date, v_row."entry_date"), v_row."number",
    v_row."id", 'Reversal of ' || v_row."number", 'accounting.reversal', jsonb_build_object('number', v_row."number"), auth.uid())
  returning * into v_reversal;
  insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency",
    "amount_currency", "fx_rate", "tax_code_id", "party_id", "dimensions", "description")
  select y."tenant_id", v_reversal."id", y."position", y."account_id", y."credit", y."debit", y."currency",
    -y."amount_currency", y."fx_rate", y."tax_code_id", y."party_id", y."dimensions", y."description"
  from "better_supabase"."accounting_entry_lines" y where y."entry_id" = v_row."id";
  v_reversal := "better_supabase"."accounting_post"(v_reversal."id");
  update "better_supabase"."accounting_entries" y set "status" = 'reversed', "updated_at" = now() where y."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('accounting_entry.reversed', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'journalId', v_row."journal_id", 'number', v_row."number", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversalId', v_reversal."id"), 'accounting-entries/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_entry.reversed',
    category => 'data',
    target_type => 'accounting_entry',
    record_id => v_row."id"::text,
    target_label => v_row."number",
    summary => 'reversed entry ' || v_row."number" || ' with ' || v_reversal."number",
    summary_params => jsonb_build_object('number', v_row."number", 'reversalNumber', v_reversal."number"),
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'journalId', v_row."journal_id", 'number', v_row."number", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversalId', v_reversal."id")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_accounting_entry_reverse"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return v_reversal;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_reverse"(uuid, date)
  from public, anon, authenticated;

-- @bsb-human-only
create or replace function "better_supabase"."reverse_accounting_entry" (
  entry_id   uuid,
  entry_date date default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_entries"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."accounting_entries" y where y."id" = reverse_accounting_entry.entry_id;
  if not found then
    raise exception 'entry not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTRY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'accounting.read'), false)) then
    raise exception 'entry not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTRY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'accounting.post'), false)) then
    raise exception 'not allowed to post accounting entries' using errcode = '42501', hint = 'ACCOUNTING_ENTRY_FORBIDDEN';
  end if;
  v_row := "better_supabase"."accounting_reverse"(v_row."id", reverse_accounting_entry.entry_date);
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'journalId', v_row."journal_id", 'number', v_row."number", 'fiscalYear', v_row."fiscal_year", 'entryDate', v_row."entry_date", 'periodId', v_row."period_id", 'status', v_row."status", 'reference', v_row."reference", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversesId', v_row."reverses_id", 'memo', v_row."memo", 'memoKey', v_row."memo_key", 'memoParams', v_row."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = v_row."id"), 0)::text, 'postedAt', v_row."posted_at", 'postedBy', v_row."posted_by", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'lines', coalesce((select jsonb_agg(jsonb_build_object('id', el."id", 'accountId', el."account_id", 'accountCode', ea."code", 'accountName', ea."name", 'debit', el."debit"::text, 'credit', el."credit"::text, 'currency', el."currency", 'amountCurrency', el."amount_currency"::text, 'fxRate', el."fx_rate"::text, 'taxCodeId', el."tax_code_id", 'taxAmount', el."tax_amount"::text, 'partyId', el."party_id", 'dimensions', el."dimensions", 'description', el."description") order by el."position", el."id") from "better_supabase"."accounting_entry_lines" el join "better_supabase"."accounting_accounts" ea on ea."id" = el."account_id" where el."entry_id" = v_row."id"), '[]'::jsonb));
end;
$$;

revoke execute
  on function "better_supabase"."reverse_accounting_entry"(uuid, date)
  from public, anon;

grant execute
  on function "better_supabase"."reverse_accounting_entry"(uuid, date)
  to authenticated, service_role;

create or replace function "better_supabase"."delete_accounting_entry" (
  entry_id uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_entries"%rowtype;
  v_json jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."accounting_entries" y where y."id" = delete_accounting_entry.entry_id for update;
  if not found then
    raise exception 'entry not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTRY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'accounting.read'), false)) then
    raise exception 'entry not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTRY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'accounting.write'), false)) then
    raise exception 'not allowed to write accounting entries' using errcode = '42501', hint = 'ACCOUNTING_ENTRY_FORBIDDEN';
  end if;
  if v_row."status" <> 'draft' then
    raise exception 'a posted entry can''t change; reverse it' using errcode = '55000', hint = 'ACCOUNTING_ENTRY_POSTED';
  end if;
  v_json := jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'journalId', v_row."journal_id", 'number', v_row."number", 'fiscalYear', v_row."fiscal_year", 'entryDate', v_row."entry_date", 'periodId', v_row."period_id", 'status', v_row."status", 'reference', v_row."reference", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversesId', v_row."reverses_id", 'memo', v_row."memo", 'memoKey', v_row."memo_key", 'memoParams', v_row."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = v_row."id"), 0)::text, 'postedAt', v_row."posted_at", 'postedBy', v_row."posted_by", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'lines', coalesce((select jsonb_agg(jsonb_build_object('id', el."id", 'accountId', el."account_id", 'accountCode', ea."code", 'accountName', ea."name", 'debit', el."debit"::text, 'credit', el."credit"::text, 'currency', el."currency", 'amountCurrency', el."amount_currency"::text, 'fxRate', el."fx_rate"::text, 'taxCodeId', el."tax_code_id", 'taxAmount', el."tax_amount"::text, 'partyId', el."party_id", 'dimensions', el."dimensions", 'description', el."description") order by el."position", el."id") from "better_supabase"."accounting_entry_lines" el join "better_supabase"."accounting_accounts" ea on ea."id" = el."account_id" where el."entry_id" = v_row."id"), '[]'::jsonb));
  delete from "better_supabase"."accounting_entries" y where y."id" = v_row."id";
  return v_json;
end;
$$;

revoke execute on function "better_supabase"."delete_accounting_entry"(uuid) from public, anon;

grant execute
  on function "better_supabase"."delete_accounting_entry"(uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."get_accounting_entry" (
  entry_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'journalId', x."journal_id", 'number', x."number", 'fiscalYear', x."fiscal_year", 'entryDate', x."entry_date", 'periodId', x."period_id", 'status', x."status", 'reference', x."reference", 'sourceType', x."source_type", 'sourceId', x."source_id", 'reversesId', x."reverses_id", 'memo', x."memo", 'memoKey', x."memo_key", 'memoParams', x."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = x."id"), 0)::text, 'postedAt', x."posted_at", 'postedBy', x."posted_by", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'lines', coalesce((select jsonb_agg(jsonb_build_object('id', el."id", 'accountId', el."account_id", 'accountCode', ea."code", 'accountName', ea."name", 'debit', el."debit"::text, 'credit', el."credit"::text, 'currency', el."currency", 'amountCurrency', el."amount_currency"::text, 'fxRate', el."fx_rate"::text, 'taxCodeId', el."tax_code_id", 'taxAmount', el."tax_amount"::text, 'partyId', el."party_id", 'dimensions', el."dimensions", 'description', el."description") order by el."position", el."id") from "better_supabase"."accounting_entry_lines" el join "better_supabase"."accounting_accounts" ea on ea."id" = el."account_id" where el."entry_id" = x."id"), '[]'::jsonb)) from "better_supabase"."accounting_entries" x where x."id" = get_accounting_entry.entry_id
$$;

revoke execute on function "better_supabase"."get_accounting_entry"(uuid) from public, anon;

grant execute
  on function "better_supabase"."get_accounting_entry"(uuid)
  to authenticated, service_role;

-- Entries, the newest first, without their lines.
create or replace function "better_supabase"."list_accounting_entries" (
  tenant     uuid,
  journal_id uuid    default null,
  status     text    default null,
  since      date    default null,
  until      date    default null,
  page_size  integer default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(z.entry order by z.entry_date desc, z.created_at desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'journalId', x."journal_id", 'number', x."number", 'fiscalYear', x."fiscal_year", 'entryDate', x."entry_date", 'periodId', x."period_id", 'status', x."status", 'reference', x."reference", 'sourceType', x."source_type", 'sourceId', x."source_id", 'reversesId', x."reverses_id", 'memo', x."memo", 'memoKey', x."memo_key", 'memoParams', x."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = x."id"), 0)::text, 'postedAt', x."posted_at", 'postedBy', x."posted_by", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as entry, x."entry_date" as entry_date, x."created_at" as created_at
    from "better_supabase"."accounting_entries" x
    where x."tenant_id" = list_accounting_entries.tenant
      and (list_accounting_entries.journal_id is null or x."journal_id" = list_accounting_entries.journal_id)
      and (list_accounting_entries.status is null or x."status" = list_accounting_entries.status)
      and (list_accounting_entries.since is null or x."entry_date" >= list_accounting_entries.since)
      and (list_accounting_entries.until is null or x."entry_date" <= list_accounting_entries.until)
    order by x."entry_date" desc, x."created_at" desc
    limit least(greatest(coalesce(list_accounting_entries.page_size, 50), 1), 500)
  ) z
$$;

revoke execute
  on function "better_supabase"."list_accounting_entries"(uuid, uuid, text, date, date, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_entries"(uuid, uuid, text, date, date, integer)
  to authenticated, service_role;

-- One keyset page of entries, the newest first, without their lines: { items,
-- next, more, total?, facets?, count? }. Filters: status, journalId (lists),
-- since and until (dates), q (number, reference, memo). Row level security
-- decides who reads.
create or replace function "better_supabase"."page_accounting_entries" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_accounting_entries.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 500);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status') then
      raise exception 'facet is one of status' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text end) as v
      from "better_supabase"."accounting_entries" x
      where x."tenant_id" = page_accounting_entries.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'journalId' is not null and jsonb_typeof(v_filters -> 'journalId') <> 'null' and not (jsonb_typeof(v_filters -> 'journalId') = 'array' and jsonb_array_length(v_filters -> 'journalId') = 0)) or x."journal_id"::text = any((case when jsonb_typeof(v_filters -> 'journalId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'journalId')) else array[v_filters ->> 'journalId'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, '') is null or x."entry_date" >= (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, ''))::date)
        and (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, '') is null or x."entry_date" <= (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, ''))::date)
        and (v_search is null or x."reference" ilike v_search or x."memo" ilike v_search or x."number" ilike v_search)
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
      select 1 from "better_supabase"."accounting_entries" x
      where x."tenant_id" = page_accounting_entries.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'journalId' is not null and jsonb_typeof(v_filters -> 'journalId') <> 'null' and not (jsonb_typeof(v_filters -> 'journalId') = 'array' and jsonb_array_length(v_filters -> 'journalId') = 0)) or x."journal_id"::text = any((case when jsonb_typeof(v_filters -> 'journalId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'journalId')) else array[v_filters ->> 'journalId'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, '') is null or x."entry_date" >= (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, ''))::date)
        and (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, '') is null or x."entry_date" <= (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, ''))::date)
        and (v_search is null or x."reference" ilike v_search or x."memo" ilike v_search or x."number" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('entryDate', 'createdAt') then
    raise exception 'sort is one of entryDate, createdAt' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'journalId', x."journal_id", 'number', x."number", 'fiscalYear', x."fiscal_year", 'entryDate', x."entry_date", 'periodId', x."period_id", 'status', x."status", 'reference', x."reference", 'sourceType', x."source_type", 'sourceId', x."source_id", 'reversesId', x."reverses_id", 'memo', x."memo", 'memoKey', x."memo_key", 'memoParams', x."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = x."id"), 0)::text, 'postedAt', x."posted_at", 'postedBy', x."posted_by", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."entry_date")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_entries" x
      where x."tenant_id" = page_accounting_entries.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'journalId' is not null and jsonb_typeof(v_filters -> 'journalId') <> 'null' and not (jsonb_typeof(v_filters -> 'journalId') = 'array' and jsonb_array_length(v_filters -> 'journalId') = 0)) or x."journal_id"::text = any((case when jsonb_typeof(v_filters -> 'journalId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'journalId')) else array[v_filters ->> 'journalId'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, '') is null or x."entry_date" >= (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, ''))::date)
        and (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, '') is null or x."entry_date" <= (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, ''))::date)
        and (v_search is null or x."reference" ilike v_search or x."memo" ilike v_search or x."number" ilike v_search)
        and (v_after is null or (x."entry_date" >= (v_after ->> 0)::date and ((x."entry_date" > (v_after ->> 0)::date) or (x."entry_date" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."entry_date" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" < (v_after ->> 2)::uuid))))
      order by x."entry_date" asc, x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'journalId', x."journal_id", 'number', x."number", 'fiscalYear', x."fiscal_year", 'entryDate', x."entry_date", 'periodId', x."period_id", 'status', x."status", 'reference', x."reference", 'sourceType', x."source_type", 'sourceId', x."source_id", 'reversesId', x."reverses_id", 'memo', x."memo", 'memoKey', x."memo_key", 'memoParams', x."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = x."id"), 0)::text, 'postedAt', x."posted_at", 'postedBy', x."posted_by", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."entry_date")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_entries" x
      where x."tenant_id" = page_accounting_entries.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'journalId' is not null and jsonb_typeof(v_filters -> 'journalId') <> 'null' and not (jsonb_typeof(v_filters -> 'journalId') = 'array' and jsonb_array_length(v_filters -> 'journalId') = 0)) or x."journal_id"::text = any((case when jsonb_typeof(v_filters -> 'journalId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'journalId')) else array[v_filters ->> 'journalId'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, '') is null or x."entry_date" >= (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, ''))::date)
        and (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, '') is null or x."entry_date" <= (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, ''))::date)
        and (v_search is null or x."reference" ilike v_search or x."memo" ilike v_search or x."number" ilike v_search)
        and (v_after is null or (x."entry_date", x."created_at", x."id") < ((v_after ->> 0)::date, (v_after ->> 1)::timestamptz, (v_after ->> 2)::uuid))
      order by x."entry_date" desc, x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'entryDate' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'journalId', x."journal_id", 'number', x."number", 'fiscalYear', x."fiscal_year", 'entryDate', x."entry_date", 'periodId', x."period_id", 'status', x."status", 'reference', x."reference", 'sourceType', x."source_type", 'sourceId', x."source_id", 'reversesId', x."reverses_id", 'memo', x."memo", 'memoKey', x."memo_key", 'memoParams', x."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = x."id"), 0)::text, 'postedAt', x."posted_at", 'postedBy', x."posted_by", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."entry_date")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_entries" x
      where x."tenant_id" = page_accounting_entries.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'journalId' is not null and jsonb_typeof(v_filters -> 'journalId') <> 'null' and not (jsonb_typeof(v_filters -> 'journalId') = 'array' and jsonb_array_length(v_filters -> 'journalId') = 0)) or x."journal_id"::text = any((case when jsonb_typeof(v_filters -> 'journalId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'journalId')) else array[v_filters ->> 'journalId'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, '') is null or x."entry_date" >= (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, ''))::date)
        and (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, '') is null or x."entry_date" <= (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, ''))::date)
        and (v_search is null or x."reference" ilike v_search or x."memo" ilike v_search or x."number" ilike v_search)
        and (v_after is null or (x."entry_date" >= (v_after ->> 0)::date and ((x."entry_date" > (v_after ->> 0)::date) or (x."entry_date" = (v_after ->> 0)::date and x."created_at" < (v_after ->> 1)::timestamptz) or (x."entry_date" = (v_after ->> 0)::date and x."created_at" = (v_after ->> 1)::timestamptz and x."id" < (v_after ->> 2)::uuid))))
      order by x."entry_date" asc, x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'entryDate' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'journalId', x."journal_id", 'number', x."number", 'fiscalYear', x."fiscal_year", 'entryDate', x."entry_date", 'periodId', x."period_id", 'status', x."status", 'reference', x."reference", 'sourceType', x."source_type", 'sourceId', x."source_id", 'reversesId', x."reverses_id", 'memo', x."memo", 'memoKey', x."memo_key", 'memoParams', x."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = x."id"), 0)::text, 'postedAt', x."posted_at", 'postedBy', x."posted_by", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."entry_date")::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_entries" x
      where x."tenant_id" = page_accounting_entries.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'journalId' is not null and jsonb_typeof(v_filters -> 'journalId') <> 'null' and not (jsonb_typeof(v_filters -> 'journalId') = 'array' and jsonb_array_length(v_filters -> 'journalId') = 0)) or x."journal_id"::text = any((case when jsonb_typeof(v_filters -> 'journalId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'journalId')) else array[v_filters ->> 'journalId'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, '') is null or x."entry_date" >= (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, ''))::date)
        and (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, '') is null or x."entry_date" <= (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, ''))::date)
        and (v_search is null or x."reference" ilike v_search or x."memo" ilike v_search or x."number" ilike v_search)
        and (v_after is null or (x."entry_date", x."created_at", x."id") < ((v_after ->> 0)::date, (v_after ->> 1)::timestamptz, (v_after ->> 2)::uuid))
      order by x."entry_date" desc, x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'journalId', x."journal_id", 'number', x."number", 'fiscalYear', x."fiscal_year", 'entryDate', x."entry_date", 'periodId', x."period_id", 'status', x."status", 'reference', x."reference", 'sourceType', x."source_type", 'sourceId', x."source_id", 'reversesId', x."reverses_id", 'memo', x."memo", 'memoKey', x."memo_key", 'memoParams', x."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = x."id"), 0)::text, 'postedAt', x."posted_at", 'postedBy', x."posted_by", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_entries" x
      where x."tenant_id" = page_accounting_entries.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'journalId' is not null and jsonb_typeof(v_filters -> 'journalId') <> 'null' and not (jsonb_typeof(v_filters -> 'journalId') = 'array' and jsonb_array_length(v_filters -> 'journalId') = 0)) or x."journal_id"::text = any((case when jsonb_typeof(v_filters -> 'journalId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'journalId')) else array[v_filters ->> 'journalId'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, '') is null or x."entry_date" >= (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, ''))::date)
        and (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, '') is null or x."entry_date" <= (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, ''))::date)
        and (v_search is null or x."reference" ilike v_search or x."memo" ilike v_search or x."number" ilike v_search)
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'ACCOUNTING_ENTRY_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'journalId', x."journal_id", 'number', x."number", 'fiscalYear', x."fiscal_year", 'entryDate', x."entry_date", 'periodId', x."period_id", 'status', x."status", 'reference', x."reference", 'sourceType', x."source_type", 'sourceId', x."source_id", 'reversesId', x."reverses_id", 'memo', x."memo", 'memoKey', x."memo_key", 'memoParams', x."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = x."id"), 0)::text, 'postedAt', x."posted_at", 'postedBy', x."posted_by", 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."accounting_entries" x
      where x."tenant_id" = page_accounting_entries.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'journalId' is not null and jsonb_typeof(v_filters -> 'journalId') <> 'null' and not (jsonb_typeof(v_filters -> 'journalId') = 'array' and jsonb_array_length(v_filters -> 'journalId') = 0)) or x."journal_id"::text = any((case when jsonb_typeof(v_filters -> 'journalId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'journalId')) else array[v_filters ->> 'journalId'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, '') is null or x."entry_date" >= (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, ''))::date)
        and (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, '') is null or x."entry_date" <= (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, ''))::date)
        and (v_search is null or x."reference" ilike v_search or x."memo" ilike v_search or x."number" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."accounting_entries" x
      where x."tenant_id" = page_accounting_entries.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'journalId' is not null and jsonb_typeof(v_filters -> 'journalId') <> 'null' and not (jsonb_typeof(v_filters -> 'journalId') = 'array' and jsonb_array_length(v_filters -> 'journalId') = 0)) or x."journal_id"::text = any((case when jsonb_typeof(v_filters -> 'journalId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'journalId')) else array[v_filters ->> 'journalId'] end)::text[]))
        and (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, '') is null or x."entry_date" >= (nullif(case when jsonb_typeof(v_filters -> 'since') = 'array' then v_filters #>> '{since,0}' else v_filters ->> 'since' end, ''))::date)
        and (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, '') is null or x."entry_date" <= (nullif(case when jsonb_typeof(v_filters -> 'until') = 'array' then v_filters #>> '{until,0}' else v_filters ->> 'until' end, ''))::date)
        and (v_search is null or x."reference" ilike v_search or x."memo" ilike v_search or x."number" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;

revoke execute
  on function "better_supabase"."page_accounting_entries"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."page_accounting_entries"(uuid, jsonb)
  to authenticated, service_role;

-- Opens the fiscal years that follow the last one, twelve monthly periods each,
-- until one covers entry_date, so documents keep booking after year-end. Does
-- nothing before the books' last period, without any period, or for a date more
-- than a year from today.
create or replace function "better_supabase"."accounting_continue_periods" (
  tenant     uuid,
  entry_date date
)
  returns void
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_start date;
begin
  if accounting_continue_periods.entry_date > current_date + interval '1 year' then
    return;
  end if;
  loop
    select max(y."ends_on") + 1 into v_start from "better_supabase"."accounting_periods" y where y."tenant_id" = accounting_continue_periods.tenant;
    exit when v_start is null or accounting_continue_periods.entry_date < v_start;
    insert into "better_supabase"."accounting_periods" ("tenant_id", "fiscal_year", "number", "starts_on", "ends_on")
    select accounting_continue_periods.tenant, extract(year from v_start)::integer, n,
      (v_start + make_interval(months => n - 1))::date,
      (v_start + make_interval(months => n) - interval '1 day')::date
    from generate_series(1, 12) n
    on conflict ("tenant_id", "fiscal_year", "number") do nothing;
    exit when not found;
  end loop;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_continue_periods"(uuid, date)
  from public, anon, authenticated;

-- The date a document dated entry_date books on: its own date while its period
-- is open and after the lock date, else the first day after the lock date in
-- the next open period. Without such a period it returns entry_date.
create or replace function "better_supabase"."accounting_booking_date" (
  tenant     uuid,
  entry_date date
)
  returns date
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_lock date;
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_next date;
begin
  perform "better_supabase"."accounting_continue_periods"(accounting_booking_date.tenant, accounting_booking_date.entry_date);
  select y."lock_date" into v_lock from "better_supabase"."accounting_settings" y where y."tenant_id" = accounting_booking_date.tenant;
  select * into v_period from "better_supabase"."accounting_periods" y where y."tenant_id" = accounting_booking_date.tenant
    and accounting_booking_date.entry_date >= y."starts_on" and accounting_booking_date.entry_date <= y."ends_on";
  if not found or (v_period."status" = 'open' and (v_lock is null or accounting_booking_date.entry_date > v_lock)) then
    return accounting_booking_date.entry_date;
  end if;
  perform "better_supabase"."accounting_continue_periods"(accounting_booking_date.tenant, current_date);
  select greatest(y."starts_on", v_lock + 1) into v_next from "better_supabase"."accounting_periods" y
  where y."tenant_id" = accounting_booking_date.tenant and y."status" = 'open'
    and y."ends_on" > accounting_booking_date.entry_date and (v_lock is null or y."ends_on" > v_lock)
  order by y."starts_on" limit 1;
  return coalesce(v_next, accounting_booking_date.entry_date);
end;
$$;

revoke execute
  on function "better_supabase"."accounting_booking_date"(uuid, date)
  from public, anon, authenticated;

-- Books a block's document once: the block's lines function describes the
-- entry in the document's currency with account roles, and this resolves the
-- roles, tax codes and exchange rates, then saves the entry in the source's
-- journal type and posts it (autoPost). A document dated in a closed period or
-- on or before the lock date books in the next open period (closedPeriods). A document books once until its entry is reversed, so
-- calling it again returns the same entry. Returns null when the organization
-- hasn't set up accounting or the document has nothing to book. A document
-- whose reverses names another source's entry (sourceType, sourceId) books as
-- that entry's reversal: it posts at once, links reverses and marks the entry
-- reversed; with no such entry it books nothing, and a draft is deleted.
create or replace function "better_supabase"."accounting_post_source" (
  source_type text,
  source_id   text
)
  returns uuid
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_doc jsonb;
  v_kind text;
  v_tenant uuid;
  v_settings "better_supabase"."accounting_settings"%rowtype;
  v_journal "better_supabase"."accounting_journals"%rowtype;
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_row "better_supabase"."accounting_entries"%rowtype;
  v_original "better_supabase"."accounting_entries"%rowtype;
  v_date date;
  v_booked date;
  v_line record;
  v_amount bigint;
  v_functional bigint;
  v_rate numeric;
  v_snapshot numeric;
  v_settles boolean := false;
  v_fx uuid;
  v_currency text;
  v_account uuid;
  v_posting text;
  v_customer_group text;
  v_product_group text;
  v_tax "better_supabase"."tax_codes"%rowtype;
  v_diff bigint;
  v_largest integer;
  v_accounts uuid[] := '{}';
  v_functionals bigint[] := '{}';
  v_amounts bigint[] := '{}';
  v_currencies text[] := '{}';
  v_rates numeric[] := '{}';
  v_taxes uuid[] := '{}';
  v_parties uuid[] := '{}';
  v_dimensions jsonb[] := '{}';
  v_descriptions text[] := '{}';
begin
  if accounting_post_source.source_type is null or accounting_post_source.source_id is null
    or accounting_post_source.source_type not in ('stock_movement', 'invoice', 'invoice_payment', 'invoice_charge', 'invoice_discount', 'invoice_write_off', 'invoice_party_payment', 'invoice_credit_application', 'invoice_payment_reversal', 'asset_depreciation', 'asset_disposal', 'lease_rent', 'lease_payment', 'expense_report', 'expense_reimbursement', 'gift', 'production_order', 'bank_transaction', 'till_count', 'till_deposit', 'stored_value_issue', 'stored_value_release', 'stored_value_refund') then
    raise exception 'no installed block books this source type' using errcode = '22023', hint = 'ACCOUNTING_SOURCE_INVALID';
  end if;
  v_doc := case accounting_post_source.source_type
    when 'stock_movement' then "better_supabase"."accounting_stock_movement_lines"(accounting_post_source.source_id)
    when 'invoice' then "better_supabase"."accounting_invoice_lines"(accounting_post_source.source_id)
    when 'invoice_payment' then "better_supabase"."accounting_invoice_payment_lines"(accounting_post_source.source_id)
    when 'invoice_charge' then "better_supabase"."accounting_invoice_charge_lines"(accounting_post_source.source_id)
    when 'invoice_discount' then "better_supabase"."accounting_invoice_discount_lines"(accounting_post_source.source_id)
    when 'invoice_write_off' then "better_supabase"."accounting_invoice_write_off_lines"(accounting_post_source.source_id)
    when 'invoice_party_payment' then "better_supabase"."accounting_invoice_party_payment_lines"(accounting_post_source.source_id)
    when 'invoice_credit_application' then "better_supabase"."accounting_invoice_credit_application_lines"(accounting_post_source.source_id)
    when 'invoice_payment_reversal' then "better_supabase"."accounting_invoice_payment_reversal_lines"(accounting_post_source.source_id)
    when 'asset_depreciation' then "better_supabase"."accounting_asset_depreciation_lines"(accounting_post_source.source_id)
    when 'asset_disposal' then "better_supabase"."accounting_asset_disposal_lines"(accounting_post_source.source_id)
    when 'lease_rent' then "better_supabase"."accounting_lease_rent_lines"(accounting_post_source.source_id)
    when 'lease_payment' then "better_supabase"."accounting_lease_payment_lines"(accounting_post_source.source_id)
    when 'expense_report' then "better_supabase"."accounting_expense_report_lines"(accounting_post_source.source_id)
    when 'expense_reimbursement' then "better_supabase"."accounting_expense_reimbursement_lines"(accounting_post_source.source_id)
    when 'gift' then "better_supabase"."accounting_gift_lines"(accounting_post_source.source_id)
    when 'production_order' then "better_supabase"."accounting_production_order_lines"(accounting_post_source.source_id)
    when 'bank_transaction' then "better_supabase"."accounting_bank_transaction_lines"(accounting_post_source.source_id)
    when 'till_count' then "better_supabase"."accounting_till_count_lines"(accounting_post_source.source_id)
    when 'till_deposit' then "better_supabase"."accounting_till_deposit_lines"(accounting_post_source.source_id)
    when 'stored_value_issue' then "better_supabase"."accounting_stored_value_issue_lines"(accounting_post_source.source_id)
    when 'stored_value_release' then "better_supabase"."accounting_stored_value_release_lines"(accounting_post_source.source_id)
    when 'stored_value_refund' then "better_supabase"."accounting_stored_value_refund_lines"(accounting_post_source.source_id)
  end;
  v_kind := case accounting_post_source.source_type
    when 'stock_movement' then 'general'
    when 'invoice' then 'sales'
    when 'invoice_payment' then 'bank'
    when 'invoice_charge' then 'sales'
    when 'invoice_discount' then 'general'
    when 'invoice_write_off' then 'general'
    when 'invoice_party_payment' then 'bank'
    when 'invoice_credit_application' then 'general'
    when 'invoice_payment_reversal' then 'bank'
    when 'asset_depreciation' then 'general'
    when 'asset_disposal' then 'general'
    when 'lease_rent' then 'sales'
    when 'lease_payment' then 'bank'
    when 'expense_report' then 'purchase'
    when 'expense_reimbursement' then 'bank'
    when 'gift' then 'bank'
    when 'production_order' then 'general'
    when 'bank_transaction' then 'bank'
    when 'till_count' then 'cash'
    when 'till_deposit' then 'bank'
    when 'stored_value_issue' then 'bank'
    when 'stored_value_release' then 'general'
    when 'stored_value_refund' then 'bank'
  end;
  if v_doc is null or jsonb_typeof(v_doc -> 'lines') is distinct from 'array' then
    return null;
  end if;
  v_tenant := (v_doc ->> 'organizationId')::uuid;
  select * into v_settings from "better_supabase"."accounting_settings" y where y."tenant_id" = v_tenant;
  if not found then
    return null;
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'accounting-source:' || v_tenant::text || ':' || accounting_post_source.source_type || ':' || accounting_post_source.source_id, 0));
  select * into v_row from "better_supabase"."accounting_entries" y
  where y."tenant_id" = v_tenant and y."source_type" = accounting_post_source.source_type
    and y."source_id" = accounting_post_source.source_id and y."status" <> 'reversed';
  if found then
    return v_row."id";
  end if;
  if jsonb_typeof(v_doc -> 'reverses') = 'object' then
    select * into v_original from "better_supabase"."accounting_entries" y
    where y."tenant_id" = v_tenant and y."source_type" = v_doc -> 'reverses' ->> 'sourceType'
      and y."source_id" = v_doc -> 'reverses' ->> 'sourceId' and y."status" <> 'reversed'
    for update;
    if not found then
      return null;
    end if;
    if v_original."status" = 'draft' then
      delete from "better_supabase"."accounting_entries" y where y."id" = v_original."id";
      return null;
    end if;
  end if;
  v_date := coalesce((v_doc ->> 'entryDate')::date, current_date);
  v_booked := "better_supabase"."accounting_booking_date"(v_tenant, v_date);
  v_kind := coalesce(v_doc ->> 'journal', v_kind);
  if coalesce(v_doc ->> 'journalId', '') ~ '^[0-9a-fA-F-]{36}$' then
    select * into v_journal from "better_supabase"."accounting_journals" y
    where y."tenant_id" = v_tenant and y."id" = (v_doc ->> 'journalId')::uuid;
  end if;
  if v_journal."id" is null then
    select * into v_journal from "better_supabase"."accounting_journals" y
    where y."tenant_id" = v_tenant and y."type" = v_kind order by y."code" limit 1;
  end if;
  if v_journal."id" is null then
    raise exception 'the organization has no journal of the type this document books in' using errcode = 'BSCFG', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
  end if;
  for v_line in select q.value from jsonb_array_elements(v_doc -> 'lines') q loop
    v_amount := coalesce((v_line.value ->> 'debit')::bigint, 0) - coalesce((v_line.value ->> 'credit')::bigint, 0);
    continue when v_amount = 0;
    v_tax := null;
    if v_line.value ->> 'taxCode' is not null then
      select * into v_tax from "better_supabase"."tax_codes" y
      where y."tenant_id" = v_tenant and y."code" = v_line.value ->> 'taxCode' and y."archived_at" is null
      order by y."legal_entity_id" nulls first limit 1;
    end if;
    if v_tax."id" is null and coalesce(v_line.value ->> 'taxRateBps', '') ~ '^[0-9]{1,6}$' then
      select * into v_tax from "better_supabase"."tax_codes" y
      where y."tenant_id" = v_tenant and "better_supabase"."tax_rate_on"(y."id", v_date) = (v_line.value ->> 'taxRateBps')::integer
        and y."type" = case when v_journal."type" = 'purchase' then 'purchase' else 'sales' end
        and y."archived_at" is null
      order by y."legal_entity_id" nulls first, y."code" limit 1;
    end if;
    v_account := null;
    if v_line.value ->> 'role' in ('tax_payable', 'tax_receivable') and v_tax."id" is not null then
      v_account := case when v_tax."type" = 'purchase' then v_tax."purchase_account_id"
        else coalesce(v_tax."sales_account_id", v_tax."purchase_account_id") end;
      -- A code without an account books to the account of the tax role.
      if v_account is null then
        select y."id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = v_line.value ->> 'role' and y."archived_at" is null;
      end if;
    elsif coalesce(v_line.value ->> 'accountId', '') ~ '^[0-9a-fA-F-]{36}$' then
      select y."id" into v_account from "better_supabase"."accounting_accounts" y where y."id" = (v_line.value ->> 'accountId')::uuid and y."tenant_id" = v_tenant and y."archived_at" is null;
    elsif v_line.value ->> 'accountCode' is not null then
      select y."id" into v_account from "better_supabase"."accounting_accounts" y where y."code" = v_line.value ->> 'accountCode' and y."tenant_id" = v_tenant and y."archived_at" is null;
    elsif v_line.value ->> 'role' is not null then
      -- The posting setup matrix decides the account of a sales, discount, cost
      -- of goods or purchase line; the role's account is the fallback.
      v_posting := coalesce(nullif(v_line.value ->> 'postingAccount', ''),
        case when v_line.value ->> 'role' = 'revenue' then 'sales'
          when v_line.value ->> 'role' = 'cogs' then 'cogs'
          when v_line.value ->> 'role' = 'expense' and v_journal."type" = 'purchase' then 'purchase' end);
      if v_posting in ('sales', 'sales_discount', 'cogs', 'purchase') then
        v_customer_group := coalesce(nullif(trim(v_line.value ->> 'customerGroup'), ''), nullif(trim(v_doc ->> 'customerGroup'), ''), '');
        v_product_group := coalesce(nullif(trim(v_line.value ->> 'productGroup'), ''), '');
        v_account := "better_supabase"."accounting_posting_account"(v_tenant, v_customer_group, v_product_group, v_posting);
        if v_account is null and (v_customer_group <> '' or v_product_group <> '') then
          perform "better_supabase"."accounting_posting_gap"(v_tenant, v_customer_group, v_product_group, v_posting);
          raise warning 'ACCOUNTING_POSTING_SETUP_MISSING: no posting setup names a % account for customer group "%" and product group "%"; the role account is used', v_posting, v_customer_group, v_product_group;
        end if;
      end if;
      if v_account is null then
        select y."id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = v_line.value ->> 'role' and y."archived_at" is null;
      end if;
    end if;
    if v_account is null then
      select y."id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = 'suspense' and y."archived_at" is null;
    end if;
    if v_account is null then
      raise exception 'no account plays the role a document line needs, and no account plays suspense' using errcode = 'BSCFG', hint = 'ACCOUNTING_ROLE_UNMAPPED';
    end if;
    v_currency := upper(coalesce(v_line.value ->> 'currency', v_doc ->> 'currency', v_settings."functional_currency"));
    v_rate := null;
    v_functional := v_amount;
    if v_currency <> v_settings."functional_currency" then
      v_rate := "better_supabase"."accounting_fx_rate"(v_tenant, v_currency, v_settings."functional_currency", v_date);
      -- A line that settles another document's open balance (a payment on an
      -- invoice) is carried at the rate snapshot the entry of that document
      -- stored when it was issued; the cash side stays at today's rate, and the
      -- difference goes to fx_gain or fx_loss below.
      v_snapshot := null;
      if jsonb_typeof(v_line.value -> 'settles') = 'object' then
        select z."fx_rate" into v_snapshot from "better_supabase"."accounting_entry_lines" z
        join "better_supabase"."accounting_entries" n on n."id" = z."entry_id"
        where n."tenant_id" = v_tenant and n."source_type" = v_line.value -> 'settles' ->> 'sourceType'
          and n."source_id" = v_line.value -> 'settles' ->> 'sourceId' and n."status" = 'posted'
          and z."account_id" = v_account and z."currency" = v_currency and z."fx_rate" is not null
        order by n."entry_date", z."position" limit 1;
        if v_snapshot is not null then
          v_rate := v_snapshot;
          v_settles := true;
        end if;
      end if;
      v_functional := round(v_amount * v_rate)::bigint;
      continue when v_functional = 0;
    end if;
    v_accounts := v_accounts || v_account;
    v_functionals := v_functionals || v_functional;
    v_amounts := v_amounts || v_amount;
    v_currencies := v_currencies || v_currency;
    v_rates := v_rates || v_rate;
    v_taxes := v_taxes || v_tax."id";
    v_parties := v_parties || case when coalesce(v_line.value ->> 'partyId', '') ~ '^[0-9a-fA-F-]{36}$' then (v_line.value ->> 'partyId')::uuid end;
    v_dimensions := v_dimensions || case when jsonb_typeof(v_line.value -> 'dimensions') = 'object' then v_line.value -> 'dimensions' else '{}'::jsonb end;
    v_descriptions := v_descriptions || left(nullif(trim(v_line.value ->> 'description'), ''), 500);
  end loop;
  if coalesce(array_length(v_accounts, 1), 0) < 2 then
    return null;
  end if;
  select coalesce(sum(u), 0) into v_diff from unnest(v_functionals) u;
  -- A settlement books what the exchange rate moved since the document was
  -- issued as a realized gain (a credit) or loss (a debit).
  if v_settles and v_diff <> 0 then
    select y."id" into v_fx from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = case when v_diff > 0 then 'fx_gain' else 'fx_loss' end and y."archived_at" is null;
    if v_fx is null then
      select y."id" into v_fx from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = v_tenant and z."role" = 'suspense' and y."archived_at" is null;
    end if;
    if v_fx is null then
      raise exception 'no account plays the fx_gain or fx_loss role an exchange difference needs, and no account plays suspense' using errcode = 'BSCFG', hint = 'ACCOUNTING_FX_ACCOUNT_MISSING';
    end if;
    v_accounts := v_accounts || v_fx;
    v_functionals := v_functionals || (-v_diff);
    v_amounts := v_amounts || (-v_diff);
    v_currencies := v_currencies || v_settings."functional_currency"::text;
    v_rates := v_rates || null::numeric;
    v_taxes := v_taxes || null::uuid;
    v_parties := v_parties || null::uuid;
    v_dimensions := v_dimensions || '{}'::jsonb;
    v_descriptions := v_descriptions || 'Realized exchange difference'::text;
    v_diff := 0;
  end if;
  -- Converting each line rounds on its own; the difference goes to the
  -- largest line on the side that is short.
  if v_diff <> 0 then
    select q.n into v_largest from unnest(v_functionals) with ordinality q(amount, n)
    where sign(q.amount) = -sign(v_diff) order by abs(q.amount) desc limit 1;
    if v_largest is null then
      raise exception 'the document''s lines don''t balance' using errcode = '23514', hint = 'ACCOUNTING_ENTRY_UNBALANCED';
    end if;
    v_functionals[v_largest] := v_functionals[v_largest] - v_diff;
  end if;
  insert into "better_supabase"."accounting_entries" ("tenant_id", "journal_id", "entry_date", "reference", "source_type", "source_id", "reverses_id", "memo", "memo_key", "memo_params", "created_by", "period_id")
  values (v_tenant, v_journal."id", v_booked, left(nullif(trim(v_doc ->> 'reference'), ''), 200),
    accounting_post_source.source_type, accounting_post_source.source_id, v_original."id", left(nullif(trim(v_doc ->> 'memo'), ''), 2000), nullif(v_doc ->> 'memoKey', ''), case when jsonb_typeof(v_doc -> 'memoParams') = 'object' then v_doc -> 'memoParams' end, auth.uid(),
    (select y."id" from "better_supabase"."accounting_periods" y where y."tenant_id" = v_tenant and v_booked >= y."starts_on" and v_booked <= y."ends_on"))
  returning * into v_row;
  insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency",
    "amount_currency", "fx_rate", "tax_code_id", "party_id", "dimensions", "description")
  select v_tenant, v_row."id", u.n, u.account, greatest(u.functional, 0), greatest(-u.functional, 0), u.currency,
    case when u.rate is null then u.functional else u.amount end, u.rate, u.tax, u.party, u.dimensions, u.description
  from unnest(v_accounts, v_functionals, v_amounts, v_currencies, v_rates, v_taxes, v_parties, v_dimensions, v_descriptions)
    with ordinality u(account, functional, amount, currency, rate, tax, party, dimensions, description, n);
  if v_original."id" is not null then
    declare
    v_hook regprocedure := to_regprocedure('"public"."before_accounting_entry_reverse"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_original."id";
    end if;
  end;
    v_row := "better_supabase"."accounting_post"(v_row."id");
    update "better_supabase"."accounting_entries" y set "status" = 'reversed', "updated_at" = now() where y."id" = v_original."id"
    returning * into v_original;
    perform "better_supabase".emit_event('accounting_entry.reversed', jsonb_build_object('organizationId', v_original."tenant_id", 'id', v_original."id", 'journalId', v_original."journal_id", 'number', v_original."number", 'sourceType', v_original."source_type", 'sourceId', v_original."source_id", 'reversalId', v_row."id"), 'accounting-entries/' || v_original."id"::text, (v_original."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_entry.reversed',
    category => 'data',
    target_type => 'accounting_entry',
    record_id => v_original."id"::text,
    target_label => v_original."number",
    summary => 'reversed entry ' || v_original."number" || ' with ' || v_row."number",
    summary_params => jsonb_build_object('number', v_original."number", 'reversalNumber', v_row."number"),
    tenant => (v_original."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_original."tenant_id", 'id', v_original."id", 'journalId', v_original."journal_id", 'number', v_original."number", 'sourceType', v_original."source_type", 'sourceId', v_original."source_id", 'reversalId', v_row."id")
  );
    declare
    v_hook regprocedure := to_regprocedure('"public"."after_accounting_entry_reverse"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_original."id";
    end if;
  end;
    return v_row."id";
  end if;
  select * into v_period from "better_supabase"."accounting_periods" y where y."id" = v_row."period_id";
  if found and v_period."status" = 'open'
    and (v_settings."lock_date" is null or v_booked > v_settings."lock_date") then
    perform "better_supabase"."accounting_post"(v_row."id");
  end if;
  return v_row."id";
end;
$$;

revoke execute
  on function "better_supabase"."accounting_post_source"(text, text)
  from public, anon, authenticated;

-- Books a document a block didn't book when it happened, such as one from
-- before the organization set up accounting.
-- @bsb-human-only
create or replace function "better_supabase"."post_accounting_source" (
  source_type text,
  source_id   text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_id uuid;
  v_row "better_supabase"."accounting_entries"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  v_id := "better_supabase"."accounting_post_source"(post_accounting_source.source_type, post_accounting_source.source_id);
  if v_id is null then
    return null;
  end if;
  select * into v_row from "better_supabase"."accounting_entries" y where y."id" = v_id;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'accounting.post'), false)) then
    raise exception 'not allowed to post accounting entries' using errcode = '42501', hint = 'ACCOUNTING_ENTRY_FORBIDDEN';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'journalId', v_row."journal_id", 'number', v_row."number", 'fiscalYear', v_row."fiscal_year", 'entryDate', v_row."entry_date", 'periodId', v_row."period_id", 'status', v_row."status", 'reference', v_row."reference", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversesId', v_row."reverses_id", 'memo', v_row."memo", 'memoKey', v_row."memo_key", 'memoParams', v_row."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = v_row."id"), 0)::text, 'postedAt', v_row."posted_at", 'postedBy', v_row."posted_by", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'lines', coalesce((select jsonb_agg(jsonb_build_object('id', el."id", 'accountId', el."account_id", 'accountCode', ea."code", 'accountName', ea."name", 'debit', el."debit"::text, 'credit', el."credit"::text, 'currency', el."currency", 'amountCurrency', el."amount_currency"::text, 'fxRate', el."fx_rate"::text, 'taxCodeId', el."tax_code_id", 'taxAmount', el."tax_amount"::text, 'partyId', el."party_id", 'dimensions', el."dimensions", 'description', el."description") order by el."position", el."id") from "better_supabase"."accounting_entry_lines" el join "better_supabase"."accounting_accounts" ea on ea."id" = el."account_id" where el."entry_id" = v_row."id"), '[]'::jsonb));
end;
$$;

revoke execute on function "better_supabase"."post_accounting_source"(text, text) from public, anon;

grant execute
  on function "better_supabase"."post_accounting_source"(text, text)
  to authenticated, service_role;

-- Undoes the entry of a document a block voided or reversed: deletes a draft,
-- or reverses a posted entry on entry_date (default today). Returns the
-- reversal, or null when there was nothing posted.
create or replace function "better_supabase"."accounting_reverse_source" (
  tenant      uuid,
  source_type text,
  source_id   text,
  entry_date  date default null
)
  returns uuid
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_entries"%rowtype;
begin
  select * into v_row from "better_supabase"."accounting_entries" y
  where y."tenant_id" = accounting_reverse_source.tenant and y."source_type" = accounting_reverse_source.source_type
    and y."source_id" = accounting_reverse_source.source_id and y."status" <> 'reversed'
  for update;
  if not found then
    return null;
  end if;
  if v_row."status" = 'draft' then
    delete from "better_supabase"."accounting_entries" y where y."id" = v_row."id";
    return null;
  end if;
  return ("better_supabase"."accounting_reverse"(v_row."id",
    "better_supabase"."accounting_booking_date"(v_row."tenant_id", coalesce(accounting_reverse_source.entry_date, current_date))))."id";
end;
$$;

revoke execute
  on function "better_supabase"."accounting_reverse_source"(uuid, text, text, date)
  from public, anon, authenticated;

-- Keeps a dimension value in step with another block's record, such as a
-- project, so its documents can carry it: creates the dimension when it is
-- missing, and sets the value's name and whether it is archived.
create or replace function "better_supabase"."accounting_sync_dimension_value" (
  tenant         uuid,
  dimension_key  text,
  dimension_name text,
  code           text,
  value_name     text,
  archived       boolean default false
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_dimension uuid;
begin
  insert into "better_supabase"."accounting_dimensions" ("tenant_id", "key", "name")
  values (accounting_sync_dimension_value.tenant, accounting_sync_dimension_value.dimension_key, accounting_sync_dimension_value.dimension_name)
  on conflict ("tenant_id", "key") do nothing;
  select y."id" into v_dimension from "better_supabase"."accounting_dimensions" y
  where y."tenant_id" = accounting_sync_dimension_value.tenant and y."key" = accounting_sync_dimension_value.dimension_key;
  insert into "better_supabase"."accounting_dimension_values" as y ("tenant_id", "dimension_id", "code", "name", "archived_at")
  values (accounting_sync_dimension_value.tenant, v_dimension, accounting_sync_dimension_value.code, left(accounting_sync_dimension_value.value_name, 200),
    case when accounting_sync_dimension_value.archived then now() end)
  on conflict ("dimension_id", "code") do update
    set "name" = excluded."name",
      "archived_at" = case when accounting_sync_dimension_value.archived then coalesce(y."archived_at", now()) end;
end;
$$;

revoke execute
  on function
    "better_supabase"."accounting_sync_dimension_value"(uuid, text, text, text, text, boolean)
  from public, anon, authenticated;

-- What keeps a period from closing: draft entries dated in it, and bank
-- transactions booked in it that are neither matched nor ignored.
create or replace function "better_supabase"."accounting_period_close_blockers" (
  period_id uuid
)
  returns text[]
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
declare
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_blockers text[] := '{}';
begin
  select * into v_period from "better_supabase"."accounting_periods" x where x."id" = accounting_period_close_blockers.period_id;
  if not found then
    return null;
  end if;
  if exists (
      select 1 from "better_supabase"."accounting_entries" y
      where y."tenant_id" = v_period."tenant_id" and y."status" = 'draft'
        and y."entry_date" >= v_period."starts_on" and y."entry_date" <= v_period."ends_on"
    ) then
    v_blockers := v_blockers || 'draft_entries'::text;
  end if;
  if exists (
    select 1 from "better_supabase"."bank_transactions" y
    where y."tenant_id" = v_period."tenant_id" and y."status" = 'unmatched'
      and y."booked_on" >= v_period."starts_on" and y."booked_on" <= v_period."ends_on"
  ) then
    v_blockers := v_blockers || 'unreconciled_bank_transactions'::text;
  end if;
  return v_blockers;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_period_close_blockers"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_period_close_blockers"(uuid)
  to authenticated, service_role;

-- The period engine's view of a fiscal period (ADR 0197): the same blockers and
-- the same close, found by the range the periods block names. A range with no
-- accounting period has no blockers and nothing to close.
create or replace function "better_supabase"."accounting_range_close_blockers" (
  tenant    uuid,
  starts_on date,
  ends_on   date
)
  returns text[]
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce("better_supabase"."accounting_period_close_blockers"(x."id"), '{}'::text[])
  from "better_supabase"."accounting_periods" x
  where x."tenant_id" = accounting_range_close_blockers.tenant
    and x."starts_on" = accounting_range_close_blockers.starts_on
    and x."ends_on" = accounting_range_close_blockers.ends_on
$$;

revoke execute
  on function "better_supabase"."accounting_range_close_blockers"(uuid, date, date)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."accounting_range_close_blockers"(uuid, date, date)
  to service_role;

create or replace function "better_supabase"."accounting_close_range" (
  tenant    uuid,
  starts_on date,
  ends_on   date
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_id uuid;
begin
  select x."id" into v_id from "better_supabase"."accounting_periods" x
  where x."tenant_id" = accounting_close_range.tenant
    and x."starts_on" = accounting_close_range.starts_on
    and x."ends_on" = accounting_close_range.ends_on;
  if found then
    perform "better_supabase"."close_accounting_period"(v_id);
  end if;
end;
$$;

revoke execute
  on function "better_supabase"."accounting_close_range"(uuid, date, date)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."accounting_close_range"(uuid, date, date)
  to service_role;

-- Closes a period: nothing posts into it until it reopens. Closing a closed
-- period returns it unchanged.
create or replace function "better_supabase"."close_accounting_period" (
  period_id uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_blockers text[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_period from "better_supabase"."accounting_periods" y where y."id" = close_accounting_period.period_id for update;
  if not found then
    raise exception 'period not found' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_period."tenant_id", 'accounting.read'), false)) then
    raise exception 'period not found' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_period."tenant_id", 'accounting.close'), false)) then
    raise exception 'not allowed to close accounting periods' using errcode = '42501', hint = 'ACCOUNTING_PERIOD_FORBIDDEN';
  end if;
  if v_period."status" in ('closed', 'locked') then
    return jsonb_build_object('id', v_period."id", 'organizationId', v_period."tenant_id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'status', v_period."status", 'closedAt', v_period."closed_at", 'closedBy', v_period."closed_by", 'lockedAt', v_period."locked_at", 'lockedBy', v_period."locked_by");
  end if;
  v_blockers := "better_supabase"."accounting_period_close_blockers"(v_period."id");
  if cardinality(v_blockers) > 0 then
    raise exception 'the period can''t close yet: %', array_to_string(v_blockers, ', ') using errcode = '55000', hint = 'ACCOUNTING_PERIOD_CLOSE_BLOCKED';
  end if;
  update "better_supabase"."accounting_periods" y set "status" = 'closed', "closed_at" = now(), "closed_by" = auth.uid()
    where y."id" = v_period."id"
    returning * into v_period;
    perform "better_supabase".emit_event('accounting_period.closed', jsonb_build_object('organizationId', v_period."tenant_id", 'id', v_period."id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on"), 'accounting-periods/' || v_period."id"::text, (v_period."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_period.closed',
    category => 'data',
    target_type => 'accounting_period',
    record_id => v_period."id"::text,
    target_label => v_period."fiscal_year"::text || '-' || lpad(v_period."number"::text, 2, '0'),
    summary => 'closed period ' || v_period."fiscal_year"::text || '-' || lpad(v_period."number"::text, 2, '0'),
    summary_params => jsonb_build_object('fiscalYear', v_period."fiscal_year", 'number', v_period."number"),
    tenant => (v_period."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_period."tenant_id", 'id', v_period."id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on")
  );
  return jsonb_build_object('id', v_period."id", 'organizationId', v_period."tenant_id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'status', v_period."status", 'closedAt', v_period."closed_at", 'closedBy', v_period."closed_by", 'lockedAt', v_period."locked_at", 'lockedBy', v_period."locked_by");
end;
$$;

revoke execute on function "better_supabase"."close_accounting_period"(uuid) from public, anon;

grant execute
  on function "better_supabase"."close_accounting_period"(uuid)
  to authenticated, service_role;

-- Closes a period when nothing blocks it, in one call (ADR 1235). A blocked
-- period is not an error: { closed: false, blockers } changes nothing. It calls
-- the checks above, so each keeps its permission check.
create or replace function "better_supabase"."close_accounting_period_if_clear" (
  period_id uuid
)
  returns jsonb
  language plpgsql
  security invoker
  set search_path = ''
  as $$
declare
  v_blockers text[];
begin
  v_blockers := "better_supabase"."accounting_period_close_blockers"(close_accounting_period_if_clear.period_id);
  if cardinality(v_blockers) > 0 then
    return jsonb_build_object('closed', false, 'blockers', to_jsonb(v_blockers));
  end if;
  return jsonb_build_object('closed', true, 'period', "better_supabase"."close_accounting_period"(close_accounting_period_if_clear.period_id));
end;
$$;

revoke execute
  on function "better_supabase"."close_accounting_period_if_clear"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."close_accounting_period_if_clear"(uuid)
  to authenticated, service_role;

-- Reopens a closed period with a reason. A period on or before the lock date
-- stays closed; move the lock date first.
create or replace function "better_supabase"."reopen_accounting_period" (
  period_id uuid,
  reason    text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_settings "better_supabase"."accounting_settings"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_period from "better_supabase"."accounting_periods" y where y."id" = reopen_accounting_period.period_id for update;
  if not found then
    raise exception 'period not found' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_period."tenant_id", 'accounting.read'), false)) then
    raise exception 'period not found' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_period."tenant_id", 'accounting.close'), false)) then
    raise exception 'not allowed to reopen accounting periods' using errcode = '42501', hint = 'ACCOUNTING_PERIOD_FORBIDDEN';
  end if;
  if nullif(trim(reopen_accounting_period.reason), '') is null then
    raise exception 'reopening a period needs a reason' using errcode = '22023', hint = 'ACCOUNTING_PERIOD_INVALID';
  end if;
  if v_period."status" = 'open' then
    return jsonb_build_object('id', v_period."id", 'organizationId', v_period."tenant_id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'status', v_period."status", 'closedAt', v_period."closed_at", 'closedBy', v_period."closed_by", 'lockedAt', v_period."locked_at", 'lockedBy', v_period."locked_by");
  end if;
  if v_period."status" = 'locked' then
    raise exception 'the period is locked; unlock it first' using errcode = '55000', hint = 'ACCOUNTING_PERIOD_LOCKED';
  end if;
  select * into v_settings from "better_supabase"."accounting_settings" st where st."tenant_id" = v_period."tenant_id";
  if not found then
    raise exception 'accounting isn''t set up for this organization; call setup_accounting first' using errcode = 'P0002', hint = 'ACCOUNTING_SETTING_NOT_FOUND';
  end if;
  if v_settings."lock_date" is not null and v_period."starts_on" <= v_settings."lock_date" then
    raise exception 'the period is on or before the lock date' using errcode = '55000', hint = 'ACCOUNTING_PERIOD_CLOSED';
  end if;
  update "better_supabase"."accounting_periods" y set "status" = 'open', "closed_at" = null, "closed_by" = null
  where y."id" = v_period."id"
  returning * into v_period;
  perform "better_supabase".emit_event('accounting_period.reopened', jsonb_build_object('organizationId', v_period."tenant_id", 'id', v_period."id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'reason', trim(reopen_accounting_period.reason)), 'accounting-periods/' || v_period."id"::text, (v_period."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_period.reopened',
    category => 'data',
    target_type => 'accounting_period',
    record_id => v_period."id"::text,
    target_label => v_period."fiscal_year"::text || '-' || lpad(v_period."number"::text, 2, '0'),
    summary => 'reopened period ' || v_period."fiscal_year"::text || '-' || lpad(v_period."number"::text, 2, '0'),
    summary_params => jsonb_build_object('fiscalYear', v_period."fiscal_year", 'number', v_period."number"),
    tenant => (v_period."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_period."tenant_id", 'id', v_period."id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'reason', trim(reopen_accounting_period.reason))
  );
  return jsonb_build_object('id', v_period."id", 'organizationId', v_period."tenant_id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'status', v_period."status", 'closedAt', v_period."closed_at", 'closedBy', v_period."closed_by", 'lockedAt', v_period."locked_at", 'lockedBy', v_period."locked_by");
end;
$$;

revoke execute
  on function "better_supabase"."reopen_accounting_period"(uuid, text)
  from public, anon;

grant execute
  on function "better_supabase"."reopen_accounting_period"(uuid, text)
  to authenticated, service_role;

-- Locks a closed period: nothing posts into it, not even a ledger import, and
-- it can't reopen until it is unlocked. Locking a locked period returns it
-- unchanged.
create or replace function "better_supabase"."lock_accounting_period" (
  period_id uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_period "better_supabase"."accounting_periods"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_period from "better_supabase"."accounting_periods" y where y."id" = lock_accounting_period.period_id for update;
  if not found then
    raise exception 'period not found' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_period."tenant_id", 'accounting.read'), false)) then
    raise exception 'period not found' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_period."tenant_id", 'accounting.close'), false)) then
    raise exception 'not allowed to lock accounting periods' using errcode = '42501', hint = 'ACCOUNTING_PERIOD_FORBIDDEN';
  end if;
  if v_period."status" = 'locked' then
    return jsonb_build_object('id', v_period."id", 'organizationId', v_period."tenant_id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'status', v_period."status", 'closedAt', v_period."closed_at", 'closedBy', v_period."closed_by", 'lockedAt', v_period."locked_at", 'lockedBy', v_period."locked_by");
  end if;
  if v_period."status" <> 'closed' then
    raise exception 'close the period before you lock it' using errcode = '55000', hint = 'ACCOUNTING_PERIOD_CLOSE_BLOCKED';
  end if;
  update "better_supabase"."accounting_periods" y set "status" = 'locked', "locked_at" = now(), "locked_by" = auth.uid()
  where y."id" = v_period."id"
  returning * into v_period;
  perform "better_supabase".emit_event('accounting_period.locked', jsonb_build_object('organizationId', v_period."tenant_id", 'id', v_period."id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on"), 'accounting-periods/' || v_period."id"::text, (v_period."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_period.locked',
    category => 'data',
    target_type => 'accounting_period',
    record_id => v_period."id"::text,
    target_label => v_period."fiscal_year"::text || '-' || lpad(v_period."number"::text, 2, '0'),
    summary => 'locked period ' || v_period."fiscal_year"::text || '-' || lpad(v_period."number"::text, 2, '0'),
    summary_params => jsonb_build_object('fiscalYear', v_period."fiscal_year", 'number', v_period."number"),
    tenant => (v_period."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_period."tenant_id", 'id', v_period."id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on")
  );
  return jsonb_build_object('id', v_period."id", 'organizationId', v_period."tenant_id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'status', v_period."status", 'closedAt', v_period."closed_at", 'closedBy', v_period."closed_by", 'lockedAt', v_period."locked_at", 'lockedBy', v_period."locked_by");
end;
$$;

revoke execute on function "better_supabase"."lock_accounting_period"(uuid) from public, anon;

grant execute
  on function "better_supabase"."lock_accounting_period"(uuid)
  to authenticated, service_role;

-- Unlocks a locked period with a reason; it goes back to closed.
create or replace function "better_supabase"."unlock_accounting_period" (
  period_id uuid,
  reason    text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_period "better_supabase"."accounting_periods"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_period from "better_supabase"."accounting_periods" y where y."id" = unlock_accounting_period.period_id for update;
  if not found then
    raise exception 'period not found' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_period."tenant_id", 'accounting.read'), false)) then
    raise exception 'period not found' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_period."tenant_id", 'accounting.close'), false)) then
    raise exception 'not allowed to unlock accounting periods' using errcode = '42501', hint = 'ACCOUNTING_PERIOD_FORBIDDEN';
  end if;
  if nullif(trim(unlock_accounting_period.reason), '') is null then
    raise exception 'unlocking a period needs a reason' using errcode = '22023', hint = 'ACCOUNTING_PERIOD_INVALID';
  end if;
  if v_period."status" <> 'locked' then
    return jsonb_build_object('id', v_period."id", 'organizationId', v_period."tenant_id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'status', v_period."status", 'closedAt', v_period."closed_at", 'closedBy', v_period."closed_by", 'lockedAt', v_period."locked_at", 'lockedBy', v_period."locked_by");
  end if;
  update "better_supabase"."accounting_periods" y set "status" = 'closed', "locked_at" = null, "locked_by" = null
  where y."id" = v_period."id"
  returning * into v_period;
  perform "better_supabase".emit_event('accounting_period.unlocked', jsonb_build_object('organizationId', v_period."tenant_id", 'id', v_period."id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'reason', trim(unlock_accounting_period.reason)), 'accounting-periods/' || v_period."id"::text, (v_period."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_period.unlocked',
    category => 'data',
    target_type => 'accounting_period',
    record_id => v_period."id"::text,
    target_label => v_period."fiscal_year"::text || '-' || lpad(v_period."number"::text, 2, '0'),
    summary => 'unlocked period ' || v_period."fiscal_year"::text || '-' || lpad(v_period."number"::text, 2, '0'),
    summary_params => jsonb_build_object('fiscalYear', v_period."fiscal_year", 'number', v_period."number"),
    tenant => (v_period."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_period."tenant_id", 'id', v_period."id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'reason', trim(unlock_accounting_period.reason))
  );
  return jsonb_build_object('id', v_period."id", 'organizationId', v_period."tenant_id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on", 'status', v_period."status", 'closedAt', v_period."closed_at", 'closedBy', v_period."closed_by", 'lockedAt', v_period."locked_at", 'lockedBy', v_period."locked_by");
end;
$$;

revoke execute
  on function "better_supabase"."unlock_accounting_period"(uuid, text)
  from public, anon;

grant execute
  on function "better_supabase"."unlock_accounting_period"(uuid, text)
  to authenticated, service_role;

-- Closes a fiscal year: one closing entry in the first general journal moves
-- every income and expense balance to the retained earnings account, then
-- every period of the year closes. The balances of the asset, liability and
-- equity accounts at the year's end are kept as the next year's carried
-- opening balances (accounting_opening_balances); reports add up every posted
-- line, so no entry carries them. Reverse the closing entry to redo it.
-- @bsb-human-only
create or replace function "better_supabase"."close_fiscal_year" (
  tenant      uuid,
  fiscal_year integer
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_settings "better_supabase"."accounting_settings"%rowtype;
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_starts date;
  v_ends date;
  v_open integer;
  v_retained uuid;
  v_journal uuid;
  v_entry "better_supabase"."accounting_entries"%rowtype;
  v_net numeric;
  v_count integer;
  v_closing uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', close_fiscal_year.tenant, 'accounting.close'), false)) then
    raise exception 'not allowed to close fiscal years' using errcode = '42501', hint = 'ACCOUNTING_PERIOD_FORBIDDEN';
  end if;
  select * into v_settings from "better_supabase"."accounting_settings" st where st."tenant_id" = close_fiscal_year.tenant;
  if not found then
    raise exception 'accounting isn''t set up for this organization; call setup_accounting first' using errcode = 'P0002', hint = 'ACCOUNTING_SETTING_NOT_FOUND';
  end if;
  select min(y."starts_on"), max(y."ends_on"), count(*) filter (where y."status" = 'open')
  into v_starts, v_ends, v_open
  from "better_supabase"."accounting_periods" y where y."tenant_id" = close_fiscal_year.tenant and y."fiscal_year" = close_fiscal_year.fiscal_year;
  if v_starts is null then
    raise exception 'the fiscal year has no periods; open it first' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(close_fiscal_year.tenant::text || ':fiscal_year:' || close_fiscal_year.fiscal_year::text, 0));
  if exists (
    select 1 from "better_supabase"."accounting_entries" y
    where y."tenant_id" = close_fiscal_year.tenant and y."source_type" = 'fiscal_year'
      and y."source_id" = close_fiscal_year.fiscal_year::text and y."status" <> 'reversed'
  ) then
    raise exception 'the fiscal year is already closed; reverse its closing entry to close it again' using errcode = 'PT409', hint = 'PERIOD_CLOSED';
  end if;
  if exists (
    select 1 from "better_supabase"."accounting_entries" y
    where y."tenant_id" = close_fiscal_year.tenant and y."status" = 'draft'
      and y."entry_date" >= v_starts and y."entry_date" <= v_ends
  ) then
    raise exception 'the fiscal year can''t close yet: draft_entries' using errcode = '55000', hint = 'ACCOUNTING_PERIOD_CLOSE_BLOCKED';
  end if;
  select y."account_id" into v_retained from "better_supabase"."accounting_account_roles" y
  where y."tenant_id" = close_fiscal_year.tenant and y."role" = 'retained_earnings';
  if v_retained is null then
    raise exception 'no account has the retained_earnings role' using errcode = 'BSCFG', hint = 'ACCOUNTING_ACCOUNT_ROLE_MISSING';
  end if;
  select y."id" into v_journal from "better_supabase"."accounting_journals" y
  where y."tenant_id" = close_fiscal_year.tenant and y."type" = 'general'
  order by y."code" limit 1;
  if v_journal is null then
    raise exception 'the year-end close needs a general journal' using errcode = 'BSCFG', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
  end if;
  select count(*), coalesce(sum(c.net), 0) into v_count, v_net from (select y."account_id" as account, sum(y."debit") - sum(y."credit") as net
    from "better_supabase"."accounting_entry_lines" y
    join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    join "better_supabase"."accounting_accounts" w on w."id" = y."account_id"
    where z."tenant_id" = close_fiscal_year.tenant and z."fiscal_year" = close_fiscal_year.fiscal_year
      and z."status" in ('posted', 'reversed') and w."type" in ('income', 'expense')
    group by y."account_id"
    having sum(y."debit") <> sum(y."credit")) c;
  if v_count > 0 then
    insert into "better_supabase"."accounting_entries" ("tenant_id", "journal_id", "entry_date", "source_type", "source_id", "memo", "created_by")
    values (close_fiscal_year.tenant, v_journal, v_ends, 'fiscal_year', close_fiscal_year.fiscal_year::text,
      'Closing of fiscal year ' || close_fiscal_year.fiscal_year::text, auth.uid())
    returning * into v_entry;
    insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency", "amount_currency")
    select close_fiscal_year.tenant, v_entry."id", (row_number() over (order by w."code"))::smallint, c.account,
      greatest(-c.net, 0)::bigint, greatest(c.net, 0)::bigint, v_settings."functional_currency", (-c.net)::bigint
    from (select y."account_id" as account, sum(y."debit") - sum(y."credit") as net
    from "better_supabase"."accounting_entry_lines" y
    join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    join "better_supabase"."accounting_accounts" w on w."id" = y."account_id"
    where z."tenant_id" = close_fiscal_year.tenant and z."fiscal_year" = close_fiscal_year.fiscal_year
      and z."status" in ('posted', 'reversed') and w."type" in ('income', 'expense')
    group by y."account_id"
    having sum(y."debit") <> sum(y."credit")) c join "better_supabase"."accounting_accounts" w on w."id" = c.account;
    if v_net <> 0 then
      insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency", "amount_currency")
      values (close_fiscal_year.tenant, v_entry."id", 32767, v_retained,
        greatest(v_net, 0)::bigint, greatest(-v_net, 0)::bigint, v_settings."functional_currency", v_net::bigint);
    end if;
    v_entry := "better_supabase"."accounting_post"(v_entry."id", true);
    v_closing := v_entry."id";
  elsif v_open = 0 then
    raise exception 'the fiscal year is already closed' using errcode = 'PT409', hint = 'PERIOD_CLOSED';
  end if;
  delete from "better_supabase"."accounting_opening_balances" y
  where y."tenant_id" = close_fiscal_year.tenant and y."fiscal_year" = close_fiscal_year.fiscal_year + 1 and y."source" = 'carried';
  insert into "better_supabase"."accounting_opening_balances" ("tenant_id", "fiscal_year", "account_id", "party_id", "amount", "source")
  select close_fiscal_year.tenant, close_fiscal_year.fiscal_year + 1, c.account, c.party, c.net, 'carried'
  from (
    select y."account_id" as account, case when w."reconcilable" then y."party_id" end as party,
      sum(y."debit") - sum(y."credit") as net
    from "better_supabase"."accounting_entry_lines" y
    join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    join "better_supabase"."accounting_accounts" w on w."id" = y."account_id"
    where z."tenant_id" = close_fiscal_year.tenant and z."status" in ('posted', 'reversed')
      and z."entry_date" <= v_ends and w."type" in ('asset', 'liability', 'equity')
    group by y."account_id", case when w."reconcilable" then y."party_id" end
    having sum(y."debit") <> sum(y."credit")
  ) c
  on conflict do nothing;
  for v_period in
    select * from "better_supabase"."accounting_periods" y
    where y."tenant_id" = close_fiscal_year.tenant and y."fiscal_year" = close_fiscal_year.fiscal_year and y."status" = 'open'
    order by y."number"
    for update
  loop
    update "better_supabase"."accounting_periods" y set "status" = 'closed', "closed_at" = now(), "closed_by" = auth.uid()
    where y."id" = v_period."id"
    returning * into v_period;
    perform "better_supabase".emit_event('accounting_period.closed', jsonb_build_object('organizationId', v_period."tenant_id", 'id', v_period."id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on"), 'accounting-periods/' || v_period."id"::text, (v_period."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_period.closed',
    category => 'data',
    target_type => 'accounting_period',
    record_id => v_period."id"::text,
    target_label => v_period."fiscal_year"::text || '-' || lpad(v_period."number"::text, 2, '0'),
    summary => 'closed period ' || v_period."fiscal_year"::text || '-' || lpad(v_period."number"::text, 2, '0'),
    summary_params => jsonb_build_object('fiscalYear', v_period."fiscal_year", 'number', v_period."number"),
    tenant => (v_period."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_period."tenant_id", 'id', v_period."id", 'fiscalYear', v_period."fiscal_year", 'number', v_period."number", 'startsOn', v_period."starts_on", 'endsOn', v_period."ends_on")
  );
  end loop;
  perform "better_supabase".emit_event('fiscal_year.closed', jsonb_build_object('organizationId', close_fiscal_year.tenant, 'fiscalYear', close_fiscal_year.fiscal_year, 'closingEntryId', v_closing), 'fiscal-years/' || close_fiscal_year.tenant::text || '/' || close_fiscal_year.fiscal_year::text, (close_fiscal_year.tenant)::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'fiscal_year.closed',
    category => 'data',
    target_type => 'fiscal_year',
    record_id => close_fiscal_year.fiscal_year::text,
    target_label => close_fiscal_year.fiscal_year::text,
    summary => 'closed fiscal year ' || close_fiscal_year.fiscal_year::text,
    summary_params => jsonb_build_object('fiscalYear', close_fiscal_year.fiscal_year),
    tenant => (close_fiscal_year.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', close_fiscal_year.tenant, 'fiscalYear', close_fiscal_year.fiscal_year, 'closingEntryId', v_closing)
  );
  return jsonb_build_object('organizationId', close_fiscal_year.tenant, 'fiscalYear', close_fiscal_year.fiscal_year, 'closingEntryId', v_closing);
end;
$$;

revoke execute on function "better_supabase"."close_fiscal_year"(uuid, integer) from public, anon;

grant execute
  on function "better_supabase"."close_fiscal_year"(uuid, integer)
  to authenticated, service_role;

-- Per account: the balance before since, the debits and credits from since
-- through until, and the closing balance; debit balances are positive. Lines
-- match when their dimensions contain the dimensions filter.
create or replace function "better_supabase"."accounting_trial_balance" (
  tenant     uuid,
  since      date  default null,
  until      date  default null,
  dimensions jsonb default '{}'::jsonb
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  with sums as (
    select y."account_id" as account,
      sum(case when z."entry_date" < accounting_trial_balance.since then y."debit" - y."credit" else 0 end) as opening,
      sum(case when accounting_trial_balance.since is null or z."entry_date" >= accounting_trial_balance.since then y."debit" else 0 end) as debit,
      sum(case when accounting_trial_balance.since is null or z."entry_date" >= accounting_trial_balance.since then y."credit" else 0 end) as credit
    from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    where z."tenant_id" = accounting_trial_balance.tenant and z."status" in ('posted', 'reversed')
      and y."dimensions" @> any((select "better_supabase"."accounting_expand_dimension_filter"(accounting_trial_balance.tenant, coalesce(accounting_trial_balance.dimensions, '{}'::jsonb)))::jsonb[])
      and (accounting_trial_balance.until is null or z."entry_date" <= accounting_trial_balance.until)
    group by y."account_id"
  )
  select jsonb_build_object(
    'accounts', coalesce(jsonb_agg(jsonb_build_object('accountId', w."id", 'code', w."code", 'name', w."name", 'type', w."type",
      'opening', c.opening::text, 'debit', c.debit::text, 'credit', c.credit::text, 'closing', (c.opening + c.debit - c.credit)::text) order by w."code"), '[]'::jsonb),
    'totals', jsonb_build_object('opening', coalesce(sum(c.opening), 0)::text, 'debit', coalesce(sum(c.debit), 0)::text, 'credit', coalesce(sum(c.credit), 0)::text,
      'closing', coalesce(sum(c.opening + c.debit - c.credit), 0)::text)
  )
  from sums c join "better_supabase"."accounting_accounts" w on w."id" = c.account
$$;

revoke execute
  on function "better_supabase"."accounting_trial_balance"(uuid, date, date, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_trial_balance"(uuid, date, date, jsonb)
  to authenticated, service_role;

-- Income and expenses from since through until, without year-end closing
-- entries. Income counts credits, expenses debits.
create or replace function "better_supabase"."accounting_profit_and_loss" (
  tenant     uuid,
  since      date  default null,
  until      date  default null,
  dimensions jsonb default '{}'::jsonb
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  with sums as (
    select y."account_id" as account, sum(y."credit") - sum(y."debit") as credit_balance
    from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    where z."tenant_id" = accounting_profit_and_loss.tenant and z."status" in ('posted', 'reversed')
      and y."dimensions" @> any((select "better_supabase"."accounting_expand_dimension_filter"(accounting_profit_and_loss.tenant, coalesce(accounting_profit_and_loss.dimensions, '{}'::jsonb)))::jsonb[])
      and z."source_type" is distinct from 'fiscal_year'
      and (accounting_profit_and_loss.since is null or z."entry_date" >= accounting_profit_and_loss.since)
      and (accounting_profit_and_loss.until is null or z."entry_date" <= accounting_profit_and_loss.until)
    group by y."account_id"
  ),
  kept as (
    select w.*, c.credit_balance from sums c join "better_supabase"."accounting_accounts" w on w."id" = c.account
    where w."type" in ('income', 'expense') and c.credit_balance <> 0
  )
  select jsonb_build_object(
    'income', coalesce((select jsonb_agg(jsonb_build_object('accountId', w."id", 'code', w."code", 'name', w."name", 'type', w."type", 'subtype', w."subtype", 'amount', (w.credit_balance)::text) order by w."code") from kept w where w."type" = 'income'), '[]'::jsonb),
    'expenses', coalesce((select jsonb_agg(jsonb_build_object('accountId', w."id", 'code', w."code", 'name', w."name", 'type', w."type", 'subtype', w."subtype", 'amount', (-w.credit_balance)::text) order by w."code") from kept w where w."type" = 'expense'), '[]'::jsonb),
    'totalIncome', coalesce((select sum(w.credit_balance) from kept w where w."type" = 'income'), 0)::text,
    'totalExpenses', coalesce((select -sum(w.credit_balance) from kept w where w."type" = 'expense'), 0)::text,
    'netIncome', coalesce((select sum(w.credit_balance) from kept w), 0)::text
  )
$$;

revoke execute
  on function "better_supabase"."accounting_profit_and_loss"(uuid, date, date, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_profit_and_loss"(uuid, date, date, jsonb)
  to authenticated, service_role;

-- Assets, liabilities and equity on as_of. Income and expenses not yet
-- closed into retained earnings count as current earnings under equity.
create or replace function "better_supabase"."accounting_balance_sheet" (
  tenant     uuid,
  as_of      date  default null,
  dimensions jsonb default '{}'::jsonb
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  with sums as (
    select y."account_id" as account, sum(y."debit") - sum(y."credit") as debit_balance
    from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    where z."tenant_id" = accounting_balance_sheet.tenant and z."status" in ('posted', 'reversed')
      and y."dimensions" @> any((select "better_supabase"."accounting_expand_dimension_filter"(accounting_balance_sheet.tenant, coalesce(accounting_balance_sheet.dimensions, '{}'::jsonb)))::jsonb[])
      and z."entry_date" <= coalesce(accounting_balance_sheet.as_of, current_date)
    group by y."account_id"
  ),
  kept as (
    select w.*, c.debit_balance from sums c join "better_supabase"."accounting_accounts" w on w."id" = c.account
    where c.debit_balance <> 0
  ),
  totals as (
    select
      coalesce(sum(w.debit_balance) filter (where w."type" = 'asset'), 0) as assets,
      coalesce(-sum(w.debit_balance) filter (where w."type" = 'liability'), 0) as liabilities,
      coalesce(-sum(w.debit_balance) filter (where w."type" = 'equity'), 0) as equity,
      coalesce(-sum(w.debit_balance) filter (where w."type" in ('income', 'expense')), 0) as earnings
    from kept w
  )
  select jsonb_build_object(
    'asOf', coalesce(accounting_balance_sheet.as_of, current_date),
    'assets', coalesce((select jsonb_agg(jsonb_build_object('accountId', w."id", 'code', w."code", 'name', w."name", 'type', w."type", 'subtype', w."subtype", 'amount', (w.debit_balance)::text) order by w."code") from kept w where w."type" = 'asset'), '[]'::jsonb),
    'liabilities', coalesce((select jsonb_agg(jsonb_build_object('accountId', w."id", 'code', w."code", 'name', w."name", 'type', w."type", 'subtype', w."subtype", 'amount', (-w.debit_balance)::text) order by w."code") from kept w where w."type" = 'liability'), '[]'::jsonb),
    'equity', coalesce((select jsonb_agg(jsonb_build_object('accountId', w."id", 'code', w."code", 'name', w."name", 'type', w."type", 'subtype', w."subtype", 'amount', (-w.debit_balance)::text) order by w."code") from kept w where w."type" = 'equity'), '[]'::jsonb),
    'currentEarnings', t.earnings::text,
    'totalAssets', t.assets::text,
    'totalLiabilities', t.liabilities::text,
    'totalEquity', (t.equity + t.earnings)::text,
    'balanced', t.assets = t.liabilities + t.equity + t.earnings
  )
  from totals t
$$;

revoke execute
  on function "better_supabase"."accounting_balance_sheet"(uuid, date, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_balance_sheet"(uuid, date, jsonb)
  to authenticated, service_role;

-- One account's posted lines from since through until with a running
-- balance; debit balances are positive.
create or replace function "better_supabase"."accounting_general_ledger" (
  account_id uuid,
  since      date default null,
  until      date default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  with account as (
    select w.* from "better_supabase"."accounting_accounts" w where w."id" = accounting_general_ledger.account_id
  ),
  booked as (
    select y.*, z."entry_date" as entry_date, z."number" as entry_number, z."journal_id" as journal_id, z."memo" as memo
    from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    where y."account_id" = accounting_general_ledger.account_id and z."status" in ('posted', 'reversed')
      and (accounting_general_ledger.until is null or z."entry_date" <= accounting_general_ledger.until)
  ),
  opening as (
    select coalesce(sum(b."debit" - b."credit"), 0) as amount from booked b
    where b.entry_date < accounting_general_ledger.since
  ),
  period as (
    select b.*, (select o.amount from opening o) + sum(b."debit" - b."credit") over (order by b.entry_date, b.entry_number, b."position", b."id") as balance
    from booked b
    where accounting_general_ledger.since is null or b.entry_date >= accounting_general_ledger.since
  )
  select jsonb_build_object(
    'account', jsonb_build_object('id', w."id", 'code', w."code", 'name', w."name", 'type', w."type"),
    'opening', (select o.amount from opening o)::text,
    'lines', coalesce((select jsonb_agg(jsonb_build_object('entryId', b."entry_id", 'number', b.entry_number, 'entryDate', b.entry_date, 'journalId', b.journal_id,
      'description', coalesce(b."description", b.memo), 'partyId', b."party_id", 'debit', b."debit"::text, 'credit', b."credit"::text, 'balance', b.balance::text)
      order by b.entry_date, b.entry_number, b."position", b."id") from period b), '[]'::jsonb),
    'closing', ((select o.amount from opening o) + coalesce((select sum(b."debit" - b."credit") from period b), 0))::text
  )
  from account w
$$;

revoke execute
  on function "better_supabase"."accounting_general_ledger"(uuid, date, date)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_general_ledger"(uuid, date, date)
  to authenticated, service_role;

-- The trial balance of one period: the balance before it and its debits and
-- credits, through its last day.
create or replace function "better_supabase"."accounting_period_trial_balance" (
  period_id  uuid,
  dimensions jsonb default '{}'::jsonb
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select "better_supabase"."accounting_trial_balance"(y."tenant_id", y."starts_on", y."ends_on", accounting_period_trial_balance.dimensions)
  from "better_supabase"."accounting_periods" y where y."id" = accounting_period_trial_balance.period_id
$$;

revoke execute
  on function "better_supabase"."accounting_period_trial_balance"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_period_trial_balance"(uuid, jsonb)
  to authenticated, service_role;

-- The trial balance in columns: per account the opening, period and closing
-- balance, each as a debit and a credit column. With rollup, a parent account
-- also adds up the accounts below it (the totals count each line once).
create or replace function "better_supabase"."accounting_column_balance" (
  tenant     uuid,
  since      date    default null,
  until      date    default null,
  dimensions jsonb   default '{}'::jsonb,
  rollup     boolean default false
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  with recursive sums as (
    select y."account_id" as account,
      sum(case when z."entry_date" < accounting_column_balance.since then y."debit" - y."credit" else 0 end) as opening,
      sum(case when accounting_column_balance.since is null or z."entry_date" >= accounting_column_balance.since then y."debit" else 0 end) as debit,
      sum(case when accounting_column_balance.since is null or z."entry_date" >= accounting_column_balance.since then y."credit" else 0 end) as credit
    from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    where z."tenant_id" = accounting_column_balance.tenant and z."status" in ('posted', 'reversed')
      and y."dimensions" @> any((select "better_supabase"."accounting_expand_dimension_filter"(accounting_column_balance.tenant, coalesce(accounting_column_balance.dimensions, '{}'::jsonb)))::jsonb[])
      and (accounting_column_balance.until is null or z."entry_date" <= accounting_column_balance.until)
    group by y."account_id"
  ),
  tree (leaf, node) as (
    select w."id", w."id" from "better_supabase"."accounting_accounts" w where w."tenant_id" = accounting_column_balance.tenant
    union all
    select t.leaf, w."parent_id" from tree t join "better_supabase"."accounting_accounts" w on w."id" = t.node
    where w."parent_id" is not null and coalesce(accounting_column_balance.rollup, false)
  ),
  rolled as (
    select t.node as account, sum(c.opening) as opening, sum(c.debit) as debit, sum(c.credit) as credit
    from tree t join sums c on c.account = t.leaf group by t.node
  )
  select jsonb_build_object(
    'accounts', coalesce((
      select jsonb_agg(jsonb_build_object('accountId', w."id", 'code', w."code", 'name', w."name", 'type', w."type",
        'parentId', w."parent_id", 'level', w."level",
        'openingDebit', greatest(r.opening, 0)::text, 'openingCredit', greatest(-r.opening, 0)::text,
        'debit', r.debit::text, 'credit', r.credit::text,
        'closingDebit', greatest(r.opening + r.debit - r.credit, 0)::text, 'closingCredit', greatest(r.credit - r.debit - r.opening, 0)::text) order by w."code")
      from rolled r join "better_supabase"."accounting_accounts" w on w."id" = r.account), '[]'::jsonb),
    'totals', (select jsonb_build_object(
        'openingDebit', coalesce(sum(greatest(c.opening, 0)), 0)::text, 'openingCredit', coalesce(sum(greatest(-c.opening, 0)), 0)::text,
        'debit', coalesce(sum(c.debit), 0)::text, 'credit', coalesce(sum(c.credit), 0)::text,
        'closingDebit', coalesce(sum(greatest(c.opening + c.debit - c.credit, 0)), 0)::text,
        'closingCredit', coalesce(sum(greatest(c.credit - c.debit - c.opening, 0)), 0)::text)
      from sums c)
  )
$$;

revoke execute
  on function "better_supabase"."accounting_column_balance"(uuid, date, date, jsonb, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_column_balance"(uuid, date, date, jsonb, boolean)
  to authenticated, service_role;

-- The posted entries from since through until, per journal, each with its
-- lines in position order. journal_id narrows it to one journal.
create or replace function "better_supabase"."accounting_journal_listing" (
  tenant     uuid,
  since      date default null,
  until      date default null,
  journal_id uuid default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select jsonb_build_object('journals', coalesce(jsonb_agg(jsonb_build_object(
      'journalId', g."id", 'code', g."code", 'name', g."name", 'type', g."type",
      'entries', g.entries, 'totalDebit', g.total_debit::text, 'totalCredit', g.total_credit::text) order by g."code"), '[]'::jsonb))
  from (
    select w.*,
      (select jsonb_agg(jsonb_build_object('id', z."id", 'number', z."number", 'entryDate', z."entry_date", 'status', z."status",
          'reference', z."reference", 'memo', z."memo",
          'lines', (select jsonb_agg(jsonb_build_object('accountId', y."account_id", 'accountCode', x."code", 'accountName', x."name",
              'debit', y."debit"::text, 'credit', y."credit"::text, 'taxAmount', y."tax_amount"::text, 'partyId', y."party_id",
              'description', y."description") order by y."position", y."id")
            from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_accounts" x on x."id" = y."account_id" where y."entry_id" = z."id"))
        order by z."entry_date", z."number", z."id")
        from "better_supabase"."accounting_entries" z
        where z."journal_id" = w."id" and z."status" in ('posted', 'reversed')
          and (accounting_journal_listing.since is null or z."entry_date" >= accounting_journal_listing.since)
          and (accounting_journal_listing.until is null or z."entry_date" <= accounting_journal_listing.until)) as entries,
      (select coalesce(sum(y."debit"), 0) from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
        where z."journal_id" = w."id" and z."status" in ('posted', 'reversed')
          and (accounting_journal_listing.since is null or z."entry_date" >= accounting_journal_listing.since)
          and (accounting_journal_listing.until is null or z."entry_date" <= accounting_journal_listing.until)) as total_debit,
      (select coalesce(sum(y."credit"), 0) from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
        where z."journal_id" = w."id" and z."status" in ('posted', 'reversed')
          and (accounting_journal_listing.since is null or z."entry_date" >= accounting_journal_listing.since)
          and (accounting_journal_listing.until is null or z."entry_date" <= accounting_journal_listing.until)) as total_credit
    from "better_supabase"."accounting_journals" w
    where w."tenant_id" = accounting_journal_listing.tenant
      and (accounting_journal_listing.journal_id is null or w."id" = accounting_journal_listing.journal_id)
  ) g
  where g.entries is not null
$$;

revoke execute
  on function "better_supabase"."accounting_journal_listing"(uuid, date, date, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_journal_listing"(uuid, date, date, uuid)
  to authenticated, service_role;

-- Whether the fiscal year's opening entry is posted: an unreversed entry with
-- the source opening_balance and the year as its id.
create or replace function "better_supabase"."accounting_opening_posted" (
  tenant      uuid,
  fiscal_year integer
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select exists (
    select 1 from "better_supabase"."accounting_entries" y
    where y."tenant_id" = accounting_opening_posted.tenant and y."source_type" = 'opening_balance'
      and y."source_id" = accounting_opening_posted.fiscal_year::text and y."status" <> 'reversed'
  )
$$;

-- Writes one opening balance row (an upsert on the year, the account and the
-- party) and returns its id. A year whose opening entry is posted refuses it.
create or replace function "better_supabase"."accounting_opening_write" (
  tenant      uuid,
  fiscal_year integer,
  account_id  uuid,
  party_id    uuid,
  amount      bigint
)
  returns uuid
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_id uuid;
begin
  if accounting_opening_write.fiscal_year is null or accounting_opening_write.fiscal_year < 1900 or accounting_opening_write.fiscal_year > 9999 then
    raise exception 'the fiscal year must be a year' using errcode = '22023', hint = 'ACCOUNTING_OPENING_INVALID';
  end if;
  if accounting_opening_write.amount is null or accounting_opening_write.amount = 0 then
    raise exception 'an opening balance needs a non-zero amount; a debit balance is positive' using errcode = '22023', hint = 'ACCOUNTING_OPENING_INVALID';
  end if;
  if not exists (
    select 1 from "better_supabase"."accounting_accounts" y where y."id" = accounting_opening_write.account_id and y."tenant_id" = accounting_opening_write.tenant
  ) then
    raise exception 'an opening balance''s account isn''t an account of the organization' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
  end if;
  if "better_supabase"."accounting_opening_posted"(accounting_opening_write.tenant, accounting_opening_write.fiscal_year) then
    raise exception 'the opening entry of the fiscal year is posted; reverse it first' using errcode = '55000', hint = 'ACCOUNTING_OPENING_POSTED';
  end if;
  insert into "better_supabase"."accounting_opening_balances" ("tenant_id", "fiscal_year", "account_id", "party_id", "amount", "source")
  values (accounting_opening_write.tenant, accounting_opening_write.fiscal_year, accounting_opening_write.account_id, accounting_opening_write.party_id, accounting_opening_write.amount, 'imported')
  on conflict ("tenant_id", "fiscal_year", "account_id", coalesce("party_id", '00000000-0000-0000-0000-000000000000'::uuid))
  do update set "amount" = excluded."amount", "source" = 'imported', "updated_at" = now()
  returning "id" into v_id;
  return v_id;
end;
$$;

-- Saves a fiscal year's opening balances: balances is an array of
-- { accountId | accountCode, partyId?, amount } with amount as signed minor
-- units of the functional currency (a debit balance is positive). Each row
-- replaces the row of its account and party, carried rows included.
create or replace function "better_supabase"."upsert_accounting_opening_balances" (
  tenant      uuid,
  fiscal_year integer,
  balances    jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row record;
  v_account uuid;
  v_ids uuid[] := '{}';
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_opening_balances.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage the chart of accounts' using errcode = '42501', hint = 'ACCOUNTING_OPENING_FORBIDDEN';
  end if;
  if jsonb_typeof(upsert_accounting_opening_balances.balances) is distinct from 'array' then
    raise exception 'balances is an array' using errcode = '22023', hint = 'ACCOUNTING_OPENING_INVALID';
  end if;
  for v_row in select e.value from jsonb_array_elements(upsert_accounting_opening_balances.balances) e loop
    if jsonb_typeof(v_row.value) is distinct from 'object' or coalesce(v_row.value ->> 'amount', '') !~ '^-?[0-9]{1,18}$' then
      raise exception 'every balance is an object with an integer amount' using errcode = '22023', hint = 'ACCOUNTING_OPENING_INVALID';
    end if;
    begin
      v_account := coalesce(
        nullif(v_row.value ->> 'accountId', '')::uuid,
        (select y."id" from "better_supabase"."accounting_accounts" y where y."tenant_id" = upsert_accounting_opening_balances.tenant and y."code" = v_row.value ->> 'accountCode')
      );
      v_ids := v_ids || "better_supabase"."accounting_opening_write"(upsert_accounting_opening_balances.tenant, upsert_accounting_opening_balances.fiscal_year,
        v_account, nullif(v_row.value ->> 'partyId', '')::uuid, (v_row.value ->> 'amount')::bigint);
    exception
      when invalid_text_representation then
        raise exception 'accountId and partyId are uuids' using errcode = '22023', hint = 'ACCOUNTING_OPENING_INVALID';
    end;
  end loop;
  return jsonb_build_object('organizationId', upsert_accounting_opening_balances.tenant, 'fiscalYear', upsert_accounting_opening_balances.fiscal_year,
    'balances', (select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'fiscalYear', y."fiscal_year", 'accountId', y."account_id", 'partyId', y."party_id", 'amount', y."amount"::text, 'source', y."source") order by y."account_id", y."party_id"), '[]'::jsonb)
      from "better_supabase"."accounting_opening_balances" y where y."id" = any (v_ids)));
end;
$$;

revoke execute
  on function "better_supabase"."upsert_accounting_opening_balances"(uuid, integer, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."upsert_accounting_opening_balances"(uuid, integer, jsonb)
  to authenticated, service_role;

-- A fiscal year's opening balances, imported and carried, with their total
-- (zero when the books balance).
create or replace function "better_supabase"."list_accounting_opening_balances" (
  tenant      uuid,
  fiscal_year integer
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select jsonb_build_object(
    'organizationId', list_accounting_opening_balances.tenant,
    'fiscalYear', list_accounting_opening_balances.fiscal_year,
    'posted', "better_supabase"."accounting_opening_posted"(list_accounting_opening_balances.tenant, list_accounting_opening_balances.fiscal_year),
    'balances', coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organizationId', y."tenant_id", 'fiscalYear', y."fiscal_year", 'accountId', y."account_id", 'partyId', y."party_id", 'amount', y."amount"::text, 'source', y."source") order by y."account_id", y."party_id"), '[]'::jsonb),
    'total', coalesce(sum(y."amount"), 0)::text)
  from "better_supabase"."accounting_opening_balances" y
  where y."tenant_id" = list_accounting_opening_balances.tenant and y."fiscal_year" = list_accounting_opening_balances.fiscal_year
$$;

revoke execute
  on function "better_supabase"."list_accounting_opening_balances"(uuid, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_opening_balances"(uuid, integer)
  to authenticated, service_role;

-- Posts the imported opening balances of a fiscal year as one entry dated on
-- the year's first day, in journal_id or the first general journal. The
-- balances must add up to zero. Posting twice returns the same entry. Carried
-- balances aren't posted: the entries of the closed year already hold them.
-- @bsb-human-only
create or replace function "better_supabase"."post_accounting_opening_balances" (
  tenant      uuid,
  fiscal_year integer,
  journal_id  uuid    default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_settings "better_supabase"."accounting_settings"%rowtype;
  v_row "better_supabase"."accounting_entries"%rowtype;
  v_journal uuid := post_accounting_opening_balances.journal_id;
  v_starts date;
  v_net numeric;
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', post_accounting_opening_balances.tenant, 'accounting.post'), false)) then
    raise exception 'not allowed to post accounting entries' using errcode = '42501', hint = 'ACCOUNTING_OPENING_FORBIDDEN';
  end if;
  select * into v_settings from "better_supabase"."accounting_settings" st where st."tenant_id" = post_accounting_opening_balances.tenant;
  if not found then
    raise exception 'accounting isn''t set up for this organization; call setup_accounting first' using errcode = 'P0002', hint = 'ACCOUNTING_SETTING_NOT_FOUND';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(post_accounting_opening_balances.tenant::text || ':opening:' || post_accounting_opening_balances.fiscal_year::text, 0));
  select * into v_row from "better_supabase"."accounting_entries" y
  where y."tenant_id" = post_accounting_opening_balances.tenant and y."source_type" = 'opening_balance'
    and y."source_id" = post_accounting_opening_balances.fiscal_year::text and y."status" <> 'reversed';
  if found then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'journalId', v_row."journal_id", 'number', v_row."number", 'fiscalYear', v_row."fiscal_year", 'entryDate', v_row."entry_date", 'periodId', v_row."period_id", 'status', v_row."status", 'reference', v_row."reference", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversesId', v_row."reverses_id", 'memo', v_row."memo", 'memoKey', v_row."memo_key", 'memoParams', v_row."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = v_row."id"), 0)::text, 'postedAt', v_row."posted_at", 'postedBy', v_row."posted_by", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'lines', coalesce((select jsonb_agg(jsonb_build_object('id', el."id", 'accountId', el."account_id", 'accountCode', ea."code", 'accountName', ea."name", 'debit', el."debit"::text, 'credit', el."credit"::text, 'currency', el."currency", 'amountCurrency', el."amount_currency"::text, 'fxRate', el."fx_rate"::text, 'taxCodeId', el."tax_code_id", 'taxAmount', el."tax_amount"::text, 'partyId', el."party_id", 'dimensions', el."dimensions", 'description', el."description") order by el."position", el."id") from "better_supabase"."accounting_entry_lines" el join "better_supabase"."accounting_accounts" ea on ea."id" = el."account_id" where el."entry_id" = v_row."id"), '[]'::jsonb));
  end if;
  select count(*), coalesce(sum(y."amount"), 0) into v_count, v_net from "better_supabase"."accounting_opening_balances" y
  where y."tenant_id" = post_accounting_opening_balances.tenant and y."fiscal_year" = post_accounting_opening_balances.fiscal_year and y."source" = 'imported';
  if v_count = 0 then
    raise exception 'the fiscal year has no imported opening balances' using errcode = 'P0002', hint = 'ACCOUNTING_OPENING_NOT_FOUND';
  end if;
  if v_net <> 0 then
    raise exception 'the opening balances don''t add up to zero' using errcode = '23514', hint = 'ACCOUNTING_ENTRY_UNBALANCED';
  end if;
  select min(y."starts_on") into v_starts from "better_supabase"."accounting_periods" y
  where y."tenant_id" = post_accounting_opening_balances.tenant and y."fiscal_year" = post_accounting_opening_balances.fiscal_year;
  if v_starts is null then
    raise exception 'the fiscal year has no periods; open it first' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  if v_journal is null then
    select y."id" into v_journal from "better_supabase"."accounting_journals" y
    where y."tenant_id" = post_accounting_opening_balances.tenant and y."type" = 'general'
    order by y."code" limit 1;
  elsif not exists (select 1 from "better_supabase"."accounting_journals" y where y."id" = v_journal and y."tenant_id" = post_accounting_opening_balances.tenant) then
    raise exception 'journal not found' using errcode = 'P0002', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
  end if;
  if v_journal is null then
    raise exception 'the opening entry needs a general journal' using errcode = 'BSCFG', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
  end if;
  insert into "better_supabase"."accounting_entries" ("tenant_id", "journal_id", "entry_date", "source_type", "source_id", "memo", "memo_key", "memo_params", "created_by")
  values (post_accounting_opening_balances.tenant, v_journal, v_starts, 'opening_balance', post_accounting_opening_balances.fiscal_year::text,
    'Opening balances of fiscal year ' || post_accounting_opening_balances.fiscal_year::text, 'accounting.opening_balances', jsonb_build_object('fiscalYear', post_accounting_opening_balances.fiscal_year), auth.uid())
  returning * into v_row;
  insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency", "amount_currency", "party_id")
  select post_accounting_opening_balances.tenant, v_row."id", (row_number() over (order by w."code", y."party_id"))::smallint, y."account_id",
    greatest(y."amount", 0)::bigint, greatest(-y."amount", 0)::bigint, v_settings."functional_currency", y."amount", y."party_id"
  from "better_supabase"."accounting_opening_balances" y join "better_supabase"."accounting_accounts" w on w."id" = y."account_id"
  where y."tenant_id" = post_accounting_opening_balances.tenant and y."fiscal_year" = post_accounting_opening_balances.fiscal_year and y."source" = 'imported';
  v_row := "better_supabase"."accounting_post"(v_row."id", true);
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'journalId', v_row."journal_id", 'number', v_row."number", 'fiscalYear', v_row."fiscal_year", 'entryDate', v_row."entry_date", 'periodId', v_row."period_id", 'status', v_row."status", 'reference', v_row."reference", 'sourceType', v_row."source_type", 'sourceId', v_row."source_id", 'reversesId', v_row."reverses_id", 'memo', v_row."memo", 'memoKey', v_row."memo_key", 'memoParams', v_row."memo_params", 'total', coalesce((select sum(et."debit") from "better_supabase"."accounting_entry_lines" et where et."entry_id" = v_row."id"), 0)::text, 'postedAt', v_row."posted_at", 'postedBy', v_row."posted_by", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'lines', coalesce((select jsonb_agg(jsonb_build_object('id', el."id", 'accountId', el."account_id", 'accountCode', ea."code", 'accountName', ea."name", 'debit', el."debit"::text, 'credit', el."credit"::text, 'currency', el."currency", 'amountCurrency', el."amount_currency"::text, 'fxRate', el."fx_rate"::text, 'taxCodeId', el."tax_code_id", 'taxAmount', el."tax_amount"::text, 'partyId', el."party_id", 'dimensions', el."dimensions", 'description', el."description") order by el."position", el."id") from "better_supabase"."accounting_entry_lines" el join "better_supabase"."accounting_accounts" ea on ea."id" = el."account_id" where el."entry_id" = v_row."id"), '[]'::jsonb));
end;
$$;

revoke execute
  on function "better_supabase"."post_accounting_opening_balances"(uuid, integer, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."post_accounting_opening_balances"(uuid, integer, uuid)
  to authenticated, service_role;

-- The import target of the accounting_account entity: item.data is the input
-- of upsert_accounting_account, with parentCode for the parent by code.
create or replace function "better_supabase"."import_accounting_account" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid := (import_accounting_account.item ->> 'tenant')::uuid;
  v_data jsonb := import_accounting_account.item -> 'data';
  v_parent uuid;
  v_row jsonb;
begin
  if jsonb_typeof(import_accounting_account.item -> 'data') is distinct from 'object' then
    raise exception 'an account item needs data' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    v_parent := (select y."id" from "better_supabase"."accounting_accounts" y where y."tenant_id" = v_tenant and case when nullif(v_data ->> 'parentId', '') is not null then y."id" = nullif(v_data ->> 'parentId', '')::uuid else y."code" = v_data ->> 'parentCode' end);
    if coalesce(nullif(v_data ->> 'parentId', ''), nullif(v_data ->> 'parentCode', '')) is not null and v_parent is null then
      raise exception 'the parent account isn''t an account of the organization; import parents first' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
    end if;
    v_row := "better_supabase"."upsert_accounting_account"(v_tenant, v_data ->> 'code', v_data ->> 'name', v_data ->> 'type', nullif(v_data ->> 'subtype', ''),
      v_parent, nullif(v_data ->> 'currency', ''), coalesce((v_data ->> 'reconcilable')::boolean, false),
      import_accounting_account.subject_id::uuid, nullif(v_data ->> 'normalSide', ''), nullif(v_data ->> 'defaultTaxCodeId', '')::uuid,
      coalesce((v_data ->> 'active')::boolean, true));
  exception
    when invalid_text_representation then
      raise exception 'an account''s ids are uuids and its flags booleans' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end;
  return jsonb_build_object('subjectId', v_row ->> 'id', 'updatedAt', v_row ->> 'updatedAt');
end;
$$;

revoke execute
  on function "better_supabase"."import_accounting_account"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."import_accounting_account"(uuid, jsonb, text)
  to service_role;

-- The import target of the accounting_journal entity: item.data is the input
-- of upsert_accounting_journal, with defaultAccountCode, contraAccountCode and
-- bankAccountCode for accounts by code.
create or replace function "better_supabase"."import_accounting_journal" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid := (import_accounting_journal.item ->> 'tenant')::uuid;
  v_data jsonb := import_accounting_journal.item -> 'data';
  v_default uuid;
  v_contra uuid;
  v_bank uuid;
  v_row jsonb;
begin
  if jsonb_typeof(import_accounting_journal.item -> 'data') is distinct from 'object' then
    raise exception 'a journal item needs data' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    v_default := (select y."id" from "better_supabase"."accounting_accounts" y where y."tenant_id" = v_tenant and case when nullif(v_data ->> 'defaultAccountId', '') is not null then y."id" = nullif(v_data ->> 'defaultAccountId', '')::uuid else y."code" = v_data ->> 'defaultAccountCode' end);
    v_contra := (select y."id" from "better_supabase"."accounting_accounts" y where y."tenant_id" = v_tenant and case when nullif(v_data ->> 'contraAccountId', '') is not null then y."id" = nullif(v_data ->> 'contraAccountId', '')::uuid else y."code" = v_data ->> 'contraAccountCode' end);
    v_bank := (select y."id" from "better_supabase"."accounting_accounts" y where y."tenant_id" = v_tenant and case when nullif(v_data ->> 'bankAccountId', '') is not null then y."id" = nullif(v_data ->> 'bankAccountId', '')::uuid else y."code" = v_data ->> 'bankAccountCode' end);
  exception
    when invalid_text_representation then
      raise exception 'a journal''s account ids are uuids' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end;
  if (coalesce(nullif(v_data ->> 'defaultAccountId', ''), nullif(v_data ->> 'defaultAccountCode', '')) is not null and v_default is null)
    or (coalesce(nullif(v_data ->> 'contraAccountId', ''), nullif(v_data ->> 'contraAccountCode', '')) is not null and v_contra is null)
    or (coalesce(nullif(v_data ->> 'bankAccountId', ''), nullif(v_data ->> 'bankAccountCode', '')) is not null and v_bank is null) then
    raise exception 'an account of the journal isn''t an account of the organization; import accounts first' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  v_row := "better_supabase"."upsert_accounting_journal"(v_tenant, v_data ->> 'code', v_data ->> 'name', v_data ->> 'type', v_default,
    nullif(v_data ->> 'currency', ''), import_accounting_journal.subject_id::uuid, v_contra, v_bank);
  return jsonb_build_object('subjectId', v_row ->> 'id', 'updatedAt', v_row ->> 'updatedAt');
end;
$$;

revoke execute
  on function "better_supabase"."import_accounting_journal"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."import_accounting_journal"(uuid, jsonb, text)
  to service_role;

-- Opens the fiscal year of an imported entry: twelve monthly periods from the
-- start month, and closes earlier open years when closeHistorical is set.
create or replace function "better_supabase"."ensure_import_periods" (
  tenant           uuid,
  entry_date       date,
  start_month      integer,
  close_historical boolean
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_month integer := least(greatest(coalesce(ensure_import_periods.start_month, 1), 1), 12);
  v_year integer := extract(year from ensure_import_periods.entry_date)::integer;
  v_start date;
  v_index integer;
begin
  if extract(month from ensure_import_periods.entry_date) < v_month then
    v_year := v_year - 1;
  end if;
  v_start := make_date(v_year, v_month, 1);
  if not exists (select 1 from "better_supabase"."accounting_periods" y where y."tenant_id" = ensure_import_periods.tenant and y."fiscal_year" = v_year) then
    for v_index in 0..11 loop
      insert into "better_supabase"."accounting_periods" ("tenant_id", "fiscal_year", "number", "starts_on", "ends_on")
      values (ensure_import_periods.tenant, v_year, v_index + 1, (v_start + make_interval(months => v_index))::date,
        (v_start + make_interval(months => v_index + 1))::date - 1);
    end loop;
  end if;
  if ensure_import_periods.close_historical then
    update "better_supabase"."accounting_periods" y set "status" = 'closed', "closed_at" = now()
    where y."tenant_id" = ensure_import_periods.tenant and y."fiscal_year" < v_year and y."status" = 'open';
  end if;
end;
$$;

revoke execute
  on function "better_supabase"."ensure_import_periods"(uuid, date, integer, boolean)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."ensure_import_periods"(uuid, date, integer, boolean)
  to service_role;

-- The import target of the accounting_entry entity: item.data is { journalCode
-- | journalId, entryDate, memo?, reference?, post?, lines: [{ accountCode |
-- accountId, debit, credit, ... }] } with the amounts of upsert_accounting_entry.
-- The lines must balance, or the item is reported as an error and nothing is
-- written. The entry posts unless post is false; in import mode it may land in
-- a closed period, never in a locked one. A changed item whose stored entry is
-- no longer a draft leaves that entry as it is and returns the warning
-- IMPORT_ENTRY_POSTED and counts as unchanged; its record takes the new hash.
create or replace function "better_supabase"."import_accounting_entry" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid := (import_accounting_entry.item ->> 'tenant')::uuid;
  v_data jsonb := import_accounting_entry.item -> 'data';
  v_journal uuid;
  v_lines jsonb;
  v_debit numeric;
  v_credit numeric;
  v_row jsonb;
begin
  if jsonb_typeof(import_accounting_entry.item -> 'data') is distinct from 'object' then
    raise exception 'an entry item needs data' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if import_accounting_entry.subject_id is not null and exists (
    select 1 from "better_supabase"."accounting_entries" y
    where y."id" = import_accounting_entry.subject_id::uuid and y."tenant_id" = v_tenant and y."status" <> 'draft'
  ) then
    return jsonb_build_object('subjectId', import_accounting_entry.subject_id, 'unchanged', true, 'warnings', jsonb_build_array(jsonb_build_object(
      'code', 'IMPORT_ENTRY_POSTED', 'message', 'the entry is posted, so the import leaves it as it is; reverse it to change it')));
  end if;
  if jsonb_typeof(v_data -> 'lines') is distinct from 'array' or jsonb_array_length(v_data -> 'lines') < 2 then
    raise exception 'an entry needs at least two lines' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    v_journal := (select y."id" from "better_supabase"."accounting_journals" y where y."tenant_id" = v_tenant
      and case when nullif(v_data ->> 'journalId', '') is not null then y."id" = nullif(v_data ->> 'journalId', '')::uuid else y."code" = v_data ->> 'journalCode' end);
    select jsonb_agg((e.value - 'accountCode') || jsonb_build_object('accountId', (select y."id" from "better_supabase"."accounting_accounts" y where y."tenant_id" = v_tenant and case when nullif(e.value ->> 'accountId', '') is not null then y."id" = nullif(e.value ->> 'accountId', '')::uuid else y."code" = e.value ->> 'accountCode' end)) order by e.ordinality),
      coalesce(sum((coalesce(nullif(e.value ->> 'debit', ''), '0'))::numeric), 0),
      coalesce(sum((coalesce(nullif(e.value ->> 'credit', ''), '0'))::numeric), 0)
    into v_lines, v_debit, v_credit
    from jsonb_array_elements(v_data -> 'lines') with ordinality e;
  exception
    when invalid_text_representation then
      raise exception 'an entry''s ids are uuids and its amounts integers' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end;
  if v_journal is null then
    raise exception 'the journal isn''t a journal of the organization; import journals first' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(v_lines) e where e.value ->> 'accountId' is null) then
    raise exception 'a line''s account isn''t an account of the organization; import accounts first' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if v_debit <> v_credit then
    raise exception 'the lines don''t balance: debits and credits differ' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  perform "better_supabase"."ensure_import_periods"(v_tenant, (v_data ->> 'entryDate')::date,
    coalesce((import_accounting_entry.item -> 'options' -> 'fiscalYear' ->> 'startMonth')::integer, 1),
    coalesce((import_accounting_entry.item -> 'options' ->> 'closeHistorical')::boolean, false));
  v_row := "better_supabase"."upsert_accounting_entry"(v_journal, (v_data ->> 'entryDate')::date, v_lines, nullif(v_data ->> 'memo', ''), nullif(v_data ->> 'reference', ''),
    null, null, import_accounting_entry.subject_id::uuid);
  if coalesce((v_data ->> 'post')::boolean, true) then
    v_row := "better_supabase"."post_accounting_entry"((v_row ->> 'id')::uuid);
  end if;
  return jsonb_build_object('subjectId', v_row ->> 'id');
end;
$$;

revoke execute
  on function "better_supabase"."import_accounting_entry"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."import_accounting_entry"(uuid, jsonb, text)
  to service_role;

-- The import target of the accounting_opening_balance entity: item.data is
-- { fiscalYear, accountCode | accountId, partyId?, amount }. Post the year's
-- rows with post_accounting_opening_balances once they are all in.
create or replace function "better_supabase"."import_accounting_opening_balance" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid := (import_accounting_opening_balance.item ->> 'tenant')::uuid;
  v_data jsonb := import_accounting_opening_balance.item -> 'data';
  v_account uuid;
begin
  if jsonb_typeof(import_accounting_opening_balance.item -> 'data') is distinct from 'object' then
    raise exception 'an opening balance item needs data' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  if coalesce(v_data ->> 'fiscalYear', '') !~ '^[0-9]{4}$' or coalesce(v_data ->> 'amount', '') !~ '^-?[0-9]{1,18}$' then
    raise exception 'an opening balance needs a fiscalYear and an integer amount' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end if;
  begin
    v_account := (select y."id" from "better_supabase"."accounting_accounts" y where y."tenant_id" = v_tenant and case when nullif(v_data ->> 'accountId', '') is not null then y."id" = nullif(v_data ->> 'accountId', '')::uuid else y."code" = v_data ->> 'accountCode' end);
    return jsonb_build_object('subjectId', "better_supabase"."accounting_opening_write"(v_tenant, (v_data ->> 'fiscalYear')::integer, v_account,
      nullif(v_data ->> 'partyId', '')::uuid, (v_data ->> 'amount')::bigint));
  exception
    when invalid_text_representation then
      raise exception 'an opening balance''s ids are uuids' using errcode = '22023', hint = 'IMPORT_ITEM_INVALID';
  end;
end;
$$;

revoke execute
  on function "better_supabase"."import_accounting_opening_balance"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."import_accounting_opening_balance"(uuid, jsonb, text)
  to service_role;

-- The tax return of a date range: a line with a tax code counts as tax when it
-- is on the code's account, or for a code without one on an account that plays
-- tax_payable or tax_receivable, and as base otherwise. Sales count credits and
-- purchases debits, so a credit note lowers both.
create or replace function "better_supabase"."accounting_tax_report" (
  tenant uuid,
  since  date,
  until  date
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  with booked as (
    select y."tax_code_id" as tax_code, y."credit" - y."debit" as net,
      coalesce(y."account_id" = (case when w."type" = 'purchase' then w."purchase_account_id" else coalesce(w."sales_account_id", w."purchase_account_id") end),
        exists (select 1 from "better_supabase"."accounting_account_roles" q where q."tenant_id" = z."tenant_id" and q."account_id" = y."account_id" and q."role" in ('tax_payable', 'tax_receivable'))) as is_tax
    from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    join "better_supabase"."tax_codes" w on w."id" = y."tax_code_id"
    where z."tenant_id" = accounting_tax_report.tenant and z."status" in ('posted', 'reversed')
      and z."entry_date" >= accounting_tax_report.since and z."entry_date" <= accounting_tax_report.until
  ),
  codes as (
    select w."id" as id, w."code" as code, w."name" as name,
      (case when w."type" = 'purchase' then 'purchase' else 'sales' end) as kind,
      coalesce("better_supabase"."tax_rate_on"(w."id", accounting_tax_report.until), 0) as rate_bps, w."return_boxes" as boxes,
      (case when w."type" = 'purchase' then -1 else 1 end) * coalesce(sum(b.net) filter (where not b.is_tax), 0) as base,
      (case when w."type" = 'purchase' then -1 else 1 end) * coalesce(sum(b.net) filter (where b.is_tax), 0) as tax
    from booked b join "better_supabase"."tax_codes" w on w."id" = b.tax_code
    group by w."id"
  )
  select jsonb_build_object(
    'organizationId', accounting_tax_report.tenant,
    'since', accounting_tax_report.since,
    'until', accounting_tax_report.until,
    'currency', (select st."functional_currency" from "better_supabase"."accounting_settings" st where st."tenant_id" = accounting_tax_report.tenant),
    'codes', coalesce((select jsonb_agg(jsonb_build_object('taxCodeId', c.id, 'code', c.code, 'name', c.name, 'kind', c.kind,
      'rateBps', c.rate_bps, 'reportBoxes', to_jsonb(c.boxes), 'base', c.base::text, 'tax', c.tax::text) order by c.code) from codes c), '[]'::jsonb),
    'boxes', coalesce((select jsonb_agg(jsonb_build_object('box', x.box, 'base', x.base::text, 'tax', x.tax::text) order by x.box)
      from (select q.box, sum(c.base) as base, sum(c.tax) as tax from codes c cross join unnest(c.boxes) q(box) group by q.box) x), '[]'::jsonb),
    'salesTax', coalesce((select sum(c.tax) from codes c where c.kind = 'sales'), 0)::text,
    'purchaseTax', coalesce((select sum(c.tax) from codes c where c.kind = 'purchase'), 0)::text,
    'netTax', coalesce((select sum(case when c.kind = 'sales' then c.tax else -c.tax end) from codes c), 0)::text
  )
$$;

revoke execute
  on function "better_supabase"."accounting_tax_report"(uuid, date, date)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_tax_report"(uuid, date, date)
  to authenticated, service_role;

-- Sets or clears the RGS code of accounts in one call. mappings is an array of
-- { accountId or accountCode, rgsCode }; a null rgsCode clears the account's
-- code. The call is all or nothing, and returns every mapping.
create or replace function "better_supabase"."set_accounting_rgs_mappings" (
  tenant   uuid,
  mappings jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_item jsonb;
  v_account uuid;
  v_code text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_accounting_rgs_mappings.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage the RGS mapping' using errcode = '42501', hint = 'ACCOUNTING_RGS_FORBIDDEN';
  end if;
  if set_accounting_rgs_mappings.mappings is null or jsonb_typeof(set_accounting_rgs_mappings.mappings) <> 'array' then
    raise exception 'mappings is an array of accounts with an RGS code' using errcode = '22023', hint = 'ACCOUNTING_RGS_INVALID';
  end if;
  if jsonb_array_length(set_accounting_rgs_mappings.mappings) > 5000 then
    raise exception 'at most 5000 mappings per call' using errcode = '22023', hint = 'ACCOUNTING_RGS_INVALID';
  end if;
  for v_item in select value from jsonb_array_elements(set_accounting_rgs_mappings.mappings) loop
    if jsonb_typeof(v_item) <> 'object' then
      raise exception 'each mapping is an object' using errcode = '22023', hint = 'ACCOUNTING_RGS_INVALID';
    end if;
    v_code := nullif(trim(v_item ->> 'rgsCode'), '');
    if v_code is not null and v_code !~ '^[BW][A-Za-z]{2,29}$' then
      raise exception 'an RGS code starts with B or W and has 2 to 29 letters' using errcode = '22023', hint = 'ACCOUNTING_RGS_INVALID';
    end if;
    select y."id" into v_account from "better_supabase"."accounting_accounts" y
    where y."tenant_id" = set_accounting_rgs_mappings.tenant
      and ((v_item ->> 'accountId' is not null and y."id" = (v_item ->> 'accountId')::uuid)
        or (v_item ->> 'accountId' is null and v_item ->> 'accountCode' is not null and y."code" = v_item ->> 'accountCode'));
    if v_account is null then
      raise exception 'account not found' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
    end if;
    if v_code is null then
      delete from "better_supabase"."accounting_rgs_mappings" y where y."tenant_id" = set_accounting_rgs_mappings.tenant and y."account_id" = v_account;
    else
      insert into "better_supabase"."accounting_rgs_mappings" ("tenant_id", "account_id", "rgs_code")
      values (set_accounting_rgs_mappings.tenant, v_account, v_code)
      on conflict ("tenant_id", "account_id") do update set "rgs_code" = excluded."rgs_code", "updated_at" = now();
    end if;
  end loop;
  return coalesce((
    select jsonb_agg(jsonb_build_object('organizationId', x."tenant_id", 'accountId', x."account_id", 'accountCode', y."code", 'accountName', y."name", 'rgsCode', x."rgs_code", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by y."code")
    from "better_supabase"."accounting_rgs_mappings" x join "better_supabase"."accounting_accounts" y on y."id" = x."account_id"
    where x."tenant_id" = set_accounting_rgs_mappings.tenant
  ), '[]'::jsonb);
end;
$$;

revoke execute
  on function "better_supabase"."set_accounting_rgs_mappings"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."set_accounting_rgs_mappings"(uuid, jsonb)
  to authenticated, service_role;

-- Every mapping of the organization, by account code.
create or replace function "better_supabase"."list_accounting_rgs_mappings" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce((
    select jsonb_agg(jsonb_build_object('organizationId', x."tenant_id", 'accountId', x."account_id", 'accountCode', y."code", 'accountName', y."name", 'rgsCode', x."rgs_code", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by y."code")
    from "better_supabase"."accounting_rgs_mappings" x join "better_supabase"."accounting_accounts" y on y."id" = x."account_id"
    where x."tenant_id" = list_accounting_rgs_mappings.tenant
  ), '[]'::jsonb)
$$;

revoke execute on function "better_supabase"."list_accounting_rgs_mappings"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_accounting_rgs_mappings"(uuid)
  to authenticated, service_role;

-- The facts the control rules read for a date range: every account with its
-- roles, RGS code and balance at the end of the range, entries that do not
-- balance, entries posted after their period closed, the draft entries of the
-- range and, when the books carry tax codes, the net tax of the tax report
-- against the net credit movement of the tax accounts. Movement from bank and
-- cash journals is left out, so paying the tax office does not read as a
-- difference. Lists hold at most 200 entries.
create or replace function "better_supabase"."accounting_control_snapshot" (
  tenant uuid,
  since  date,
  until  date
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_vat jsonb := null;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', accounting_control_snapshot.tenant, 'accounting.read'), false)) then
    raise exception 'not allowed to read accounting' using errcode = '42501', hint = 'ACCOUNTING_CONTROL_FORBIDDEN';
  end if;
  if accounting_control_snapshot.since is null or accounting_control_snapshot.until is null or accounting_control_snapshot.until < accounting_control_snapshot.since then
    raise exception 'a control run needs a range with a start on or before its end' using errcode = '22023', hint = 'ACCOUNTING_CONTROL_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
    where z."tenant_id" = accounting_control_snapshot.tenant and y."tax_code_id" is not null
      and z."status" in ('posted', 'reversed')
      and z."entry_date" >= accounting_control_snapshot.since and z."entry_date" <= accounting_control_snapshot.until
  ) then
    select jsonb_build_object(
      'reportNetTax', ("better_supabase"."accounting_tax_report"(accounting_control_snapshot.tenant, accounting_control_snapshot.since, accounting_control_snapshot.until) ->> 'netTax'),
      'ledgerNetTax', coalesce((
        select sum(y."credit" - y."debit")
        from "better_supabase"."accounting_entry_lines" y
        join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
        join "better_supabase"."accounting_journals" w on w."id" = z."journal_id"
        join "better_supabase"."accounting_account_roles" q on q."account_id" = y."account_id" and q."tenant_id" = z."tenant_id" and q."role" in ('tax_payable', 'tax_receivable')
        where z."tenant_id" = accounting_control_snapshot.tenant and z."status" in ('posted', 'reversed')
          and w."type" not in ('bank', 'cash')
          and z."entry_date" >= accounting_control_snapshot.since and z."entry_date" <= accounting_control_snapshot.until
      ), 0)::text
    ) into v_vat;
  end if;
  return jsonb_build_object(
    'organizationId', accounting_control_snapshot.tenant,
    'since', accounting_control_snapshot.since,
    'until', accounting_control_snapshot.until,
    'accounts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', x."id", 'code', x."code", 'name', x."name", 'type', x."type", 'subtype', x."subtype",
        'normalSide', x."normal_side",
        'roles', coalesce((select jsonb_agg(q."role" order by q."role") from "better_supabase"."accounting_account_roles" q where q."tenant_id" = x."tenant_id" and q."account_id" = x."id"), '[]'::jsonb),
        'rgsCode', g."rgs_code",
        'active', x."active" and x."archived_at" is null,
        'used', b.net is not null,
        'balance', coalesce(b.net, 0)::text
      ) order by x."code")
      from "better_supabase"."accounting_accounts" x
      left join "better_supabase"."accounting_rgs_mappings" g on g."tenant_id" = x."tenant_id" and g."account_id" = x."id"
      left join (
        select y."account_id" as account, sum(y."debit" - y."credit") as net
        from "better_supabase"."accounting_entry_lines" y join "better_supabase"."accounting_entries" z on z."id" = y."entry_id"
        where z."tenant_id" = accounting_control_snapshot.tenant and z."status" in ('posted', 'reversed')
          and z."entry_date" <= accounting_control_snapshot.until
        group by y."account_id"
      ) b on b.account = x."id"
      where x."tenant_id" = accounting_control_snapshot.tenant
    ), '[]'::jsonb),
    'unbalancedEntries', coalesce((
      select jsonb_agg(u.item order by u.entry_date, u.number) from (
        select z."entry_date" as entry_date, z."number" as number, jsonb_build_object(
          'id', z."id", 'number', z."number", 'entryDate', z."entry_date", 'status', z."status",
          'debit', sum(y."debit")::text, 'credit', sum(y."credit")::text) as item
        from "better_supabase"."accounting_entries" z join "better_supabase"."accounting_entry_lines" y on y."entry_id" = z."id"
        where z."tenant_id" = accounting_control_snapshot.tenant
          and z."entry_date" >= accounting_control_snapshot.since and z."entry_date" <= accounting_control_snapshot.until
        group by z."id"
        having sum(y."debit") <> sum(y."credit")
        order by z."entry_date", z."number"
        limit 200
      ) u
    ), '[]'::jsonb),
    'lateEntries', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', z."id", 'number', z."number", 'entryDate', z."entry_date", 'postedAt', z."posted_at",
        'periodId', w."id", 'closedAt', w."closed_at") order by z."entry_date", z."number")
      from "better_supabase"."accounting_entries" z join "better_supabase"."accounting_periods" w on w."id" = z."period_id"
      where z."tenant_id" = accounting_control_snapshot.tenant and z."status" in ('posted', 'reversed')
        and w."status" in ('closed', 'locked') and w."closed_at" is not null and z."posted_at" > w."closed_at"
        and z."entry_date" >= accounting_control_snapshot.since and z."entry_date" <= accounting_control_snapshot.until
    ), '[]'::jsonb),
    'draftEntries', (
      select count(*) from "better_supabase"."accounting_entries" z
      where z."tenant_id" = accounting_control_snapshot.tenant and z."status" = 'draft'
        and z."entry_date" >= accounting_control_snapshot.since and z."entry_date" <= accounting_control_snapshot.until
    ),
    'vat', v_vat
  );
end;
$$;

revoke execute
  on function "better_supabase"."accounting_control_snapshot"(uuid, date, date)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_control_snapshot"(uuid, date, date)
  to authenticated, service_role;

-- Saves the report of one run. posted and skipped are arrays; a report with
-- neither is refused, since a run that saw no transactions has nothing to
-- report.
create or replace function "better_supabase"."save_accounting_import_report" (
  tenant      uuid,
  report_date date,
  source      text,
  posted      jsonb default '[]'::jsonb,
  skipped     jsonb default '[]'::jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_import_reports"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_accounting_import_report.tenant, 'accounting.post'), false)) then
    raise exception 'not allowed to post accounting entries' using errcode = '42501', hint = 'ACCOUNTING_IMPORT_REPORT_FORBIDDEN';
  end if;
  if save_accounting_import_report.report_date is null or nullif(trim(save_accounting_import_report.source), '') is null or length(trim(save_accounting_import_report.source)) > 50 then
    raise exception 'a report needs a date and a source of at most 50 characters' using errcode = '22023', hint = 'ACCOUNTING_IMPORT_REPORT_INVALID';
  end if;
  if jsonb_typeof(coalesce(save_accounting_import_report.posted, 'null'::jsonb)) <> 'array' or jsonb_typeof(coalesce(save_accounting_import_report.skipped, 'null'::jsonb)) <> 'array' then
    raise exception 'posted and skipped are arrays' using errcode = '22023', hint = 'ACCOUNTING_IMPORT_REPORT_INVALID';
  end if;
  if jsonb_array_length(save_accounting_import_report.posted) + jsonb_array_length(save_accounting_import_report.skipped) = 0 then
    raise exception 'a report lists at least one transaction' using errcode = '22023', hint = 'ACCOUNTING_IMPORT_REPORT_INVALID';
  end if;
  insert into "better_supabase"."accounting_import_reports" ("tenant_id", "report_date", "source", "posted", "skipped", "created_by")
  values (save_accounting_import_report.tenant, save_accounting_import_report.report_date, trim(save_accounting_import_report.source),
    save_accounting_import_report.posted, save_accounting_import_report.skipped, (select auth.uid()))
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'reportDate', v_row."report_date", 'source', v_row."source", 'posted', v_row."posted", 'skipped', v_row."skipped", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."save_accounting_import_report"(uuid, date, text, jsonb, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."save_accounting_import_report"(uuid, date, text, jsonb, jsonb)
  to authenticated, service_role;

-- The reports of a date range (default every report), the latest first.
create or replace function "better_supabase"."list_accounting_import_reports" (
  tenant uuid,
  since  date default null,
  until  date default null
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_accounting_import_reports.tenant, 'accounting.read'), false)) then
    raise exception 'not allowed to read accounting' using errcode = '42501', hint = 'ACCOUNTING_IMPORT_REPORT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'reportDate', x."report_date", 'source', x."source", 'posted', x."posted", 'skipped', x."skipped", 'createdBy', x."created_by", 'createdAt', x."created_at") order by x."report_date" desc, x."created_at" desc), '[]'::jsonb)
    from "better_supabase"."accounting_import_reports" x
    where x."tenant_id" = list_accounting_import_reports.tenant
      and (list_accounting_import_reports.since is null or x."report_date" >= list_accounting_import_reports.since)
      and (list_accounting_import_reports.until is null or x."report_date" <= list_accounting_import_reports.until)
  );
end;
$$;

revoke execute
  on function "better_supabase"."list_accounting_import_reports"(uuid, date, date)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_import_reports"(uuid, date, date)
  to authenticated, service_role;

-- Which of the source ids already have an entry of this source type, whatever
-- its status. A reversed entry counts: undoing a booking is a decision a rule
-- run must not take back.
create or replace function "better_supabase"."accounting_imported_sources" (
  tenant      uuid,
  source_type text,
  source_ids  jsonb
)
  returns jsonb
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', accounting_imported_sources.tenant, 'accounting.read'), false)) then
    raise exception 'not allowed to read accounting' using errcode = '42501', hint = 'ACCOUNTING_IMPORT_REPORT_FORBIDDEN';
  end if;
  if accounting_imported_sources.source_ids is null or jsonb_typeof(accounting_imported_sources.source_ids) <> 'array' then
    raise exception 'source_ids is an array of ids' using errcode = '22023', hint = 'ACCOUNTING_IMPORT_REPORT_INVALID';
  end if;
  return (
    select coalesce(jsonb_agg(distinct y."source_id"), '[]'::jsonb)
    from "better_supabase"."accounting_entries" y
    where y."tenant_id" = accounting_imported_sources.tenant
      and y."source_type" = accounting_imported_sources.source_type
      and y."source_id" in (select value from jsonb_array_elements_text(accounting_imported_sources.source_ids))
  );
end;
$$;

revoke execute
  on function "better_supabase"."accounting_imported_sources"(uuid, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_imported_sources"(uuid, text, jsonb)
  to authenticated, service_role;

create table "better_supabase"."accounting_budgets" (
  "id"          uuid        primary key default gen_random_uuid(),
  "tenant_id"   uuid        not null,
  "name"        text        not null constraint bsb_accounting_budgets_name_check
    check (length("name") >= 1 and length("name") <= 200),
  "fiscal_year" integer     not null constraint bsb_accounting_budgets_fiscal_year_check
    check ("fiscal_year" >= 1900 and "fiscal_year" <= 9999),
  "status"      text        not null default 'draft' constraint bsb_accounting_budgets_status_check
    check ("status" in ('draft', 'approved', 'archived')),
  "created_by"  uuid,
  "created_at"  timestamptz not null default now(),
  "updated_at"  timestamptz not null default now(),
  unique ("tenant_id", "fiscal_year", "name")
);

alter table "better_supabase"."accounting_budgets"
  enable row level security;

revoke all on "better_supabase"."accounting_budgets" from public, anon, authenticated;

grant select on "better_supabase"."accounting_budgets" to authenticated;

grant all on "better_supabase"."accounting_budgets" to service_role;

create policy bsb_accounting_budgets_read on "better_supabase"."accounting_budgets"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_budget_lines" (
  "id"         uuid primary key default gen_random_uuid(),
  "tenant_id"  uuid not null,
  "budget_id"  uuid not null references "better_supabase"."accounting_budgets" ("id")
    on delete cascade,
  "account_id" uuid not null references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  -- The period of the budget's fiscal year, 1 to 12.
  "period_number" smallint not null constraint bsb_accounting_budget_lines_period_number_check
    check ("period_number" >= 1 and "period_number" <= 12),
  -- The dimension values the amount is for; actuals match lines that carry them.
  "dimensions" jsonb not null default '{}'::jsonb
    constraint bsb_accounting_budget_lines_dimensions_check
    check (jsonb_typeof("dimensions") = 'object'),
  -- Minor units of the functional currency, in the account's natural sign.
  "amount" bigint not null,
  unique ("budget_id", "account_id", "period_number", "dimensions")
);

create index "accounting_budget_lines_account_idx"
  on "better_supabase"."accounting_budget_lines" ("account_id");

alter table "better_supabase"."accounting_budget_lines"
  enable row level security;

revoke all on "better_supabase"."accounting_budget_lines" from public, anon, authenticated;

grant select on "better_supabase"."accounting_budget_lines" to authenticated;

grant all on "better_supabase"."accounting_budget_lines" to service_role;

create policy bsb_accounting_budget_lines_read on "better_supabase"."accounting_budget_lines"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

-- Creates a budget, or renames it, moves its status (draft, approved,
-- archived) and, when lines is given, replaces its lines. Each line names an
-- account (accountId or accountCode), a periodNumber, an amount and optional
-- dimensions.
create or replace function "better_supabase"."upsert_accounting_budget" (
  tenant      uuid,
  name        text,
  fiscal_year integer,
  status      text    default null,
  lines       jsonb   default null,
  budget_id   uuid    default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_budgets"%rowtype;
  v_line record;
  v_account uuid;
  v_created boolean := upsert_accounting_budget.budget_id is null;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_budget.tenant, 'accounting.write'), false)) then
    raise exception 'not allowed to write budgets' using errcode = '42501', hint = 'ACCOUNTING_BUDGET_FORBIDDEN';
  end if;
  if length(trim(coalesce(upsert_accounting_budget.name, ''))) not between 1 and 200
    or coalesce(upsert_accounting_budget.fiscal_year, 0) not between 1900 and 9999 then
    raise exception 'a budget needs a name of 1 to 200 characters and a fiscal year' using errcode = '22023', hint = 'ACCOUNTING_BUDGET_INVALID';
  end if;
  if coalesce(upsert_accounting_budget.status, 'draft') not in ('draft', 'approved', 'archived') then
    raise exception 'status must be draft, approved or archived' using errcode = '22023', hint = 'ACCOUNTING_BUDGET_INVALID';
  end if;
  if upsert_accounting_budget.lines is not null and jsonb_typeof(upsert_accounting_budget.lines) <> 'array' then
    raise exception 'lines is an array' using errcode = '22023', hint = 'ACCOUNTING_BUDGET_INVALID';
  end if;
  if v_created then
    insert into "better_supabase"."accounting_budgets" ("tenant_id", "name", "fiscal_year", "status", "created_by")
    values (upsert_accounting_budget.tenant, trim(upsert_accounting_budget.name), upsert_accounting_budget.fiscal_year,
      coalesce(upsert_accounting_budget.status, 'draft'), auth.uid())
    returning * into v_row;
  else
    update "better_supabase"."accounting_budgets" y set "name" = trim(upsert_accounting_budget.name), "fiscal_year" = upsert_accounting_budget.fiscal_year,
      "status" = coalesce(upsert_accounting_budget.status, y."status"), "updated_at" = now()
    where y."id" = upsert_accounting_budget.budget_id and y."tenant_id" = upsert_accounting_budget.tenant
    returning * into v_row;
    if not found then
      raise exception 'budget not found' using errcode = 'P0002', hint = 'ACCOUNTING_BUDGET_NOT_FOUND';
    end if;
  end if;
  if upsert_accounting_budget.lines is not null then
    delete from "better_supabase"."accounting_budget_lines" y where y."budget_id" = v_row."id";
    for v_line in select q.value from jsonb_array_elements(upsert_accounting_budget.lines) q loop
      if jsonb_typeof(v_line.value) is distinct from 'object'
        or coalesce(v_line.value ->> 'amount', '') !~ '^-?[0-9]{1,18}$'
        or coalesce(v_line.value ->> 'periodNumber', '') !~ '^([1-9]|1[0-2])$'
        or (v_line.value ? 'dimensions' and jsonb_typeof(v_line.value -> 'dimensions') <> 'object') then
        raise exception 'every line has an account, a periodNumber from 1 to 12, an integer amount and dimensions as an object' using errcode = '22023', hint = 'ACCOUNTING_BUDGET_INVALID';
      end if;
      select y."id" into v_account from "better_supabase"."accounting_accounts" y
      where y."tenant_id" = v_row."tenant_id"
        and (y."id"::text = v_line.value ->> 'accountId' or y."code" = v_line.value ->> 'accountCode');
      if v_account is null then
        raise exception 'a budget line''s account doesn''t exist here' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
      end if;
      insert into "better_supabase"."accounting_budget_lines" ("tenant_id", "budget_id", "account_id", "period_number", "dimensions", "amount")
      values (v_row."tenant_id", v_row."id", v_account, (v_line.value ->> 'periodNumber')::smallint,
        coalesce(v_line.value -> 'dimensions', '{}'::jsonb), (v_line.value ->> 'amount')::bigint)
      on conflict ("budget_id", "account_id", "period_number", "dimensions")
      do update set "amount" = "better_supabase"."accounting_budget_lines"."amount" + excluded."amount";
      v_account := null;
    end loop;
  end if;
  if v_created then
    perform "better_supabase".emit_event('accounting_budget.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'name', v_row."name", 'fiscalYear', v_row."fiscal_year", 'status', v_row."status"), 'accounting-budgets/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_budget.created',
    category => 'data',
    target_type => 'accounting_budget',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'created budget ' || v_row."name",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'name', v_row."name", 'fiscalYear', v_row."fiscal_year", 'status', v_row."status")
  );
  else
    perform "better_supabase".emit_event('accounting_budget.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'name', v_row."name", 'fiscalYear', v_row."fiscal_year", 'status', v_row."status"), 'accounting-budgets/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_budget.updated',
    category => 'data',
    target_type => 'accounting_budget',
    record_id => v_row."id"::text,
    target_label => v_row."name",
    summary => 'updated budget ' || v_row."name",
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'name', v_row."name", 'fiscalYear', v_row."fiscal_year", 'status', v_row."status")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'fiscalYear', v_row."fiscal_year", 'status', v_row."status", 'total', coalesce((select sum(bt."amount") from "better_supabase"."accounting_budget_lines" bt where bt."budget_id" = v_row."id"), 0)::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'lines', coalesce((select jsonb_agg(jsonb_build_object('id', bx."id", 'accountId', bx."account_id", 'accountCode', ba."code", 'periodNumber', bx."period_number", 'dimensions', bx."dimensions", 'amount', bx."amount"::text) order by ba."code", bx."period_number", bx."id") from "better_supabase"."accounting_budget_lines" bx join "better_supabase"."accounting_accounts" ba on ba."id" = bx."account_id" where bx."budget_id" = v_row."id"), '[]'::jsonb));
end;
$$;

revoke execute
  on function "better_supabase"."upsert_accounting_budget"(uuid, text, integer, text, jsonb, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."upsert_accounting_budget"(uuid, text, integer, text, jsonb, uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."get_accounting_budget" (
  budget_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'fiscalYear', x."fiscal_year", 'status', x."status", 'total', coalesce((select sum(bt."amount") from "better_supabase"."accounting_budget_lines" bt where bt."budget_id" = x."id"), 0)::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'lines', coalesce((select jsonb_agg(jsonb_build_object('id', bx."id", 'accountId', bx."account_id", 'accountCode', ba."code", 'periodNumber', bx."period_number", 'dimensions', bx."dimensions", 'amount', bx."amount"::text) order by ba."code", bx."period_number", bx."id") from "better_supabase"."accounting_budget_lines" bx join "better_supabase"."accounting_accounts" ba on ba."id" = bx."account_id" where bx."budget_id" = x."id"), '[]'::jsonb)) from "better_supabase"."accounting_budgets" x where x."id" = get_accounting_budget.budget_id
$$;

revoke execute on function "better_supabase"."get_accounting_budget"(uuid) from public, anon;

grant execute
  on function "better_supabase"."get_accounting_budget"(uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_budgets" (
  tenant      uuid,
  fiscal_year integer default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'name', x."name", 'fiscalYear', x."fiscal_year", 'status', x."status", 'total', coalesce((select sum(bt."amount") from "better_supabase"."accounting_budget_lines" bt where bt."budget_id" = x."id"), 0)::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."fiscal_year" desc, x."name"), '[]'::jsonb)
  from "better_supabase"."accounting_budgets" x
  where x."tenant_id" = list_accounting_budgets.tenant
    and (list_accounting_budgets.fiscal_year is null or x."fiscal_year" = list_accounting_budgets.fiscal_year)
$$;

revoke execute
  on function "better_supabase"."list_accounting_budgets"(uuid, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_budgets"(uuid, integer)
  to authenticated, service_role;

-- The budget of each account and dimension set next to what posted entries
-- booked in the same periods of the fiscal year (one period, or all of them),
-- both in the account's natural sign, without year-end closing entries.
create or replace function "better_supabase"."accounting_budget_vs_actual" (
  budget_id     uuid,
  period_number integer default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  with budget as (
    select x.* from "better_supabase"."accounting_budgets" x where x."id" = accounting_budget_vs_actual.budget_id
  ),
  planned as (
    select y."account_id" as account, y."dimensions" as dimensions, sum(y."amount") as amount
    from "better_supabase"."accounting_budget_lines" y
    where y."budget_id" = accounting_budget_vs_actual.budget_id
      and (accounting_budget_vs_actual.period_number is null or y."period_number" = accounting_budget_vs_actual.period_number)
    group by y."account_id", y."dimensions"
  ),
  compared as (
    select q.account, q.dimensions, q.amount as budget, ac."code" as code, ac."name" as name, ac."type" as type,
      coalesce((
        select sum(case when ac."type" in ('liability', 'equity', 'income') then z."credit" - z."debit" else z."debit" - z."credit" end)
        from "better_supabase"."accounting_entry_lines" z
        join "better_supabase"."accounting_entries" w on w."id" = z."entry_id"
        join "better_supabase"."accounting_periods" v on v."id" = w."period_id"
        cross join budget g
        where z."account_id" = q.account and z."dimensions" @> any((select "better_supabase"."accounting_expand_dimension_filter"(g."tenant_id", q.dimensions))::jsonb[])
          and w."status" in ('posted', 'reversed') and w."source_type" is distinct from 'fiscal_year'
          and v."tenant_id" = g."tenant_id" and v."fiscal_year" = g."fiscal_year"
          and (accounting_budget_vs_actual.period_number is null or v."number" = accounting_budget_vs_actual.period_number)
      ), 0) as actual
    from planned q join "better_supabase"."accounting_accounts" ac on ac."id" = q.account
  )
  select jsonb_build_object(
    'budgetId', g."id",
    'name', g."name",
    'fiscalYear', g."fiscal_year",
    'periodNumber', accounting_budget_vs_actual.period_number,
    'lines', coalesce((select jsonb_agg(jsonb_build_object('accountId', c.account, 'code', c.code, 'name', c.name, 'type', c.type,
      'dimensions', c.dimensions, 'budget', c.budget::text, 'actual', c.actual::text, 'variance', (c.actual - c.budget)::text)
      order by c.code, c.dimensions::text) from compared c), '[]'::jsonb),
    'budget', coalesce((select sum(c.budget) from compared c), 0)::text,
    'actual', coalesce((select sum(c.actual) from compared c), 0)::text
  )
  from budget g
$$;

revoke execute
  on function "better_supabase"."accounting_budget_vs_actual"(uuid, integer)
  from public, anon;

grant execute
  on function "better_supabase"."accounting_budget_vs_actual"(uuid, integer)
  to authenticated, service_role;

-- Stores a batch of exchange rates, such as one day of a rate provider's feed:
-- a jsonb array of { base, quote, onDate, rate }. A rate already stored for the
-- pair and date stays, so a rate set by hand wins over the feed. Returns how
-- many rates were new.
create or replace function "better_supabase"."set_accounting_fx_rates" (
  tenant uuid,
  rates  jsonb
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_item jsonb;
  v_base text;
  v_quote text;
  v_count integer := 0;
  v_added integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_accounting_fx_rates.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage exchange rates' using errcode = '42501', hint = 'ACCOUNTING_FX_RATE_FORBIDDEN';
  end if;
  if jsonb_typeof(set_accounting_fx_rates.rates) is distinct from 'array' then
    raise exception 'rates is an array of base, quote, onDate and rate' using errcode = '22023', hint = 'ACCOUNTING_FX_RATE_INVALID';
  end if;
  for v_item in select q.value from jsonb_array_elements(set_accounting_fx_rates.rates) q loop
    v_base := upper(trim(v_item ->> 'base'));
    v_quote := upper(trim(v_item ->> 'quote'));
    if coalesce(v_base, '') !~ '^[A-Z]{3}$' or coalesce(v_quote, '') !~ '^[A-Z]{3}$' or v_base = v_quote
      or coalesce(v_item ->> 'onDate', '') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      or coalesce(v_item ->> 'rate', '') !~ '^[0-9]+(\.[0-9]+)?$' or (v_item ->> 'rate')::numeric <= 0 then
      raise exception 'a rate needs two different ISO 4217 codes, a date and a positive decimal rate' using errcode = '22023', hint = 'ACCOUNTING_FX_RATE_INVALID';
    end if;
    insert into "better_supabase"."accounting_fx_rates" ("tenant_id", "base", "quote", "on_date", "rate")
    values (set_accounting_fx_rates.tenant, v_base, v_quote, (v_item ->> 'onDate')::date, (v_item ->> 'rate')::numeric)
    on conflict ("tenant_id", "base", "quote", "on_date") do nothing;
    get diagnostics v_added = row_count;
    v_count := v_count + v_added;
  end loop;
  return v_count;
end;
$$;

revoke execute
  on function "better_supabase"."set_accounting_fx_rates"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."set_accounting_fx_rates"(uuid, jsonb)
  to authenticated, service_role;

-- The organizations the rate feed fills: every one with accounting set up and
-- its functional currency. Service role only: the scheduled fetch reads it.
create or replace function "better_supabase"."list_accounting_fx_targets"()
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('organizationId', y."tenant_id", 'functionalCurrency', y."functional_currency")
    order by y."tenant_id"), '[]'::jsonb)
  from "better_supabase"."accounting_settings" y
$$;

revoke execute
  on function "better_supabase"."list_accounting_fx_targets"()
  from public, anon, authenticated;

grant execute on function "better_supabase"."list_accounting_fx_targets"() to service_role;

-- Revalues the open foreign currency balances at the rate on as_of: for each
-- receivable, payable, bank and other reconcilable account and currency, the
-- books hold the functional amount the lines were booked at, and the
-- adjustment brings it to the balance in the currency at the closing rate. One
-- entry in the first general journal, dated as_of, posts the adjustments
-- against the fx_gain and fx_loss accounts, and a reversal posts on
-- reverse_on (default the first day after the period that holds as_of), so the
-- next period starts at the booked rates and a payment settles at its own.
-- Revaluing a date twice returns the first entry. Returns the entry, its
-- reversal and one row per account and currency; entry_id is null when
-- nothing needs adjusting.
-- @bsb-human-only
create or replace function "better_supabase"."revalue_accounting_currencies" (
  tenant     uuid,
  as_of      date,
  reverse_on date default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_settings "better_supabase"."accounting_settings"%rowtype;
  v_period "better_supabase"."accounting_periods"%rowtype;
  v_journal uuid;
  v_account uuid;
  v_entry "better_supabase"."accounting_entries"%rowtype;
  v_reversal "better_supabase"."accounting_entries"%rowtype;
  v_reverse_on date := revalue_accounting_currencies.reverse_on;
  v_row record;
  v_rate numeric;
  v_target bigint;
  v_adjustment bigint;
  v_gain bigint := 0;
  v_loss bigint := 0;
  v_position smallint := 0;
  v_adjustments jsonb := '[]'::jsonb;
  v_lines integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', revalue_accounting_currencies.tenant, 'accounting.post'), false)) then
    raise exception 'not allowed to post accounting entries' using errcode = '42501', hint = 'ACCOUNTING_ENTRY_FORBIDDEN';
  end if;
  select * into v_settings from "better_supabase"."accounting_settings" y where y."tenant_id" = revalue_accounting_currencies.tenant;
  if not found then
    raise exception 'accounting isn''t set up for this organization; call setup_accounting first' using errcode = 'P0002', hint = 'ACCOUNTING_SETTING_NOT_FOUND';
  end if;
  if revalue_accounting_currencies.as_of is null then
    raise exception 'a revaluation needs the date to revalue at' using errcode = '22023', hint = 'ACCOUNTING_FX_REVALUATION_INVALID';
  end if;
  select * into v_period from "better_supabase"."accounting_periods" y
  where y."tenant_id" = revalue_accounting_currencies.tenant
    and revalue_accounting_currencies.as_of between y."starts_on" and y."ends_on";
  if not found then
    raise exception 'no period covers the date; open its fiscal year first' using errcode = 'P0002', hint = 'ACCOUNTING_PERIOD_NOT_FOUND';
  end if;
  v_reverse_on := coalesce(v_reverse_on, v_period."ends_on" + 1);
  if v_reverse_on <= revalue_accounting_currencies.as_of then
    raise exception 'the reversal date must be after the revaluation date' using errcode = '22023', hint = 'ACCOUNTING_FX_REVALUATION_INVALID';
  end if;
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(
    'accounting-fx-revaluation:' || revalue_accounting_currencies.tenant::text || ':' || revalue_accounting_currencies.as_of::text, 0));
  select * into v_entry from "better_supabase"."accounting_entries" y
  where y."tenant_id" = revalue_accounting_currencies.tenant and y."source_type" = 'fx_revaluation'
    and y."source_id" = revalue_accounting_currencies.as_of::text and y."reverses_id" is null;
  if found then
    select * into v_reversal from "better_supabase"."accounting_entries" y where y."reverses_id" = v_entry."id";
    return jsonb_build_object('organizationId', revalue_accounting_currencies.tenant, 'asOf', revalue_accounting_currencies.as_of,
      'reverseOn', v_reversal."entry_date", 'entryId', v_entry."id", 'reversalId', v_reversal."id", 'created', false,
      'adjustments', coalesce((select jsonb_agg(jsonb_build_object('accountId', z."account_id", 'currency', z."currency",
        'rate', z."fx_rate"::text, 'adjustment', (z."debit" - z."credit")::text) order by z."position")
        from "better_supabase"."accounting_entry_lines" z where z."entry_id" = v_entry."id" and z."fx_rate" is not null), '[]'::jsonb));
  end if;
  select y."id" into v_journal from "better_supabase"."accounting_journals" y
  where y."tenant_id" = revalue_accounting_currencies.tenant and y."type" = 'general'
  order by y."code" limit 1;
  if v_journal is null then
    raise exception 'a revaluation needs a general journal' using errcode = 'BSCFG', hint = 'ACCOUNTING_JOURNAL_NOT_FOUND';
  end if;
  for v_row in
    select z."account_id" as account, z."currency" as currency, w."code" as code, w."normal_side" as normal_side,
      sum(z."amount_currency") as balance, sum(z."debit") - sum(z."credit") as booked
    from "better_supabase"."accounting_entry_lines" z
    join "better_supabase"."accounting_entries" n on n."id" = z."entry_id"
    join "better_supabase"."accounting_accounts" w on w."id" = z."account_id"
    where n."tenant_id" = revalue_accounting_currencies.tenant and n."status" in ('posted', 'reversed')
      and n."entry_date" <= revalue_accounting_currencies.as_of
      and z."currency" <> v_settings."functional_currency"
      and (w."reconcilable" or exists (
        select 1 from "better_supabase"."accounting_account_roles" q where q."account_id" = w."id" and q."role" in ('receivable', 'payable', 'bank')))
    group by z."account_id", z."currency", w."code", w."normal_side"
    order by w."code", z."currency"
  loop
    v_rate := "better_supabase"."accounting_fx_rate"(revalue_accounting_currencies.tenant, v_row.currency, v_settings."functional_currency", revalue_accounting_currencies.as_of);
    v_target := round(v_row.balance * v_rate)::bigint;
    v_adjustment := v_target - v_row.booked;
    continue when v_adjustment = 0;
    if v_lines = 0 then
      insert into "better_supabase"."accounting_entries" ("tenant_id", "journal_id", "entry_date", "source_type", "source_id", "memo", "created_by")
      values (revalue_accounting_currencies.tenant, v_journal, revalue_accounting_currencies.as_of, 'fx_revaluation',
        revalue_accounting_currencies.as_of::text, 'Unrealized exchange differences at ' || revalue_accounting_currencies.as_of::text, auth.uid())
      returning * into v_entry;
    end if;
    v_lines := v_lines + 1;
    v_position := v_position + 1;
    -- The line keeps the currency and no amount in it: only the functional
    -- value of the balance moves, so later revaluations still see the balance.
    insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency",
      "amount_currency", "fx_rate", "description")
    values (revalue_accounting_currencies.tenant, v_entry."id", v_position, v_row.account, greatest(v_adjustment, 0), greatest(-v_adjustment, 0),
      v_row.currency, 0, v_rate, 'Revaluation of ' || v_row.currency);
    -- Whether the move is a gain depends on the side the account normally
    -- holds: more assets or fewer liabilities is a gain.
    if (v_adjustment > 0) = (v_row.normal_side = 'debit') then
      v_gain := v_gain + abs(v_adjustment);
    else
      v_loss := v_loss + abs(v_adjustment);
    end if;
    v_adjustments := v_adjustments || jsonb_build_object('accountId', v_row.account, 'currency', v_row.currency,
      'rate', v_rate::text, 'adjustment', v_adjustment::text);
  end loop;
  if v_lines = 0 then
    return jsonb_build_object('organizationId', revalue_accounting_currencies.tenant, 'asOf', revalue_accounting_currencies.as_of,
      'reverseOn', v_reverse_on, 'entryId', null, 'reversalId', null, 'created', false, 'adjustments', '[]'::jsonb);
  end if;
  if v_gain > 0 then
    select z."account_id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = revalue_accounting_currencies.tenant and z."role" = 'fx_gain' and y."archived_at" is null;
    if v_account is null then
      raise exception 'no account plays the fx_gain or fx_loss role an exchange difference needs' using errcode = 'BSCFG', hint = 'ACCOUNTING_FX_ACCOUNT_MISSING';
    end if;
    v_position := v_position + 1;
    insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency", "amount_currency", "description")
    values (revalue_accounting_currencies.tenant, v_entry."id", v_position, v_account, 0, v_gain, v_settings."functional_currency", -v_gain, 'Unrealized exchange gain');
  end if;
  if v_loss > 0 then
    select z."account_id" into v_account from "better_supabase"."accounting_account_roles" z join "better_supabase"."accounting_accounts" y on y."id" = z."account_id"
      where z."tenant_id" = revalue_accounting_currencies.tenant and z."role" = 'fx_loss' and y."archived_at" is null;
    if v_account is null then
      raise exception 'no account plays the fx_gain or fx_loss role an exchange difference needs' using errcode = 'BSCFG', hint = 'ACCOUNTING_FX_ACCOUNT_MISSING';
    end if;
    v_position := v_position + 1;
    insert into "better_supabase"."accounting_entry_lines" ("tenant_id", "entry_id", "position", "account_id", "debit", "credit", "currency", "amount_currency", "description")
    values (revalue_accounting_currencies.tenant, v_entry."id", v_position, v_account, v_loss, 0, v_settings."functional_currency", v_loss, 'Unrealized exchange loss');
  end if;
  v_entry := "better_supabase"."accounting_post"(v_entry."id");
  v_reversal := "better_supabase"."accounting_reverse"(v_entry."id", v_reverse_on);
  return jsonb_build_object('organizationId', revalue_accounting_currencies.tenant, 'asOf', revalue_accounting_currencies.as_of,
    'reverseOn', v_reverse_on, 'entryId', v_entry."id", 'reversalId', v_reversal."id", 'created', true, 'adjustments', v_adjustments);
end;
$$;

revoke execute
  on function "better_supabase"."revalue_accounting_currencies"(uuid, date, date)
  from public, anon;

grant execute
  on function "better_supabase"."revalue_accounting_currencies"(uuid, date, date)
  to authenticated, service_role;

-- Entities, intercompany postings and consolidation. An entity is a legal
-- entity (or any unit with its own books) kept in one organization's books
-- through two dimensions, entity and affiliate, whose values are entity codes.
create table "better_supabase"."accounting_consolidation_settings" (
  "tenant_id"  uuid        primary key,
  -- The currency the consolidated report is in.
  "presentation_currency" text not null
    constraint bsb_accounting_consolidation_settings_presentation_cur_da56c8ef
    check ("presentation_currency" ~ '^[A-Z]{3}$'),
  -- The equity account that takes the translation difference.
  "translation_account_id" uuid references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  -- The rate type each account type translates at.
  "rate_types" jsonb not null default '{}'::jsonb
    constraint bsb_accounting_consolidation_settings_rate_types_check
    check (jsonb_typeof("rate_types") = 'object'),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now()
);

create index "accounting_consolidation_settings_account_idx"
  on "better_supabase"."accounting_consolidation_settings" ("translation_account_id")
  where "translation_account_id" is not null;

alter table "better_supabase"."accounting_consolidation_settings"
  enable row level security;

revoke all on "better_supabase"."accounting_consolidation_settings" from public, anon, authenticated;

grant select on "better_supabase"."accounting_consolidation_settings" to authenticated;

grant all on "better_supabase"."accounting_consolidation_settings" to service_role;

create policy bsb_accounting_consolidation_settings_read
  on "better_supabase"."accounting_consolidation_settings"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_entities" (
  "id"         uuid        primary key default gen_random_uuid(),
  "tenant_id"  uuid        not null,
  -- The value of the entity and affiliate dimensions.
  "code" text not null constraint bsb_accounting_entities_code_check
    check ("code" ~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$'),
  "name"       text        not null constraint bsb_accounting_entities_name_check
    check (length("name") >= 1 and length("name") <= 200),
  -- The currency the entity keeps its books in.
  "currency" text not null constraint bsb_accounting_entities_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  -- The legal entity (legal-entities block) it stands for, when there is one.
  "legal_entity_id" uuid,
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "code")
);

alter table "better_supabase"."accounting_entities"
  enable row level security;

revoke all on "better_supabase"."accounting_entities" from public, anon, authenticated;

grant select on "better_supabase"."accounting_entities" to authenticated;

grant all on "better_supabase"."accounting_entities" to service_role;

create policy bsb_accounting_entities_read on "better_supabase"."accounting_entities"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_interentity_accounts" (
  "id"                uuid        primary key default gen_random_uuid(),
  "tenant_id"         uuid        not null,
  "entity_code"       text        not null,
  -- Null is the default of the entity for every counterparty.
  "counterparty_code" text,
  -- What the entity is owed by the counterparty, and what it owes.
  "due_from_account_id" uuid not null references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  "due_to_account_id" uuid        not null references "better_supabase"."accounting_accounts" ("id")
    on delete restrict,
  "updated_at"        timestamptz not null default now()
);

create unique index "accounting_interentity_accounts_key_idx"
  on "better_supabase"."accounting_interentity_accounts"
  ("tenant_id", "entity_code", coalesce("counterparty_code", ''));

create index "accounting_interentity_accounts_due_from_idx"
  on "better_supabase"."accounting_interentity_accounts" ("due_from_account_id");

create index "accounting_interentity_accounts_due_to_idx"
  on "better_supabase"."accounting_interentity_accounts" ("due_to_account_id");

alter table "better_supabase"."accounting_interentity_accounts"
  enable row level security;

revoke all on "better_supabase"."accounting_interentity_accounts" from public, anon, authenticated;

grant select on "better_supabase"."accounting_interentity_accounts" to authenticated;

grant all on "better_supabase"."accounting_interentity_accounts" to service_role;

create policy bsb_accounting_interentity_accounts_read
  on "better_supabase"."accounting_interentity_accounts"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_interentity_links" (
  "id"            uuid        primary key default gen_random_uuid(),
  "tenant_id"     uuid        not null,
  "from_entity"   text        not null,
  "to_entity"     text        not null,
  "from_entry_id" uuid        not null references "better_supabase"."accounting_entries" ("id")
    on delete restrict,
  "to_entry_id"   uuid        not null references "better_supabase"."accounting_entries" ("id")
    on delete restrict,
  -- Minor units of currency, the amount the first entity charged the second.
  "amount" bigint not null constraint bsb_accounting_interentity_links_amount_check
    check ("amount" > 0),
  "currency"      text        not null constraint bsb_accounting_interentity_links_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "created_by"    uuid,
  "created_at"    timestamptz not null default now(),
  constraint bsb_accounting_interentity_links_check check ("from_entity" <> "to_entity")
);

create index "accounting_interentity_links_tenant_idx"
  on "better_supabase"."accounting_interentity_links" ("tenant_id", "created_at" desc);

create index "accounting_interentity_links_from_entry_idx"
  on "better_supabase"."accounting_interentity_links" ("from_entry_id");

create index "accounting_interentity_links_to_entry_idx"
  on "better_supabase"."accounting_interentity_links" ("to_entry_id");

alter table "better_supabase"."accounting_interentity_links"
  enable row level security;

revoke all on "better_supabase"."accounting_interentity_links" from public, anon, authenticated;

grant select on "better_supabase"."accounting_interentity_links" to authenticated;

grant all on "better_supabase"."accounting_interentity_links" to service_role;

create policy bsb_accounting_interentity_links_read
  on "better_supabase"."accounting_interentity_links"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_consolidation_rates" (
  "tenant_id"  uuid        not null,
  "base"       text        not null constraint bsb_accounting_consolidation_rates_base_check
    check ("base" ~ '^[A-Z]{3}$'),
  "quote"      text        not null constraint bsb_accounting_consolidation_rates_quote_check
    check ("quote" ~ '^[A-Z]{3}$'),
  -- The date the rate holds from: the period end for average and closing rates.
  "as_of" date not null,
  "rate_type"  text        not null constraint bsb_accounting_consolidation_rates_rate_type_check
    check ("rate_type" in ('average', 'closing', 'historical')),
  -- One unit of base costs rate units of quote.
  "rate" numeric not null constraint bsb_accounting_consolidation_rates_rate_check
    check ("rate" > 0),
  "created_at" timestamptz not null default now(),
  primary key ("tenant_id", "base", "quote", "rate_type", "as_of"),
  constraint bsb_accounting_consolidation_rates_check check ("base" <> "quote")
);

alter table "better_supabase"."accounting_consolidation_rates"
  enable row level security;

revoke all on "better_supabase"."accounting_consolidation_rates" from public, anon, authenticated;

grant select on "better_supabase"."accounting_consolidation_rates" to authenticated;

grant all on "better_supabase"."accounting_consolidation_rates" to service_role;

create policy bsb_accounting_consolidation_rates_read
  on "better_supabase"."accounting_consolidation_rates"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_consolidation_groups" (
  "id"         uuid        primary key default gen_random_uuid(),
  "tenant_id"  uuid        not null,
  "code"       text        not null constraint bsb_accounting_consolidation_groups_code_check
    check ("code" ~ '^[a-z0-9][a-z0-9_-]{0,62}$'),
  "name"       text        not null constraint bsb_accounting_consolidation_groups_name_check
    check (length("name") >= 1 and length("name") <= 200),
  "created_at" timestamptz not null default now(),
  unique ("tenant_id", "code")
);

alter table "better_supabase"."accounting_consolidation_groups"
  enable row level security;

revoke all on "better_supabase"."accounting_consolidation_groups" from public, anon, authenticated;

grant select on "better_supabase"."accounting_consolidation_groups" to authenticated;

grant all on "better_supabase"."accounting_consolidation_groups" to service_role;

create policy bsb_accounting_consolidation_groups_read
  on "better_supabase"."accounting_consolidation_groups"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

create table "better_supabase"."accounting_consolidation_members" (
  "tenant_id"   uuid not null,
  "group_id"    uuid not null references "better_supabase"."accounting_consolidation_groups" ("id")
    on delete cascade,
  "entity_code" text not null,
  primary key ("group_id", "entity_code")
);

create index "accounting_consolidation_members_tenant_idx"
  on "better_supabase"."accounting_consolidation_members" ("tenant_id", "entity_code");

alter table "better_supabase"."accounting_consolidation_members"
  enable row level security;

revoke all on "better_supabase"."accounting_consolidation_members" from public, anon, authenticated;

grant select on "better_supabase"."accounting_consolidation_members" to authenticated;

grant all on "better_supabase"."accounting_consolidation_members" to service_role;

create policy bsb_accounting_consolidation_members_read
  on "better_supabase"."accounting_consolidation_members"
  for select
  to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))));

-- Sets how the organization consolidates: the presentation currency, the
-- equity account that takes the translation difference and the rate type per
-- account type (average, closing or historical; default: income and expenses
-- at average, assets and liabilities at closing, equity at historical). Adds
-- the entity and affiliate dimensions. Needs accounting.manage.
create or replace function "better_supabase"."setup_accounting_consolidation" (
  tenant                 uuid,
  presentation_currency  text,
  translation_account_id uuid  default null,
  rate_types             jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_currency text := upper(trim(setup_accounting_consolidation.presentation_currency));
  v_types jsonb := '{"asset":"closing","liability":"closing","equity":"historical","income":"average","expense":"average"}'::jsonb || coalesce(setup_accounting_consolidation.rate_types, '{}'::jsonb);
  v_item record;
  v_row "better_supabase"."accounting_consolidation_settings"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', setup_accounting_consolidation.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage consolidation' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."accounting_settings" z where z."tenant_id" = setup_accounting_consolidation.tenant) then
    raise exception 'accounting isn''t set up for this organization' using errcode = 'P0002', hint = 'ACCOUNTING_SETTINGS_NOT_FOUND';
  end if;
  if coalesce(v_currency, '') !~ '^[A-Z]{3}$' then
    raise exception 'the presentation currency is an ISO 4217 code such as EUR' using errcode = '22023', hint = 'ACCOUNTING_CONSOLIDATION_INVALID';
  end if;
  if jsonb_typeof(v_types) <> 'object' then
    raise exception 'rate types is an object of account types to average, closing or historical' using errcode = '22023', hint = 'ACCOUNTING_CONSOLIDATION_INVALID';
  end if;
  for v_item in select q.key, q.value from jsonb_each(v_types) q loop
    if v_item.key not in ('asset', 'liability', 'equity', 'income', 'expense') or (v_item.value #>> '{}') not in ('average', 'closing', 'historical') then
      raise exception 'rate types maps asset, liability, equity, income and expense to average, closing or historical' using errcode = '22023', hint = 'ACCOUNTING_CONSOLIDATION_INVALID';
    end if;
  end loop;
  if setup_accounting_consolidation.translation_account_id is not null and not exists (
    select 1 from "better_supabase"."accounting_accounts" z where z."id" = setup_accounting_consolidation.translation_account_id
      and z."tenant_id" = setup_accounting_consolidation.tenant and z."type" = 'equity'
  ) then
    raise exception 'the translation account is an equity account of this organization' using errcode = '22023', hint = 'ACCOUNTING_CONSOLIDATION_INVALID';
  end if;
  insert into "better_supabase"."accounting_consolidation_settings" ("tenant_id", "presentation_currency", "translation_account_id", "rate_types")
  values (setup_accounting_consolidation.tenant, v_currency, setup_accounting_consolidation.translation_account_id, v_types)
  on conflict ("tenant_id") do update set "presentation_currency" = excluded."presentation_currency",
    "translation_account_id" = excluded."translation_account_id", "rate_types" = excluded."rate_types", "updated_at" = now()
  returning * into v_row;
  insert into "better_supabase"."accounting_dimensions" ("tenant_id", "key", "name")
  values (v_row."tenant_id", 'entity', 'Entity'), (v_row."tenant_id", 'affiliate', 'Affiliate entity')
  on conflict ("tenant_id", "key") do nothing;
  return jsonb_build_object('organizationId', v_row."tenant_id", 'presentationCurrency', v_row."presentation_currency", 'translationAccountId', v_row."translation_account_id", 'rateTypes', v_row."rate_types", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."setup_accounting_consolidation"(uuid, text, uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."setup_accounting_consolidation"(uuid, text, uuid, jsonb)
  to authenticated, service_role;

-- The consolidation settings, or null before setup_accounting_consolidation.
create or replace function "better_supabase"."get_accounting_consolidation" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."accounting_consolidation_settings"%rowtype;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', get_accounting_consolidation.tenant, 'accounting.read'), false)) then
    raise exception 'not allowed to read accounting' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."accounting_consolidation_settings" z where z."tenant_id" = get_accounting_consolidation.tenant;
  if not found then
    return null;
  end if;
  return jsonb_build_object('organizationId', v_row."tenant_id", 'presentationCurrency', v_row."presentation_currency", 'translationAccountId', v_row."translation_account_id", 'rateTypes', v_row."rate_types", 'updatedAt', v_row."updated_at");
end;
$$;

revoke execute on function "better_supabase"."get_accounting_consolidation"(uuid) from public, anon;

grant execute
  on function "better_supabase"."get_accounting_consolidation"(uuid)
  to authenticated, service_role;

-- Adds or changes an entity and makes its code a value of the entity and
-- affiliate dimensions. The currency is the one the entity keeps its books in;
-- an entity outside the functional currency books in it. Needs
-- accounting.manage and setup_accounting_consolidation.
create or replace function "better_supabase"."upsert_accounting_entity" (
  tenant          uuid,
  code            text,
  name            text,
  currency        text,
  legal_entity_id uuid default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_entities"%rowtype;
  v_currency text := upper(trim(upsert_accounting_entity.currency));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_entity.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage entities' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."accounting_consolidation_settings" z where z."tenant_id" = upsert_accounting_entity.tenant) then
    raise exception 'set up consolidation first' using errcode = 'P0002', hint = 'ACCOUNTING_CONSOLIDATION_NOT_FOUND';
  end if;
  if coalesce(upsert_accounting_entity.code, '') !~ '^[A-Za-z0-9][A-Za-z0-9_.-]{0,99}$' or length(coalesce(trim(upsert_accounting_entity.name), '')) not between 1 and 200
    or coalesce(v_currency, '') !~ '^[A-Z]{3}$' then
    raise exception 'an entity needs a code, a name and an ISO 4217 currency' using errcode = '22023', hint = 'ACCOUNTING_CONSOLIDATION_INVALID';
  end if;
  insert into "better_supabase"."accounting_entities" ("tenant_id", "code", "name", "currency", "legal_entity_id")
  values (upsert_accounting_entity.tenant, upsert_accounting_entity.code, trim(upsert_accounting_entity.name), v_currency, upsert_accounting_entity.legal_entity_id)
  on conflict ("tenant_id", "code") do update set "name" = excluded."name", "currency" = excluded."currency", "legal_entity_id" = excluded."legal_entity_id"
  returning * into v_row;
  insert into "better_supabase"."accounting_dimension_values" ("tenant_id", "dimension_id", "code", "name")
  select v_row."tenant_id", z."id", v_row."code", v_row."name"
  from "better_supabase"."accounting_dimensions" z where z."tenant_id" = v_row."tenant_id" and z."key" in ('entity', 'affiliate')
  on conflict ("dimension_id", "code") do update set "name" = excluded."name", "archived_at" = null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name", 'currency', v_row."currency", 'legalEntityId', v_row."legal_entity_id", 'createdAt', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."upsert_accounting_entity"(uuid, text, text, text, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."upsert_accounting_entity"(uuid, text, text, text, uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_entities" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_accounting_entities.tenant, 'accounting.read'), false)) then
    raise exception 'not allowed to read accounting' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', z."id", 'organizationId', z."tenant_id", 'code', z."code", 'name', z."name", 'currency', z."currency", 'legalEntityId', z."legal_entity_id", 'createdAt', z."created_at") order by z."code"), '[]'::jsonb)
    from "better_supabase"."accounting_entities" z where z."tenant_id" = list_accounting_entities.tenant);
end;
$$;

revoke execute on function "better_supabase"."list_accounting_entities"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_accounting_entities"(uuid)
  to authenticated, service_role;

-- Sets the accounts an entity books what it is owed by (due from) and what it
-- owes (due to) another entity on. counterparty null is the entity's default
-- for every counterparty; a row for a pair wins. Needs accounting.manage.
create or replace function "better_supabase"."set_accounting_interentity_accounts" (
  tenant              uuid,
  entity              text,
  counterparty        text,
  due_from_account_id uuid,
  due_to_account_id   uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_interentity_accounts"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_accounting_interentity_accounts.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage inter-entity accounts' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  if not exists (select 1 from "better_supabase"."accounting_entities" z where z."tenant_id" = set_accounting_interentity_accounts.tenant and z."code" = set_accounting_interentity_accounts.entity)
    or (set_accounting_interentity_accounts.counterparty is not null and not exists (
      select 1 from "better_supabase"."accounting_entities" z where z."tenant_id" = set_accounting_interentity_accounts.tenant and z."code" = set_accounting_interentity_accounts.counterparty)) then
    raise exception 'entity not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTITY_NOT_FOUND';
  end if;
  if (select count(*) from "better_supabase"."accounting_accounts" z where z."tenant_id" = set_accounting_interentity_accounts.tenant
    and z."id" in (set_accounting_interentity_accounts.due_from_account_id, set_accounting_interentity_accounts.due_to_account_id)
    and z."archived_at" is null) <> (case when set_accounting_interentity_accounts.due_from_account_id = set_accounting_interentity_accounts.due_to_account_id then 1 else 2 end) then
    raise exception 'an inter-entity account doesn''t exist here or is archived' using errcode = 'P0002', hint = 'ACCOUNTING_ACCOUNT_NOT_FOUND';
  end if;
  update "better_supabase"."accounting_interentity_accounts" z set "due_from_account_id" = set_accounting_interentity_accounts.due_from_account_id,
    "due_to_account_id" = set_accounting_interentity_accounts.due_to_account_id, "updated_at" = now()
  where z."tenant_id" = set_accounting_interentity_accounts.tenant and z."entity_code" = set_accounting_interentity_accounts.entity
    and z."counterparty_code" is not distinct from set_accounting_interentity_accounts.counterparty
  returning * into v_row;
  if not found then
    insert into "better_supabase"."accounting_interentity_accounts" ("tenant_id", "entity_code", "counterparty_code", "due_from_account_id", "due_to_account_id")
    values (set_accounting_interentity_accounts.tenant, set_accounting_interentity_accounts.entity, set_accounting_interentity_accounts.counterparty,
      set_accounting_interentity_accounts.due_from_account_id, set_accounting_interentity_accounts.due_to_account_id)
    returning * into v_row;
  end if;
  return jsonb_build_object('organizationId', v_row."tenant_id", 'entity', v_row."entity_code", 'counterparty', v_row."counterparty_code",
    'dueFromAccountId', v_row."due_from_account_id", 'dueToAccountId', v_row."due_to_account_id");
end;
$$;

revoke execute
  on function "better_supabase"."set_accounting_interentity_accounts"(uuid, text, text, uuid, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."set_accounting_interentity_accounts"(uuid, text, text, uuid, uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_interentity_accounts" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_accounting_interentity_accounts.tenant, 'accounting.read'), false)) then
    raise exception 'not allowed to read accounting' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('organizationId', z."tenant_id", 'entity', z."entity_code", 'counterparty', z."counterparty_code",
      'dueFromAccountId', z."due_from_account_id", 'dueToAccountId', z."due_to_account_id") order by z."entity_code", z."counterparty_code" nulls first), '[]'::jsonb)
    from "better_supabase"."accounting_interentity_accounts" z where z."tenant_id" = list_accounting_interentity_accounts.tenant);
end;
$$;

revoke execute
  on function "better_supabase"."list_accounting_interentity_accounts"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_interentity_accounts"(uuid)
  to authenticated, service_role;

-- Books an intercompany charge in one transaction: an entry for from_entity
-- (debit its due-from account for to_entity, credit from_account, such as
-- intercompany revenue) and the mirror entry for to_entity (debit to_account,
-- such as intercompany expense, credit its due-to account for from_entity).
-- Every line carries the entity and affiliate dimensions, both entries post,
-- and a link row ties them together. The amount is in minor units of
-- currency, which an entity outside the functional currency must use. Needs
-- accounting.post and accounting.write.
-- @bsb-human-only
create or replace function "better_supabase"."post_interentity" (
  tenant          uuid,
  journal_id      uuid,
  entry_date      date,
  from_entity     text,
  to_entity       text,
  amount          bigint,
  currency        text,
  from_account_id uuid,
  to_account_id   uuid,
  memo            text   default null,
  reference       text   default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_from "better_supabase"."accounting_entities"%rowtype;
  v_to "better_supabase"."accounting_entities"%rowtype;
  v_functional text;
  v_currency text := upper(trim(post_interentity.currency));
  v_link uuid := gen_random_uuid();
  v_due_from uuid;
  v_due_to uuid;
  v_first "better_supabase"."accounting_entries"%rowtype;
  v_second "better_supabase"."accounting_entries"%rowtype;
  v_row "better_supabase"."accounting_interentity_links"%rowtype;
  v_signed bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', post_interentity.tenant, 'accounting.post'), false)) then
    raise exception 'not allowed to post accounting entries' using errcode = '42501', hint = 'ACCOUNTING_INTERENTITY_FORBIDDEN';
  end if;
  select z."functional_currency" into v_functional from "better_supabase"."accounting_settings" z where z."tenant_id" = post_interentity.tenant;
  if v_functional is null then
    raise exception 'accounting isn''t set up for this organization' using errcode = 'P0002', hint = 'ACCOUNTING_SETTINGS_NOT_FOUND';
  end if;
  select * into v_from from "better_supabase"."accounting_entities" z where z."tenant_id" = post_interentity.tenant and z."code" = post_interentity.from_entity;
  select * into v_to from "better_supabase"."accounting_entities" z where z."tenant_id" = post_interentity.tenant and z."code" = post_interentity.to_entity;
  if v_from."id" is null or v_to."id" is null then
    raise exception 'entity not found' using errcode = 'P0002', hint = 'ACCOUNTING_ENTITY_NOT_FOUND';
  end if;
  if v_from."id" = v_to."id" or post_interentity.amount is null or post_interentity.amount <= 0 or coalesce(v_currency, '') !~ '^[A-Z]{3}$' then
    raise exception 'an intercompany charge is between two entities, with an amount above zero and an ISO 4217 currency' using errcode = '22023', hint = 'ACCOUNTING_INTERENTITY_INVALID';
  end if;
  if (v_from."currency" <> v_functional and v_from."currency" <> v_currency) or (v_to."currency" <> v_functional and v_to."currency" <> v_currency) then
    raise exception 'an entity outside the functional currency books in its own currency' using errcode = '22023', hint = 'ACCOUNTING_INTERENTITY_INVALID';
  end if;
  v_due_from := (select z."due_from_account_id" from "better_supabase"."accounting_interentity_accounts" z where z."tenant_id" = post_interentity.tenant and z."entity_code" = post_interentity.from_entity
      and (z."counterparty_code" = post_interentity.to_entity or z."counterparty_code" is null)
      order by (z."counterparty_code" is null) limit 1);
  v_due_to := (select z."due_to_account_id" from "better_supabase"."accounting_interentity_accounts" z where z."tenant_id" = post_interentity.tenant and z."entity_code" = post_interentity.to_entity
      and (z."counterparty_code" = post_interentity.from_entity or z."counterparty_code" is null)
      order by (z."counterparty_code" is null) limit 1);
  if v_due_from is null or v_due_to is null then
    raise exception 'set the inter-entity accounts of both entities first' using errcode = 'P0002', hint = 'ACCOUNTING_INTERENTITY_NOT_FOUND';
  end if;
  v_signed := case when v_currency = v_functional then 0 else post_interentity.amount end;
  v_first := "better_supabase"."accounting_interentity_entry"(post_interentity.tenant, post_interentity.journal_id, post_interentity.entry_date, v_link, v_from."code", v_to."code",
    v_due_from, post_interentity.from_account_id, true, post_interentity.amount, v_currency, post_interentity.memo, post_interentity.reference);
  v_second := "better_supabase"."accounting_interentity_entry"(post_interentity.tenant, post_interentity.journal_id, post_interentity.entry_date, v_link, v_to."code", v_from."code",
    post_interentity.to_account_id, v_due_to, false, post_interentity.amount, v_currency, post_interentity.memo, post_interentity.reference);
  insert into "better_supabase"."accounting_interentity_links" ("id", "tenant_id", "from_entity", "to_entity", "from_entry_id", "to_entry_id", "amount", "currency", "created_by")
  values (v_link, post_interentity.tenant, v_from."code", v_to."code", v_first."id", v_second."id", post_interentity.amount, v_currency, auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event('accounting_interentity.posted', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'fromEntity', v_row."from_entity", 'toEntity', v_row."to_entity", 'fromEntryId', v_row."from_entry_id", 'toEntryId', v_row."to_entry_id", 'amount', v_row."amount"::text, 'currency', v_row."currency"), 'accounting-interentities/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/accounting');
  perform better_supabase.audit_event(
    event_type => 'accounting_interentity.posted',
    category => 'data',
    target_type => 'accounting_interentity',
    record_id => v_row."id"::text,
    target_label => v_row."from_entity" || ' to ' || v_row."to_entity",
    summary => 'posted an intercompany charge',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'fromEntity', v_row."from_entity", 'toEntity', v_row."to_entity", 'fromEntryId', v_row."from_entry_id", 'toEntryId', v_row."to_entry_id", 'amount', v_row."amount"::text, 'currency', v_row."currency")
  );
  return jsonb_build_object('linkId', v_row."id", 'fromEntryId', v_first."id", 'toEntryId', v_second."id",
    'fromEntity', v_row."from_entity", 'toEntity', v_row."to_entity", 'amount', v_row."amount"::text, 'currency', v_row."currency");
end;
$$;

revoke execute
  on function
    "better_supabase"."post_interentity"(uuid, uuid, date, text, text, bigint, text, uuid, uuid,
    text, text)
  from public, anon;

grant execute
  on function
    "better_supabase"."post_interentity"(uuid, uuid, date, text, text, bigint, text, uuid, uuid,
    text, text)
  to authenticated, service_role;

-- One side of an intercompany charge: a draft entry for entity, with the
-- counterparty as affiliate, posted at once. The debit side comes first when
-- debit_first. Called by post_interentity.
create or replace function "better_supabase"."accounting_interentity_entry" (
  tenant            uuid,
  journal_id        uuid,
  entry_date        date,
  link_id           uuid,
  entity            text,
  affiliate         text,
  debit_account_id  uuid,
  credit_account_id uuid,
  due_first         boolean,
  amount            bigint,
  currency          text,
  memo              text,
  reference         text
)
  returns "better_supabase"."accounting_entries"
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_functional text;
  v_dims jsonb := jsonb_build_object('entity', accounting_interentity_entry.entity, 'affiliate', accounting_interentity_entry.affiliate);
  v_lines jsonb;
  v_draft jsonb;
  v_row "better_supabase"."accounting_entries"%rowtype;
begin
  select z."functional_currency" into v_functional from "better_supabase"."accounting_settings" z where z."tenant_id" = accounting_interentity_entry.tenant;
  v_lines := jsonb_build_array(
    jsonb_build_object('accountId', accounting_interentity_entry.debit_account_id, 'currency', accounting_interentity_entry.currency,
      'amountCurrency', accounting_interentity_entry.amount, 'dimensions', v_dims,
      'description', accounting_interentity_entry.memo)
      || case when accounting_interentity_entry.currency = v_functional then jsonb_build_object('debit', accounting_interentity_entry.amount) else '{}'::jsonb end,
    jsonb_build_object('accountId', accounting_interentity_entry.credit_account_id, 'currency', accounting_interentity_entry.currency,
      'amountCurrency', -accounting_interentity_entry.amount, 'dimensions', v_dims,
      'description', accounting_interentity_entry.memo)
      || case when accounting_interentity_entry.currency = v_functional then jsonb_build_object('credit', accounting_interentity_entry.amount) else '{}'::jsonb end);
  v_draft := "better_supabase"."upsert_accounting_entry"(accounting_interentity_entry.journal_id, accounting_interentity_entry.entry_date, v_lines,
    accounting_interentity_entry.memo, accounting_interentity_entry.reference, 'interentity',
    accounting_interentity_entry.link_id::text || ':' || accounting_interentity_entry.entity);
  v_row := "better_supabase"."accounting_post"((v_draft ->> 'id')::uuid);
  return v_row;
end;
$$;

revoke execute
  on function
    "better_supabase"."accounting_interentity_entry"(uuid, uuid, date, uuid, text, text, uuid, uuid,
    boolean, bigint, text, text, text)
  from public, anon, authenticated;

-- The intercompany charges, newest first; entity narrows to those it sent or
-- received.
create or replace function "better_supabase"."list_accounting_interentity_links" (
  tenant uuid,
  entity text default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_accounting_interentity_links.tenant, 'accounting.read'), false)) then
    raise exception 'not allowed to read accounting' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('organizationId', z."tenant_id", 'id', z."id", 'fromEntity', z."from_entity", 'toEntity', z."to_entity", 'fromEntryId', z."from_entry_id", 'toEntryId', z."to_entry_id", 'amount', z."amount"::text, 'currency', z."currency") || jsonb_build_object('createdAt', z."created_at") order by z."created_at" desc, z."id"), '[]'::jsonb)
    from "better_supabase"."accounting_interentity_links" z where z."tenant_id" = list_accounting_interentity_links.tenant
      and (list_accounting_interentity_links.entity is null or list_accounting_interentity_links.entity in (z."from_entity", z."to_entity")));
end;
$$;

revoke execute
  on function "better_supabase"."list_accounting_interentity_links"(uuid, text)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_interentity_links"(uuid, text)
  to authenticated, service_role;

-- Stores a consolidation rate: one unit of base costs rate units of quote on
-- the date, as an average, closing or historical rate. A rate stored again for
-- the same pair, type and date is replaced. Needs accounting.manage.
create or replace function "better_supabase"."set_accounting_consolidation_rate" (
  tenant    uuid,
  base      text,
  quote     text,
  as_of     date,
  rate_type text,
  rate      numeric
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_base text := upper(trim(set_accounting_consolidation_rate.base));
  v_quote text := upper(trim(set_accounting_consolidation_rate.quote));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_accounting_consolidation_rate.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage consolidation rates' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  if coalesce(v_base, '') !~ '^[A-Z]{3}$' or coalesce(v_quote, '') !~ '^[A-Z]{3}$' or v_base = v_quote
    or set_accounting_consolidation_rate.as_of is null or set_accounting_consolidation_rate.rate is null or set_accounting_consolidation_rate.rate <= 0
    or coalesce(set_accounting_consolidation_rate.rate_type, '') not in ('average', 'closing', 'historical') then
    raise exception 'a rate needs two different ISO 4217 codes, a date, an average, closing or historical type and a positive rate' using errcode = '22023', hint = 'ACCOUNTING_CONSOLIDATION_INVALID';
  end if;
  insert into "better_supabase"."accounting_consolidation_rates" ("tenant_id", "base", "quote", "as_of", "rate_type", "rate")
  values (set_accounting_consolidation_rate.tenant, v_base, v_quote, set_accounting_consolidation_rate.as_of, set_accounting_consolidation_rate.rate_type, set_accounting_consolidation_rate.rate)
  on conflict ("tenant_id", "base", "quote", "rate_type", "as_of") do update set "rate" = excluded."rate";
  return jsonb_build_object('organizationId', set_accounting_consolidation_rate.tenant, 'base', v_base, 'quote', v_quote,
    'asOf', set_accounting_consolidation_rate.as_of, 'rateType', set_accounting_consolidation_rate.rate_type, 'rate', set_accounting_consolidation_rate.rate::text);
end;
$$;

revoke execute
  on function
    "better_supabase"."set_accounting_consolidation_rate"(uuid, text, text, date, text, numeric)
  from public, anon;

grant execute
  on function
    "better_supabase"."set_accounting_consolidation_rate"(uuid, text, text, date, text, numeric)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_consolidation_rates" (
  tenant uuid,
  since  date default null,
  until  date default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_accounting_consolidation_rates.tenant, 'accounting.read'), false)) then
    raise exception 'not allowed to read accounting' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('organizationId', z."tenant_id", 'base', z."base", 'quote', z."quote",
      'asOf', z."as_of", 'rateType', z."rate_type", 'rate', z."rate"::text)
      order by z."as_of" desc, z."base", z."quote", z."rate_type"), '[]'::jsonb)
    from "better_supabase"."accounting_consolidation_rates" z where z."tenant_id" = list_accounting_consolidation_rates.tenant
      and (list_accounting_consolidation_rates.since is null or z."as_of" >= list_accounting_consolidation_rates.since)
      and (list_accounting_consolidation_rates.until is null or z."as_of" <= list_accounting_consolidation_rates.until));
end;
$$;

revoke execute
  on function "better_supabase"."list_accounting_consolidation_rates"(uuid, date, date)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_consolidation_rates"(uuid, date, date)
  to authenticated, service_role;

-- Saves a consolidation group: the entities whose books consolidate together,
-- as an array of entity codes that replaces the members. Needs accounting.manage.
create or replace function "better_supabase"."upsert_accounting_consolidation_group" (
  tenant  uuid,
  code    text,
  name    text,
  members jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."accounting_consolidation_groups"%rowtype;
  v_member text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', upsert_accounting_consolidation_group.tenant, 'accounting.manage'), false)) then
    raise exception 'not allowed to manage consolidation groups' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  if coalesce(upsert_accounting_consolidation_group.code, '') !~ '^[a-z0-9][a-z0-9_-]{0,62}$' or length(coalesce(trim(upsert_accounting_consolidation_group.name), '')) not between 1 and 200
    or jsonb_typeof(upsert_accounting_consolidation_group.members) is distinct from 'array' then
    raise exception 'a group needs a lower-case code, a name and an array of entity codes' using errcode = '22023', hint = 'ACCOUNTING_CONSOLIDATION_INVALID';
  end if;
  for v_member in select q.value #>> '{}' from jsonb_array_elements(upsert_accounting_consolidation_group.members) q loop
    if not exists (select 1 from "better_supabase"."accounting_entities" z where z."tenant_id" = upsert_accounting_consolidation_group.tenant and z."code" = v_member) then
      raise exception 'a member isn''t an entity of this organization' using errcode = 'P0002', hint = 'ACCOUNTING_ENTITY_NOT_FOUND';
    end if;
  end loop;
  insert into "better_supabase"."accounting_consolidation_groups" ("tenant_id", "code", "name")
  values (upsert_accounting_consolidation_group.tenant, upsert_accounting_consolidation_group.code, trim(upsert_accounting_consolidation_group.name))
  on conflict ("tenant_id", "code") do update set "name" = excluded."name"
  returning * into v_row;
  delete from "better_supabase"."accounting_consolidation_members" z where z."group_id" = v_row."id";
  insert into "better_supabase"."accounting_consolidation_members" ("tenant_id", "group_id", "entity_code")
  select v_row."tenant_id", v_row."id", q.value #>> '{}' from jsonb_array_elements(upsert_accounting_consolidation_group.members) q
  on conflict do nothing;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'code', v_row."code", 'name', v_row."name",
    'members', (select coalesce(jsonb_agg(z."entity_code" order by z."entity_code"), '[]'::jsonb) from "better_supabase"."accounting_consolidation_members" z where z."group_id" = v_row."id"));
end;
$$;

revoke execute
  on function "better_supabase"."upsert_accounting_consolidation_group"(uuid, text, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."upsert_accounting_consolidation_group"(uuid, text, text, jsonb)
  to authenticated, service_role;

create or replace function "better_supabase"."list_accounting_consolidation_groups" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_accounting_consolidation_groups.tenant, 'accounting.read'), false)) then
    raise exception 'not allowed to read accounting' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', z."id", 'organizationId', z."tenant_id", 'code', z."code", 'name', z."name",
      'members', (select coalesce(jsonb_agg(q."entity_code" order by q."entity_code"), '[]'::jsonb) from "better_supabase"."accounting_consolidation_members" q where q."group_id" = z."id")) order by z."code"), '[]'::jsonb)
    from "better_supabase"."accounting_consolidation_groups" z where z."tenant_id" = list_accounting_consolidation_groups.tenant);
end;
$$;

revoke execute
  on function "better_supabase"."list_accounting_consolidation_groups"(uuid)
  from public, anon;

grant execute
  on function "better_supabase"."list_accounting_consolidation_groups"(uuid)
  to authenticated, service_role;

-- The consolidated report of a group (every entity when group_code is null)
-- for the period since through until, with the balance sheet accounts as of
-- until. Each entity's balances are taken in its own currency (the functional
-- amounts for an entity in the functional currency, the line amounts in the
-- entity's currency otherwise) and translated to the presentation currency at
-- the average, closing or historical rate of the account's type, the latest
-- rate of that type on or before until. The lines that carry an affiliate
-- dimension are intercompany and are removed. The translation difference is
-- the amount that restates each entity's balanced books at those rates: the
-- difference between the average and the closing rate on what an entity
-- earned. It posts nothing. Needs accounting.consolidate.
create or replace function "better_supabase"."consolidate_accounting" (
  tenant     uuid,
  group_code text default null,
  since      date default null,
  until      date default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_settings "better_supabase"."accounting_consolidation_settings"%rowtype;
  v_functional text;
  v_until date := coalesce(consolidate_accounting.until, current_date);
  v_group uuid;
  v_result jsonb;
  v_missing jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', consolidate_accounting.tenant, 'accounting.consolidate'), false)) then
    raise exception 'not allowed to consolidate accounting' using errcode = '42501', hint = 'ACCOUNTING_CONSOLIDATION_FORBIDDEN';
  end if;
  select * into v_settings from "better_supabase"."accounting_consolidation_settings" z where z."tenant_id" = consolidate_accounting.tenant;
  select z."functional_currency" into v_functional from "better_supabase"."accounting_settings" z where z."tenant_id" = consolidate_accounting.tenant;
  if v_settings."tenant_id" is null or v_functional is null then
    raise exception 'set up consolidation first' using errcode = 'P0002', hint = 'ACCOUNTING_CONSOLIDATION_NOT_FOUND';
  end if;
  if consolidate_accounting.group_code is not null then
    select z."id" into v_group from "better_supabase"."accounting_consolidation_groups" z where z."tenant_id" = consolidate_accounting.tenant and z."code" = consolidate_accounting.group_code;
    if v_group is null then
      raise exception 'consolidation group not found' using errcode = 'P0002', hint = 'ACCOUNTING_CONSOLIDATION_NOT_FOUND';
    end if;
  end if;
  with scope as (
    select en."code" as entity, en."currency" as ecur
    from "better_supabase"."accounting_entities" en
    where en."tenant_id" = consolidate_accounting.tenant
      and (v_group is null or exists (select 1 from "better_supabase"."accounting_consolidation_members" mm where mm."group_id" = v_group and mm."entity_code" = en."code"))
  ),
  raw as (
    select sc.entity, sc.ecur, ln."account_id" as account_id, nullif(ln."dimensions" ->> 'affiliate', '') as affiliate,
      ac."type" as type, ac."code" as code, ac."name" as name,
      case when sc.ecur = v_functional then ln."debit" - ln."credit"
        when ln."currency" = sc.ecur then ln."amount_currency" else null end as local_amount
    from "better_supabase"."accounting_entry_lines" ln
    join "better_supabase"."accounting_entries" en2 on en2."id" = ln."entry_id"
    join "better_supabase"."accounting_accounts" ac on ac."id" = ln."account_id"
    join scope sc on sc.entity = ln."dimensions" ->> 'entity'
    where ln."tenant_id" = consolidate_accounting.tenant and en2."status" in ('posted', 'reversed')
      and en2."entry_date" <= v_until
      and (ac."type" not in ('income', 'expense') or consolidate_accounting.since is null or en2."entry_date" >= consolidate_accounting.since)
  ),
  agg as (
    select r.entity, r.ecur, r.account_id, r.affiliate, r.type, r.code, r.name, sum(r.local_amount)::bigint as local
    from raw r where r.local_amount is not null
    group by r.entity, r.ecur, r.account_id, r.affiliate, r.type, r.code, r.name
  ),
  priced as (
    select q.*, v_settings."rate_types" ->> q.type as rate_type,
      case when q.ecur = v_settings."presentation_currency" then 1::numeric else (
        select z."rate" from "better_supabase"."accounting_consolidation_rates" z
        where z."tenant_id" = consolidate_accounting.tenant and z."base" = q.ecur and z."quote" = v_settings."presentation_currency"
          and z."rate_type" = v_settings."rate_types" ->> q.type and z."as_of" <= v_until
        order by z."as_of" desc limit 1) end as rate
    from agg q
  ),
  translated as (
    select p.*, case when p.rate is null then null else round(p.local * p.rate)::bigint end as translated
    from priced p
  ),
  totals as (
    select coalesce(sum(t.translated), 0) as everything,
      coalesce(sum(t.translated) filter (where t.affiliate is not null), 0) as intercompany,
      coalesce(sum(t.translated) filter (where t.affiliate is null), 0) as remaining
    from translated t
  )
  select jsonb_build_object(
    'groupCode', consolidate_accounting.group_code,
    'presentationCurrency', v_settings."presentation_currency",
    'since', consolidate_accounting.since,
    'until', v_until,
    'missingRates', coalesce((select jsonb_agg(distinct jsonb_build_object('base', t.ecur, 'quote', v_settings."presentation_currency", 'rateType', t.rate_type)) from translated t where t.rate is null), '[]'::jsonb),
    'skippedLines', (select count(*) from raw where local_amount is null),
    'lines', coalesce((select jsonb_agg(jsonb_build_object('entity', t.entity, 'currency', t.ecur, 'accountId', t.account_id, 'code', t.code, 'name', t.name,
        'type', t.type, 'affiliate', t.affiliate, 'rateType', t.rate_type, 'rate', t.rate::text, 'local', t.local::text, 'translated', t.translated::text)
        order by t.entity, t.code, t.affiliate nulls first) from translated t where t.rate is not null), '[]'::jsonb),
    'eliminated', coalesce((select jsonb_agg(jsonb_build_object('entity', t.entity, 'affiliate', t.affiliate, 'accountId', t.account_id, 'code', t.code, 'name', t.name,
        'type', t.type, 'translated', t.translated::text) order by t.code, t.entity, t.affiliate) from translated t where t.rate is not null and t.affiliate is not null), '[]'::jsonb),
    'pairs', coalesce((select jsonb_agg(jsonb_build_object('entities', jsonb_build_array(p.a, p.b), 'residual', p.net::text) order by p.a, p.b)
      from (select least(t.entity, t.affiliate) as a, greatest(t.entity, t.affiliate) as b, sum(t.translated) as net
        from translated t where t.rate is not null and t.affiliate is not null group by 1, 2) p), '[]'::jsonb),
    'consolidated', coalesce((select jsonb_agg(jsonb_build_object('accountId', c.account_id, 'code', c.code, 'name', c.name, 'type', c.type, 'amount', c.amount::text) order by c.code)
      from (select t.account_id, t.code, t.name, t.type, sum(t.translated) as amount from translated t
        where t.rate is not null and t.affiliate is null group by t.account_id, t.code, t.name, t.type having sum(t.translated) <> 0) c), '[]'::jsonb),
    'translationDifference', jsonb_build_object(
      'accountId', v_settings."translation_account_id",
      'amount', (-(select everything from totals))::text,
      'entities', coalesce((select jsonb_agg(jsonb_build_object('entity', e2.entity, 'amount', (-e2.sum)::text) order by e2.entity)
        from (select t.entity, sum(t.translated) as sum from translated t where t.rate is not null group by t.entity having sum(t.translated) <> 0) e2), '[]'::jsonb)),
    'eliminationResidual', (select intercompany from totals)::text,
    'translationAccountAmount', (-(select remaining from totals))::text
  ) into v_result;
  v_missing := v_result -> 'missingRates';
  if jsonb_array_length(v_missing) > 0 then
    raise exception 'a consolidation rate is missing; see the base, quote and type of the missing rates' using errcode = 'P0002', hint = 'ACCOUNTING_CONSOLIDATION_RATE_NOT_FOUND';
  end if;
  return v_result;
end;
$$;

revoke execute
  on function "better_supabase"."consolidate_accounting"(uuid, text, date, date)
  from public, anon;

grant execute
  on function "better_supabase"."consolidate_accounting"(uuid, text, date, date)
  to authenticated, service_role;

-- A schedule defers amount (minor units of currency) over [starts_on, ends_on]:
-- one per source line, so scheduling a line twice returns the first schedule.
create table "better_supabase"."accounting_recognition_schedules" (
  "id"                uuid        primary key default gen_random_uuid(),
  "tenant_id"         uuid        not null,
  "source_type"       text        not null
    constraint bsb_accounting_recognition_schedules_source_type_check
    check (length("source_type") >= 1 and length("source_type") <= 100),
  "source_id"         text        not null
    constraint bsb_accounting_recognition_schedules_source_id_check
    check (length("source_id") >= 1 and length("source_id") <= 200),
  "line_ref"          text        not null default ''
    constraint bsb_accounting_recognition_schedules_line_ref_check
    check (length("line_ref") <= 200),
  "amount"            bigint      not null
    constraint bsb_accounting_recognition_schedules_amount_check check ("amount" > 0),
  "currency"          text        not null
    constraint bsb_accounting_recognition_schedules_currency_check
    check ("currency" ~ '^[A-Z]{3}$'),
  "starts_on"         date        not null,
  "ends_on"           date        not null,
  "deferral_entry_id" uuid,
  "created_at"        timestamptz not null default now(),
  constraint bsb_accounting_recognition_schedules_check check ("ends_on" >= "starts_on"),
  unique ("tenant_id", "source_type", "source_id", "line_ref")
);

alter table "better_supabase"."accounting_recognition_schedules"
  enable row level security;

revoke all on "better_supabase"."accounting_recognition_schedules" from anon, authenticated;

grant all on "better_supabase"."accounting_recognition_schedules" to service_role;

-- The part of a schedule earned in one month, due on the month's last day (or
-- the schedule's end). The period close posts pending rows into the books.
create table "better_supabase"."accounting_recognition_rows" (
  "id"          uuid        primary key default gen_random_uuid(),
  "schedule_id" uuid        not null
    references "better_supabase"."accounting_recognition_schedules" ("id") on delete cascade,
  "tenant_id"   uuid        not null,
  "due_on"      date        not null,
  "amount"      bigint      not null constraint bsb_accounting_recognition_rows_amount_check
    check ("amount" > 0),
  "status"      text        not null default 'pending'
    constraint bsb_accounting_recognition_rows_status_check
    check ("status" in ('pending', 'posted')),
  "entry_id"    uuid,
  "posted_at"   timestamptz
);

create index accounting_recognition_rows_tenant_idx
  on "better_supabase"."accounting_recognition_rows" ("tenant_id");

create index accounting_recognition_rows_schedule_idx
  on "better_supabase"."accounting_recognition_rows" ("schedule_id");

create index accounting_recognition_rows_due_idx
  on "better_supabase"."accounting_recognition_rows" ("tenant_id", "due_on")
  where "status" = 'pending';

alter table "better_supabase"."accounting_recognition_rows"
  enable row level security;

revoke all on "better_supabase"."accounting_recognition_rows" from anon, authenticated;

grant all on "better_supabase"."accounting_recognition_rows" to service_role;

-- The accounting_entry status moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function "better_supabase"."guard_accounting_entry_status"()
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
  v_move := (case v_from || '>' || v_to when 'draft>posted' then 'post' when 'posted>reversed' then 'reverse' end);
  -- An import may set a status the machine has no move for.
  if better_supabase.import_run() is not null then
    return null;
  end if;
  if v_move is null then
    raise exception 'the accounting entry can''t move from % to %', v_from, v_to using errcode = '22023', hint = 'STATE_TRANSITION_INVALID';
  end if;
  if current_user::text in ('anon', 'authenticated') and not coalesce(false, false) then
    raise exception 'the caller may not make that status change' using errcode = '42501', hint = 'STATE_TRANSITION_FORBIDDEN';
  end if;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."guard_accounting_entry_status"()
  from public, anon, authenticated;

create trigger "bsb_accounting_entry_status_guard"
  after update on "better_supabase"."accounting_entries"
  for each row
  when (old."status" is distinct from new."status")
  execute function "better_supabase"."guard_accounting_entry_status"();

-- Records each accounting_entry status change. An import records none.
create or replace function "better_supabase"."record_accounting_entry_status"()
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
  perform "better_supabase".emit_event('accounting_entry.status_changed', jsonb_build_object('organizationId', new."tenant_id"::text, 'subjectType', 'accounting_entry', 'subjectId', new."id"::text, 'id', new."id"::text, 'from', v_from, 'to', v_to, 'transition', (case v_from || '>' || v_to when 'draft>posted' then 'post' when 'posted>reversed' then 'reverse' end), 'reason', nullif(current_setting('better_supabase.transition_reason', true), '')), 'accounting-entries/' || new."id"::text, (new."tenant_id")::text, null, 'better-supabase/accounting');
  insert into "better_supabase"."status_history" ("tenant_id", "subject_type", "subject_id", "from_status", "to_status", "actor_id", "reason", "actor_name", "actor_email", "ip_address", "user_agent")
        values (new."tenant_id", 'accounting_entry', new."id"::text, v_from, v_to, coalesce(auth.uid(), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'id', '')::uuid), nullif(current_setting('better_supabase.transition_reason', true), ''), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'name', ''), lower(nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'email', '')), nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'ip', '')::inet, nullif(nullif(current_setting('better_supabase.transition_actor', true), '')::jsonb ->> 'userAgent', ''));
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."record_accounting_entry_status"()
  from public, anon, authenticated;

create trigger "bsb_accounting_entry_status_record"
  after update on "better_supabase"."accounting_entries"
  for each row
  when (old."status" is distinct from new."status")
  execute function "better_supabase"."record_accounting_entry_status"();

-- Seeds the rows every organization starts with for accounting. Safe to run
-- again: a row whose key exists is kept. It is not an entry point.
create or replace function "better_supabase"."seed_accounting_defaults" (
  p_tenant  uuid,
  p_variant text default null,
  p_locale  text default 'en'
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  insert into "better_supabase"."accounting_dimensions" ("tenant_id", "key", "name")
  select p_tenant, 'cost_center', 'Cost center'
  where not exists (select 1 from "better_supabase"."accounting_dimensions" x where x."tenant_id" = p_tenant and x."key" is not distinct from 'cost_center');
  insert into "better_supabase"."accounting_dimensions" ("tenant_id", "key", "name")
  select p_tenant, 'cost_object', 'Cost object'
  where not exists (select 1 from "better_supabase"."accounting_dimensions" x where x."tenant_id" = p_tenant and x."key" is not distinct from 'cost_object');
  if (p_variant is null or p_variant = 'generic') then
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1000', 'Bank', 'asset', 'bank', true, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1100', 'Cash', 'asset', 'cash', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1100');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1200', 'Accounts receivable', 'asset', 'receivable', true, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1200');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1300', 'Inventory', 'asset', 'inventory', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1300');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1350', 'Work in progress', 'asset', 'inventory', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1350');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1400', 'Tax receivable', 'asset', 'current_asset', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1400');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1500', 'Fixed assets', 'asset', 'fixed_asset', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1500');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1510', 'Accumulated depreciation', 'asset', 'fixed_asset', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1510');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1900', 'Suspense', 'asset', 'current_asset', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1900');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '2000', 'Accounts payable', 'liability', 'payable', true, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '2000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '2100', 'Tax payable', 'liability', 'tax', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '2100');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '2200', 'Deferred revenue', 'liability', 'current_liability', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '2200');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '3000', 'Share capital', 'equity', 'equity', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '3000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '3900', 'Retained earnings', 'equity', 'equity', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '3900');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '4000', 'Revenue', 'income', 'revenue', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '4000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '4900', 'Exchange gains', 'income', 'other_income', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '4900');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '4910', 'Gains on asset disposals', 'income', 'other_income', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '4910');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '5000', 'Cost of goods sold', 'expense', 'cogs', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '5000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '6000', 'Operating expenses', 'expense', 'operating_expense', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '6000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '6800', 'Depreciation', 'expense', 'operating_expense', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '6800');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '6900', 'Exchange losses', 'expense', 'other_expense', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '6900');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '6910', 'Losses on asset disposals', 'expense', 'other_expense', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '6910');
  end if;
  if (p_variant is null or p_variant = 'generic') then
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'bank', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'bank');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'receivable', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1200' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'receivable');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'inventory', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1300' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'inventory');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'work_in_progress', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1350' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'work_in_progress');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'tax_receivable', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1400' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'tax_receivable');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'fixed_asset', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1500' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'fixed_asset');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'accumulated_depreciation', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1510' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'accumulated_depreciation');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'suspense', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1900' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'suspense');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'payable', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '2000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'payable');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'tax_payable', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '2100' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'tax_payable');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'deferred_revenue', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '2200' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'deferred_revenue');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'retained_earnings', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '3900' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'retained_earnings');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'revenue', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '4000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'revenue');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'fx_gain', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '4900' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'fx_gain');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'disposal_gain', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '4910' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'disposal_gain');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'cogs', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '5000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'cogs');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'expense', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '6000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'expense');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'depreciation_expense', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '6800' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'depreciation_expense');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'fx_loss', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '6900' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'fx_loss');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'disposal_loss', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '6910' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'disposal_loss');
  end if;
  if (p_variant is null or p_variant = 'generic') then
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    select p_tenant, 'SAL', 'Sales', 'sales', null
    where not exists (select 1 from "better_supabase"."accounting_journals" x where x."tenant_id" = p_tenant and x."code" is not distinct from 'SAL');
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    select p_tenant, 'PUR', 'Purchases', 'purchase', null
    where not exists (select 1 from "better_supabase"."accounting_journals" x where x."tenant_id" = p_tenant and x."code" is not distinct from 'PUR');
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    select p_tenant, 'BNK', 'Bank', 'bank', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_journals" x where x."tenant_id" = p_tenant and x."code" is not distinct from 'BNK');
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    select p_tenant, 'CSH', 'Cash', 'cash', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1100' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_journals" x where x."tenant_id" = p_tenant and x."code" is not distinct from 'CSH');
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    select p_tenant, 'GEN', 'General', 'general', null
    where not exists (select 1 from "better_supabase"."accounting_journals" x where x."tenant_id" = p_tenant and x."code" is not distinct from 'GEN');
  end if;
  if p_variant is not distinct from 'nl-rgs' then
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '0100', 'Vaste activa', 'asset', 'fixed_asset', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '0100');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '0190', 'Cumulatieve afschrijvingen', 'asset', 'fixed_asset', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '0190');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1000', 'Kas', 'asset', 'cash', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1100', 'Bank', 'asset', 'bank', true, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1100');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1200', 'Debiteuren', 'asset', 'receivable', true, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1200');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1300', 'Voorraad', 'asset', 'inventory', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1300');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1350', 'Onderhanden werk', 'asset', 'inventory', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1350');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1400', 'Te vorderen btw', 'asset', 'current_asset', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1400');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '1900', 'Kruisposten', 'asset', 'current_asset', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '1900');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '2000', 'Eigen vermogen', 'equity', 'equity', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '2000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '2900', 'Overige reserves', 'equity', 'equity', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '2900');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '3000', 'Crediteuren', 'liability', 'payable', true, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '3000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '3100', 'Te betalen btw', 'liability', 'tax', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '3100');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '3200', 'Vooruitontvangen opbrengsten', 'liability', 'current_liability', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '3200');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '4000', 'Bedrijfskosten', 'expense', 'operating_expense', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '4000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '4800', 'Afschrijvingen', 'expense', 'operating_expense', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '4800');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '7000', 'Kostprijs van de omzet', 'expense', 'cogs', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '7000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '8000', 'Omzet', 'income', 'revenue', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '8000');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '8900', 'Koerswinsten', 'income', 'other_income', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '8900');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '8910', 'Boekwinst op verkoop van activa', 'income', 'other_income', false, 'credit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '8910');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '9900', 'Koersverliezen', 'expense', 'other_expense', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '9900');
    insert into "better_supabase"."accounting_accounts" ("tenant_id", "code", "name", "type", "subtype", "reconcilable", "normal_side")
    select p_tenant, '9910', 'Boekverlies op verkoop van activa', 'expense', 'other_expense', false, 'debit'
    where not exists (select 1 from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" is not distinct from '9910');
  end if;
  if p_variant is not distinct from 'nl-rgs' then
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'fixed_asset', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '0100' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'fixed_asset');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'accumulated_depreciation', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '0190' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'accumulated_depreciation');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'bank', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1100' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'bank');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'receivable', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1200' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'receivable');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'inventory', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1300' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'inventory');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'work_in_progress', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1350' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'work_in_progress');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'tax_receivable', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1400' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'tax_receivable');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'suspense', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1900' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'suspense');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'retained_earnings', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '2900' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'retained_earnings');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'payable', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '3000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'payable');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'tax_payable', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '3100' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'tax_payable');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'deferred_revenue', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '3200' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'deferred_revenue');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'expense', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '4000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'expense');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'depreciation_expense', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '4800' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'depreciation_expense');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'cogs', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '7000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'cogs');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'revenue', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '8000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'revenue');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'fx_gain', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '8900' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'fx_gain');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'disposal_gain', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '8910' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'disposal_gain');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'fx_loss', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '9900' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'fx_loss');
    insert into "better_supabase"."accounting_account_roles" ("tenant_id", "role", "account_id")
    select p_tenant, 'disposal_loss', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '9910' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_account_roles" x where x."tenant_id" = p_tenant and x."role" is not distinct from 'disposal_loss');
  end if;
  if p_variant is not distinct from 'nl-rgs' then
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    select p_tenant, 'VK', 'Verkoop', 'sales', null
    where not exists (select 1 from "better_supabase"."accounting_journals" x where x."tenant_id" = p_tenant and x."code" is not distinct from 'VK');
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    select p_tenant, 'IK', 'Inkoop', 'purchase', null
    where not exists (select 1 from "better_supabase"."accounting_journals" x where x."tenant_id" = p_tenant and x."code" is not distinct from 'IK');
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    select p_tenant, 'BNK', 'Bank', 'bank', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1100' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_journals" x where x."tenant_id" = p_tenant and x."code" is not distinct from 'BNK');
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    select p_tenant, 'KAS', 'Kas', 'cash', (select x."id" from "better_supabase"."accounting_accounts" x where x."tenant_id" = p_tenant and x."code" = '1000' limit 1)
    where not exists (select 1 from "better_supabase"."accounting_journals" x where x."tenant_id" = p_tenant and x."code" is not distinct from 'KAS');
    insert into "better_supabase"."accounting_journals" ("tenant_id", "code", "name", "type", "default_account_id")
    select p_tenant, 'MEM', 'Memoriaal', 'general', null
    where not exists (select 1 from "better_supabase"."accounting_journals" x where x."tenant_id" = p_tenant and x."code" is not distinct from 'MEM');
  end if;
end;
$$;

revoke execute
  on function "better_supabase"."seed_accounting_defaults"(uuid, text, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."seed_accounting_defaults"(uuid, text, text)
  to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."accounting_settings"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_settings"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_settings"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_settings"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_accounts"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_accounts"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_accounts"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_accounts"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_account_roles"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_account_roles"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_account_roles"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_account_roles"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_posting_setup"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_posting_setup"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_posting_setup"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_posting_setup"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_posting_gaps"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_posting_gaps"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_posting_gaps"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_posting_gaps"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_rgs_mappings"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_rgs_mappings"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_rgs_mappings"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_rgs_mappings"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_import_reports"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_import_reports"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_import_reports"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_import_reports"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_journals"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_journals"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_journals"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_journals"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_periods"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_periods"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_periods"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_periods"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_entries"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_entries"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_entries"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_entries"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_entry_lines"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_entry_lines"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_entry_lines"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_entry_lines"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_dimensions"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_dimensions"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_dimensions"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_dimensions"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_dimension_values"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_dimension_values"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_dimension_values"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_dimension_values"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_dimension_defaults"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_dimension_defaults"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_dimension_defaults"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_dimension_defaults"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_dimension_rules"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_dimension_rules"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_dimension_rules"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_dimension_rules"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_dimension_blocks"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_dimension_blocks"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_dimension_blocks"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_dimension_blocks"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_allocation_rules"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_allocation_rules"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_allocation_rules"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_allocation_rules"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_allocation_targets"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_allocation_targets"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_allocation_targets"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_allocation_targets"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_allocation_runs"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_allocation_runs"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_allocation_runs"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_allocation_runs"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_consolidation_settings"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_consolidation_settings"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_consolidation_settings"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_consolidation_settings"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_entities"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_entities"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_entities"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_entities"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_interentity_accounts"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_interentity_accounts"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_interentity_accounts"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_interentity_accounts"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_interentity_links"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_interentity_links"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_interentity_links"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_interentity_links"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_consolidation_rates"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_consolidation_rates"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_consolidation_rates"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_consolidation_rates"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_consolidation_groups"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_consolidation_groups"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_consolidation_groups"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_consolidation_groups"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_consolidation_members"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_consolidation_members"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_consolidation_members"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_consolidation_members"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_fx_rates"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_fx_rates"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_fx_rates"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_fx_rates"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_opening_balances"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_opening_balances"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_opening_balances"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_opening_balances"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_budgets"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_budgets"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_budgets"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_budgets"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."accounting_budget_lines"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('accounting.read'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."accounting_budget_lines"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."accounting_budget_lines"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."accounting_budget_lines"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "accounting_entry_lines_tenant_idx"
  on "better_supabase"."accounting_entry_lines" ("tenant_id");

create index "accounting_dimension_values_tenant_idx"
  on "better_supabase"."accounting_dimension_values" ("tenant_id");

create index "accounting_allocation_targets_tenant_idx"
  on "better_supabase"."accounting_allocation_targets" ("tenant_id");

create index "accounting_allocation_runs_tenant_idx"
  on "better_supabase"."accounting_allocation_runs" ("tenant_id");

create index "accounting_budget_lines_tenant_idx"
  on "better_supabase"."accounting_budget_lines" ("tenant_id");

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_account_roles"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_posting_setup"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_rgs_mappings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_journals"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_entries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_allocation_rules"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_consolidation_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_interentity_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_opening_balances"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."accounting_budgets"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What accounting declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_accounting"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"accounting","level":4,"operations":{"read":"accounting.read","write":"accounting.write","post":"accounting.post","close":"accounting.close","manage":"accounting.manage","consolidate":"accounting.consolidate"},"tables":[
  {"name":"better_supabase.accounting_recognition_schedules","table":"\"better_supabase\".\"accounting_recognition_schedules\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_recognition_rows","table":"\"better_supabase\".\"accounting_recognition_rows\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_settings","table":"\"better_supabase\".\"accounting_settings\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_accounts","table":"\"better_supabase\".\"accounting_accounts\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_account_roles","table":"\"better_supabase\".\"accounting_account_roles\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_posting_setup","table":"\"better_supabase\".\"accounting_posting_setup\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_posting_gaps","table":"\"better_supabase\".\"accounting_posting_gaps\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_rgs_mappings","table":"\"better_supabase\".\"accounting_rgs_mappings\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_import_reports","table":"\"better_supabase\".\"accounting_import_reports\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_journals","table":"\"better_supabase\".\"accounting_journals\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_periods","table":"\"better_supabase\".\"accounting_periods\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_entries","table":"\"better_supabase\".\"accounting_entries\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_entry_lines","table":"\"better_supabase\".\"accounting_entry_lines\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_dimensions","table":"\"better_supabase\".\"accounting_dimensions\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_dimension_values","table":"\"better_supabase\".\"accounting_dimension_values\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_dimension_defaults","table":"\"better_supabase\".\"accounting_dimension_defaults\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_dimension_rules","table":"\"better_supabase\".\"accounting_dimension_rules\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_dimension_blocks","table":"\"better_supabase\".\"accounting_dimension_blocks\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_allocation_rules","table":"\"better_supabase\".\"accounting_allocation_rules\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_allocation_targets","table":"\"better_supabase\".\"accounting_allocation_targets\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_allocation_runs","table":"\"better_supabase\".\"accounting_allocation_runs\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_consolidation_settings","table":"\"better_supabase\".\"accounting_consolidation_settings\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_entities","table":"\"better_supabase\".\"accounting_entities\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_interentity_accounts","table":"\"better_supabase\".\"accounting_interentity_accounts\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_interentity_links","table":"\"better_supabase\".\"accounting_interentity_links\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_consolidation_rates","table":"\"better_supabase\".\"accounting_consolidation_rates\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_consolidation_groups","table":"\"better_supabase\".\"accounting_consolidation_groups\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_consolidation_members","table":"\"better_supabase\".\"accounting_consolidation_members\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_fx_rates","table":"\"better_supabase\".\"accounting_fx_rates\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_opening_balances","table":"\"better_supabase\".\"accounting_opening_balances\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_budgets","table":"\"better_supabase\".\"accounting_budgets\"","tenant":"tenant_id"},
  {"name":"better_supabase.accounting_budget_lines","table":"\"better_supabase\".\"accounting_budget_lines\"","tenant":"tenant_id"}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_accounting"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_accounting"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.accounting_accounts deferrable
    initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"accounting_account","event_prefix":"accounting_account","archive_column":"archived_at"}');

create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.accounting_journals deferrable
    initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"accounting_journal","event_prefix":"accounting_journal"}');

create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.accounting_periods deferrable
    initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"accounting_period","event_prefix":"accounting_period"}');

create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.accounting_entries deferrable
    initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"accounting_entry","event_prefix":"accounting_entry"}');

create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.accounting_dimensions deferrable
    initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"accounting_dimension","event_prefix":"accounting_dimension"}');

create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.accounting_budgets deferrable
    initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"accounting_budget","event_prefix":"accounting_budget"}');

create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.accounting_entities deferrable
    initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"accounting_entity","event_prefix":"accounting_entity"}');

create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.accounting_interentity_links deferrable
    initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"accounting_interentity","event_prefix":"accounting_interentity"}');

-- blocks.accounting.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."set_accounting_dimension_value_parent" (
  value_id        uuid,
  parent_value_id uuid default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_accounting_dimension_value_parent"($1, $2) $$;

revoke execute
  on function "api"."set_accounting_dimension_value_parent"(uuid, uuid)
  from public, anon;

grant execute
  on function "api"."set_accounting_dimension_value_parent"(uuid, uuid)
  to authenticated, service_role;

create or replace function "api"."accounting_dimension_value_family" (
  tenant        uuid,
  dimension_key text,
  code          text
)
  returns text[]
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_dimension_value_family"($1, $2, $3) $$;

revoke execute
  on function "api"."accounting_dimension_value_family"(uuid, text, text)
  from public, anon;

grant execute
  on function "api"."accounting_dimension_value_family"(uuid, text, text)
  to authenticated, service_role;

create or replace function "api"."accounting_expand_dimension_filter" (
  tenant uuid,
  filter jsonb
)
  returns jsonb[]
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_expand_dimension_filter"($1, $2) $$;

revoke execute on function "api"."accounting_expand_dimension_filter"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."accounting_expand_dimension_filter"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_dimension_default" (
  tenant        uuid,
  source_kind   text,
  source_key    text,
  dimension_key text,
  value_code    text,
  priority      integer default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_dimension_default"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."upsert_accounting_dimension_default"(uuid, text, text, text, text, integer)
  from public, anon;

grant execute
  on function "api"."upsert_accounting_dimension_default"(uuid, text, text, text, text, integer)
  to authenticated, service_role;

create or replace function "api"."list_accounting_dimension_defaults" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_dimension_defaults"($1) $$;

revoke execute on function "api"."list_accounting_dimension_defaults"(uuid) from public, anon;

grant execute
  on function "api"."list_accounting_dimension_defaults"(uuid)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_dimension_rule" (
  tenant        uuid,
  scope_kind    text,
  scope_key     text,
  dimension_key text,
  mode          text,
  value_code    text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_dimension_rule"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."upsert_accounting_dimension_rule"(uuid, text, text, text, text, text)
  from public, anon;

grant execute
  on function "api"."upsert_accounting_dimension_rule"(uuid, text, text, text, text, text)
  to authenticated, service_role;

create or replace function "api"."list_accounting_dimension_rules" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_dimension_rules"($1) $$;

revoke execute on function "api"."list_accounting_dimension_rules"(uuid) from public, anon;

grant execute
  on function "api"."list_accounting_dimension_rules"(uuid)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_dimension_block" (
  tenant      uuid,
  dimension_a text,
  code_a      text,
  dimension_b text,
  code_b      text,
  blocked     boolean default true
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_dimension_block"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."upsert_accounting_dimension_block"(uuid, text, text, text, text, boolean)
  from public, anon;

grant execute
  on function "api"."upsert_accounting_dimension_block"(uuid, text, text, text, text, boolean)
  to authenticated, service_role;

create or replace function "api"."list_accounting_dimension_blocks" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_dimension_blocks"($1) $$;

revoke execute on function "api"."list_accounting_dimension_blocks"(uuid) from public, anon;

grant execute
  on function "api"."list_accounting_dimension_blocks"(uuid)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_allocation_rule" (
  tenant            uuid,
  name              text,
  source_account_id uuid,
  dimension_key     text,
  targets           jsonb,
  source_dimensions jsonb   default '{}'::jsonb,
  basis             text    default 'statistical',
  active            boolean default true,
  rule_id           uuid    default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_allocation_rule"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;

revoke execute
  on function
    "api"."upsert_accounting_allocation_rule"(uuid, text, uuid, text, jsonb, jsonb, text, boolean,
    uuid)
  from public, anon;

grant execute
  on function
    "api"."upsert_accounting_allocation_rule"(uuid, text, uuid, text, jsonb, jsonb, text, boolean,
    uuid)
  to authenticated, service_role;

create or replace function "api"."list_accounting_allocation_rules" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_allocation_rules"($1) $$;

revoke execute on function "api"."list_accounting_allocation_rules"(uuid) from public, anon;

grant execute
  on function "api"."list_accounting_allocation_rules"(uuid)
  to authenticated, service_role;

create or replace function "api"."list_accounting_allocation_runs" (
  tenant  uuid,
  rule_id uuid default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_allocation_runs"($1, $2) $$;

revoke execute on function "api"."list_accounting_allocation_runs"(uuid, uuid) from public, anon;

grant execute
  on function "api"."list_accounting_allocation_runs"(uuid, uuid)
  to authenticated, service_role;

create or replace function "api"."run_accounting_allocation" (
  rule_id    uuid,
  period_id  uuid,
  journal_id uuid default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."run_accounting_allocation"($1, $2, $3) $$;

revoke execute on function "api"."run_accounting_allocation"(uuid, uuid, uuid) from public, anon;

grant execute
  on function "api"."run_accounting_allocation"(uuid, uuid, uuid)
  to authenticated, service_role;

create or replace function "api"."setup_accounting" (
  tenant                  uuid,
  functional_currency     text,
  fiscal_year_start_month integer,
  chart                   text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."setup_accounting"($1, $2, $3, $4) $$;

revoke execute on function "api"."setup_accounting"(uuid, text, integer, text) from public, anon;

grant execute
  on function "api"."setup_accounting"(uuid, text, integer, text)
  to authenticated, service_role;

create or replace function "api"."setup_accounting" (
  tenant                  uuid,
  functional_currency     text    default null,
  fiscal_year_start_month integer default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."setup_accounting"($1, $2, $3) $$;

revoke execute on function "api"."setup_accounting"(uuid, text, integer) from public, anon;

grant execute
  on function "api"."setup_accounting"(uuid, text, integer)
  to authenticated, service_role;

create or replace function "api"."get_accounting_settings" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_accounting_settings"($1) $$;

revoke execute on function "api"."get_accounting_settings"(uuid) from public, anon;

grant execute on function "api"."get_accounting_settings"(uuid) to authenticated, service_role;

create or replace function "api"."set_accounting_lock_date" (
  tenant    uuid,
  lock_date date
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_accounting_lock_date"($1, $2) $$;

revoke execute on function "api"."set_accounting_lock_date"(uuid, date) from public, anon;

grant execute
  on function "api"."set_accounting_lock_date"(uuid, date)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_account" (
  tenant              uuid,
  code                text,
  name                text,
  type                text,
  subtype             text    default null,
  parent_id           uuid    default null,
  currency            text    default null,
  reconcilable        boolean default false,
  account_id          uuid    default null,
  normal_side         text    default null,
  default_tax_code_id uuid    default null,
  active              boolean default true
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_account"($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, $12) $$;

revoke execute
  on function
    "api"."upsert_accounting_account"(uuid, text, text, text, text, uuid, text, boolean, uuid, text,
    uuid, boolean)
  from public, anon;

grant execute
  on function
    "api"."upsert_accounting_account"(uuid, text, text, text, text, uuid, text, boolean, uuid, text,
    uuid, boolean)
  to authenticated, service_role;

create or replace function "api"."archive_accounting_account" (
  account_id uuid,
  archived   boolean default true
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."archive_accounting_account"($1, $2) $$;

revoke execute on function "api"."archive_accounting_account"(uuid, boolean) from public, anon;

grant execute
  on function "api"."archive_accounting_account"(uuid, boolean)
  to authenticated, service_role;

create or replace function "api"."set_accounting_account_role" (
  tenant     uuid,
  role       text,
  account_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_accounting_account_role"($1, $2, $3) $$;

revoke execute on function "api"."set_accounting_account_role"(uuid, text, uuid) from public, anon;

grant execute
  on function "api"."set_accounting_account_role"(uuid, text, uuid)
  to authenticated, service_role;

create or replace function "api"."list_accounting_accounts" (
  tenant           uuid,
  include_archived boolean default false
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_accounts"($1, $2) $$;

revoke execute on function "api"."list_accounting_accounts"(uuid, boolean) from public, anon;

grant execute
  on function "api"."list_accounting_accounts"(uuid, boolean)
  to authenticated, service_role;

create or replace function "api"."page_accounting_accounts" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."page_accounting_accounts"($1, $2) $$;

revoke execute on function "api"."page_accounting_accounts"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."page_accounting_accounts"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_journal" (
  tenant             uuid,
  code               text,
  name               text,
  type               text,
  default_account_id uuid default null,
  currency           text default null,
  journal_id         uuid default null,
  contra_account_id  uuid default null,
  bank_account_id    uuid default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_journal"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;

revoke execute
  on function
    "api"."upsert_accounting_journal"(uuid, text, text, text, uuid, text, uuid, uuid, uuid)
  from public, anon;

grant execute
  on function
    "api"."upsert_accounting_journal"(uuid, text, text, text, uuid, text, uuid, uuid, uuid)
  to authenticated, service_role;

create or replace function "api"."list_accounting_journals" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_journals"($1) $$;

revoke execute on function "api"."list_accounting_journals"(uuid) from public, anon;

grant execute on function "api"."list_accounting_journals"(uuid) to authenticated, service_role;

create or replace function "api"."open_fiscal_year" (
  tenant      uuid,
  fiscal_year integer
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."open_fiscal_year"($1, $2) $$;

revoke execute on function "api"."open_fiscal_year"(uuid, integer) from public, anon;

grant execute on function "api"."open_fiscal_year"(uuid, integer) to authenticated, service_role;

create or replace function "api"."list_accounting_periods" (
  tenant      uuid,
  fiscal_year integer default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_periods"($1, $2) $$;

revoke execute on function "api"."list_accounting_periods"(uuid, integer) from public, anon;

grant execute
  on function "api"."list_accounting_periods"(uuid, integer)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_dimension" (
  tenant uuid,
  key    text,
  name   text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_dimension"($1, $2, $3) $$;

revoke execute on function "api"."upsert_accounting_dimension"(uuid, text, text) from public, anon;

grant execute
  on function "api"."upsert_accounting_dimension"(uuid, text, text)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_dimension_value" (
  dimension_id uuid,
  code         text,
  name         text,
  archived     boolean default false
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_dimension_value"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."upsert_accounting_dimension_value"(uuid, text, text, boolean)
  from public, anon;

grant execute
  on function "api"."upsert_accounting_dimension_value"(uuid, text, text, boolean)
  to authenticated, service_role;

create or replace function "api"."list_accounting_dimensions" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_dimensions"($1) $$;

revoke execute on function "api"."list_accounting_dimensions"(uuid) from public, anon;

grant execute on function "api"."list_accounting_dimensions"(uuid) to authenticated, service_role;

create or replace function "api"."set_accounting_fx_rate" (
  tenant  uuid,
  base    text,
  quote   text,
  on_date date,
  rate    numeric
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_accounting_fx_rate"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."set_accounting_fx_rate"(uuid, text, text, date, numeric)
  from public, anon;

grant execute
  on function "api"."set_accounting_fx_rate"(uuid, text, text, date, numeric)
  to authenticated, service_role;

create or replace function "api"."accounting_fx_rate" (
  tenant  uuid,
  base    text,
  quote   text,
  on_date date
)
  returns numeric
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_fx_rate"($1, $2, $3, $4) $$;

revoke execute on function "api"."accounting_fx_rate"(uuid, text, text, date) from public, anon;

grant execute
  on function "api"."accounting_fx_rate"(uuid, text, text, date)
  to authenticated, service_role;

create or replace function "api"."accounting_posting_account" (
  tenant         uuid,
  customer_group text,
  product_group  text,
  kind           text
)
  returns uuid
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_posting_account"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."accounting_posting_account"(uuid, text, text, text)
  from public, anon;

grant execute
  on function "api"."accounting_posting_account"(uuid, text, text, text)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_posting_setup" (
  tenant                    uuid,
  customer_group            text default null,
  product_group             text default null,
  sales_account_id          uuid default null,
  sales_discount_account_id uuid default null,
  cogs_account_id           uuid default null,
  purchase_account_id       uuid default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_posting_setup"($1, $2, $3, $4, $5, $6, $7) $$;

revoke execute
  on function "api"."upsert_accounting_posting_setup"(uuid, text, text, uuid, uuid, uuid, uuid)
  from public, anon;

grant execute
  on function "api"."upsert_accounting_posting_setup"(uuid, text, text, uuid, uuid, uuid, uuid)
  to authenticated, service_role;

create or replace function "api"."delete_accounting_posting_setup" (
  tenant         uuid,
  customer_group text default null,
  product_group  text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."delete_accounting_posting_setup"($1, $2, $3) $$;

revoke execute
  on function "api"."delete_accounting_posting_setup"(uuid, text, text)
  from public, anon;

grant execute
  on function "api"."delete_accounting_posting_setup"(uuid, text, text)
  to authenticated, service_role;

create or replace function "api"."list_accounting_posting_setup" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_posting_setup"($1) $$;

revoke execute on function "api"."list_accounting_posting_setup"(uuid) from public, anon;

grant execute on function "api"."list_accounting_posting_setup"(uuid) to authenticated, service_role;

create or replace function "api"."list_accounting_posting_gaps" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_posting_gaps"($1) $$;

revoke execute on function "api"."list_accounting_posting_gaps"(uuid) from public, anon;

grant execute on function "api"."list_accounting_posting_gaps"(uuid) to authenticated, service_role;

create or replace function "api"."upsert_accounting_entry" (
  journal_id  uuid,
  entry_date  date,
  lines       jsonb,
  memo        text  default null,
  reference   text  default null,
  source_type text  default null,
  source_id   text  default null,
  entry_id    uuid  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_entry"($1, $2, $3, $4, $5, $6, $7, $8) $$;

revoke execute
  on function "api"."upsert_accounting_entry"(uuid, date, jsonb, text, text, text, text, uuid)
  from public, anon;

grant execute
  on function "api"."upsert_accounting_entry"(uuid, date, jsonb, text, text, text, text, uuid)
  to authenticated, service_role;

create or replace function "api"."post_accounting_entry" (
  entry_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."post_accounting_entry"($1) $$;

revoke execute on function "api"."post_accounting_entry"(uuid) from public, anon;

grant execute on function "api"."post_accounting_entry"(uuid) to authenticated, service_role;

create or replace function "api"."reverse_accounting_entry" (
  entry_id   uuid,
  entry_date date default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."reverse_accounting_entry"($1, $2) $$;

revoke execute on function "api"."reverse_accounting_entry"(uuid, date) from public, anon;

grant execute
  on function "api"."reverse_accounting_entry"(uuid, date)
  to authenticated, service_role;

create or replace function "api"."delete_accounting_entry" (
  entry_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."delete_accounting_entry"($1) $$;

revoke execute on function "api"."delete_accounting_entry"(uuid) from public, anon;

grant execute on function "api"."delete_accounting_entry"(uuid) to authenticated, service_role;

create or replace function "api"."get_accounting_entry" (
  entry_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_accounting_entry"($1) $$;

revoke execute on function "api"."get_accounting_entry"(uuid) from public, anon;

grant execute on function "api"."get_accounting_entry"(uuid) to authenticated, service_role;

create or replace function "api"."list_accounting_entries" (
  tenant     uuid,
  journal_id uuid    default null,
  status     text    default null,
  since      date    default null,
  until      date    default null,
  page_size  integer default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_entries"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."list_accounting_entries"(uuid, uuid, text, date, date, integer)
  from public, anon;

grant execute
  on function "api"."list_accounting_entries"(uuid, uuid, text, date, date, integer)
  to authenticated, service_role;

create or replace function "api"."page_accounting_entries" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."page_accounting_entries"($1, $2) $$;

revoke execute on function "api"."page_accounting_entries"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."page_accounting_entries"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."post_accounting_source" (
  source_type text,
  source_id   text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."post_accounting_source"($1, $2) $$;

revoke execute on function "api"."post_accounting_source"(text, text) from public, anon;

grant execute on function "api"."post_accounting_source"(text, text) to authenticated, service_role;

create or replace function "api"."accounting_period_close_blockers" (
  period_id uuid
)
  returns text[]
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_period_close_blockers"($1) $$;

revoke execute on function "api"."accounting_period_close_blockers"(uuid) from public, anon;

grant execute
  on function "api"."accounting_period_close_blockers"(uuid)
  to authenticated, service_role;

create or replace function "api"."close_accounting_period" (
  period_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."close_accounting_period"($1) $$;

revoke execute on function "api"."close_accounting_period"(uuid) from public, anon;

grant execute on function "api"."close_accounting_period"(uuid) to authenticated, service_role;

create or replace function "api"."close_accounting_period_if_clear" (
  period_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."close_accounting_period_if_clear"($1) $$;

revoke execute on function "api"."close_accounting_period_if_clear"(uuid) from public, anon;

grant execute
  on function "api"."close_accounting_period_if_clear"(uuid)
  to authenticated, service_role;

create or replace function "api"."reopen_accounting_period" (
  period_id uuid,
  reason    text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."reopen_accounting_period"($1, $2) $$;

revoke execute on function "api"."reopen_accounting_period"(uuid, text) from public, anon;

grant execute
  on function "api"."reopen_accounting_period"(uuid, text)
  to authenticated, service_role;

create or replace function "api"."lock_accounting_period" (
  period_id uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."lock_accounting_period"($1) $$;

revoke execute on function "api"."lock_accounting_period"(uuid) from public, anon;

grant execute on function "api"."lock_accounting_period"(uuid) to authenticated, service_role;

create or replace function "api"."unlock_accounting_period" (
  period_id uuid,
  reason    text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."unlock_accounting_period"($1, $2) $$;

revoke execute on function "api"."unlock_accounting_period"(uuid, text) from public, anon;

grant execute
  on function "api"."unlock_accounting_period"(uuid, text)
  to authenticated, service_role;

create or replace function "api"."close_fiscal_year" (
  tenant      uuid,
  fiscal_year integer
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."close_fiscal_year"($1, $2) $$;

revoke execute on function "api"."close_fiscal_year"(uuid, integer) from public, anon;

grant execute on function "api"."close_fiscal_year"(uuid, integer) to authenticated, service_role;

create or replace function "api"."accounting_trial_balance" (
  tenant     uuid,
  since      date  default null,
  until      date  default null,
  dimensions jsonb default '{}'::jsonb
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_trial_balance"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."accounting_trial_balance"(uuid, date, date, jsonb)
  from public, anon;

grant execute
  on function "api"."accounting_trial_balance"(uuid, date, date, jsonb)
  to authenticated, service_role;

create or replace function "api"."accounting_profit_and_loss" (
  tenant     uuid,
  since      date  default null,
  until      date  default null,
  dimensions jsonb default '{}'::jsonb
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_profit_and_loss"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."accounting_profit_and_loss"(uuid, date, date, jsonb)
  from public, anon;

grant execute
  on function "api"."accounting_profit_and_loss"(uuid, date, date, jsonb)
  to authenticated, service_role;

create or replace function "api"."accounting_balance_sheet" (
  tenant     uuid,
  as_of      date  default null,
  dimensions jsonb default '{}'::jsonb
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_balance_sheet"($1, $2, $3) $$;

revoke execute on function "api"."accounting_balance_sheet"(uuid, date, jsonb) from public, anon;

grant execute
  on function "api"."accounting_balance_sheet"(uuid, date, jsonb)
  to authenticated, service_role;

create or replace function "api"."accounting_general_ledger" (
  account_id uuid,
  since      date default null,
  until      date default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_general_ledger"($1, $2, $3) $$;

revoke execute on function "api"."accounting_general_ledger"(uuid, date, date) from public, anon;

grant execute
  on function "api"."accounting_general_ledger"(uuid, date, date)
  to authenticated, service_role;

create or replace function "api"."accounting_period_trial_balance" (
  period_id  uuid,
  dimensions jsonb default '{}'::jsonb
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_period_trial_balance"($1, $2) $$;

revoke execute on function "api"."accounting_period_trial_balance"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."accounting_period_trial_balance"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."accounting_column_balance" (
  tenant     uuid,
  since      date    default null,
  until      date    default null,
  dimensions jsonb   default '{}'::jsonb,
  rollup     boolean default false
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_column_balance"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."accounting_column_balance"(uuid, date, date, jsonb, boolean)
  from public, anon;

grant execute
  on function "api"."accounting_column_balance"(uuid, date, date, jsonb, boolean)
  to authenticated, service_role;

create or replace function "api"."accounting_journal_listing" (
  tenant     uuid,
  since      date default null,
  until      date default null,
  journal_id uuid default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_journal_listing"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."accounting_journal_listing"(uuid, date, date, uuid)
  from public, anon;

grant execute
  on function "api"."accounting_journal_listing"(uuid, date, date, uuid)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_opening_balances" (
  tenant      uuid,
  fiscal_year integer,
  balances    jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_opening_balances"($1, $2, $3) $$;

revoke execute
  on function "api"."upsert_accounting_opening_balances"(uuid, integer, jsonb)
  from public, anon;

grant execute
  on function "api"."upsert_accounting_opening_balances"(uuid, integer, jsonb)
  to authenticated, service_role;

create or replace function "api"."list_accounting_opening_balances" (
  tenant      uuid,
  fiscal_year integer
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_opening_balances"($1, $2) $$;

revoke execute on function "api"."list_accounting_opening_balances"(uuid, integer) from public, anon;

grant execute
  on function "api"."list_accounting_opening_balances"(uuid, integer)
  to authenticated, service_role;

create or replace function "api"."post_accounting_opening_balances" (
  tenant      uuid,
  fiscal_year integer,
  journal_id  uuid    default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."post_accounting_opening_balances"($1, $2, $3) $$;

revoke execute
  on function "api"."post_accounting_opening_balances"(uuid, integer, uuid)
  from public, anon;

grant execute
  on function "api"."post_accounting_opening_balances"(uuid, integer, uuid)
  to authenticated, service_role;

create or replace function "api"."import_accounting_account" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."import_accounting_account"($1, $2, $3) $$;

revoke execute
  on function "api"."import_accounting_account"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "api"."import_accounting_account"(uuid, jsonb, text) to service_role;

create or replace function "api"."import_accounting_journal" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."import_accounting_journal"($1, $2, $3) $$;

revoke execute
  on function "api"."import_accounting_journal"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "api"."import_accounting_journal"(uuid, jsonb, text) to service_role;

create or replace function "api"."ensure_import_periods" (
  tenant           uuid,
  entry_date       date,
  start_month      integer,
  close_historical boolean
)
  returns void
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."ensure_import_periods"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."ensure_import_periods"(uuid, date, integer, boolean)
  from public, anon, authenticated;

grant execute
  on function "api"."ensure_import_periods"(uuid, date, integer, boolean)
  to service_role;

create or replace function "api"."import_accounting_entry" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."import_accounting_entry"($1, $2, $3) $$;

revoke execute
  on function "api"."import_accounting_entry"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute on function "api"."import_accounting_entry"(uuid, jsonb, text) to service_role;

create or replace function "api"."import_accounting_opening_balance" (
  run        uuid,
  item       jsonb,
  subject_id text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."import_accounting_opening_balance"($1, $2, $3) $$;

revoke execute
  on function "api"."import_accounting_opening_balance"(uuid, jsonb, text)
  from public, anon, authenticated;

grant execute
  on function "api"."import_accounting_opening_balance"(uuid, jsonb, text)
  to service_role;

create or replace function "api"."accounting_tax_report" (
  tenant uuid,
  since  date,
  until  date
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_tax_report"($1, $2, $3) $$;

revoke execute on function "api"."accounting_tax_report"(uuid, date, date) from public, anon;

grant execute
  on function "api"."accounting_tax_report"(uuid, date, date)
  to authenticated, service_role;

create or replace function "api"."set_accounting_rgs_mappings" (
  tenant   uuid,
  mappings jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_accounting_rgs_mappings"($1, $2) $$;

revoke execute on function "api"."set_accounting_rgs_mappings"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."set_accounting_rgs_mappings"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."list_accounting_rgs_mappings" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_rgs_mappings"($1) $$;

revoke execute on function "api"."list_accounting_rgs_mappings"(uuid) from public, anon;

grant execute on function "api"."list_accounting_rgs_mappings"(uuid) to authenticated, service_role;

create or replace function "api"."accounting_control_snapshot" (
  tenant uuid,
  since  date,
  until  date
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_control_snapshot"($1, $2, $3) $$;

revoke execute on function "api"."accounting_control_snapshot"(uuid, date, date) from public, anon;

grant execute
  on function "api"."accounting_control_snapshot"(uuid, date, date)
  to authenticated, service_role;

create or replace function "api"."save_accounting_import_report" (
  tenant      uuid,
  report_date date,
  source      text,
  posted      jsonb default '[]'::jsonb,
  skipped     jsonb default '[]'::jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."save_accounting_import_report"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."save_accounting_import_report"(uuid, date, text, jsonb, jsonb)
  from public, anon;

grant execute
  on function "api"."save_accounting_import_report"(uuid, date, text, jsonb, jsonb)
  to authenticated, service_role;

create or replace function "api"."list_accounting_import_reports" (
  tenant uuid,
  since  date default null,
  until  date default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_import_reports"($1, $2, $3) $$;

revoke execute
  on function "api"."list_accounting_import_reports"(uuid, date, date)
  from public, anon;

grant execute
  on function "api"."list_accounting_import_reports"(uuid, date, date)
  to authenticated, service_role;

create or replace function "api"."accounting_imported_sources" (
  tenant      uuid,
  source_type text,
  source_ids  jsonb
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_imported_sources"($1, $2, $3) $$;

revoke execute on function "api"."accounting_imported_sources"(uuid, text, jsonb) from public, anon;

grant execute
  on function "api"."accounting_imported_sources"(uuid, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_budget" (
  tenant      uuid,
  name        text,
  fiscal_year integer,
  status      text    default null,
  lines       jsonb   default null,
  budget_id   uuid    default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_budget"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."upsert_accounting_budget"(uuid, text, integer, text, jsonb, uuid)
  from public, anon;

grant execute
  on function "api"."upsert_accounting_budget"(uuid, text, integer, text, jsonb, uuid)
  to authenticated, service_role;

create or replace function "api"."get_accounting_budget" (
  budget_id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_accounting_budget"($1) $$;

revoke execute on function "api"."get_accounting_budget"(uuid) from public, anon;

grant execute on function "api"."get_accounting_budget"(uuid) to authenticated, service_role;

create or replace function "api"."list_accounting_budgets" (
  tenant      uuid,
  fiscal_year integer default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_budgets"($1, $2) $$;

revoke execute on function "api"."list_accounting_budgets"(uuid, integer) from public, anon;

grant execute
  on function "api"."list_accounting_budgets"(uuid, integer)
  to authenticated, service_role;

create or replace function "api"."accounting_budget_vs_actual" (
  budget_id     uuid,
  period_number integer default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."accounting_budget_vs_actual"($1, $2) $$;

revoke execute on function "api"."accounting_budget_vs_actual"(uuid, integer) from public, anon;

grant execute
  on function "api"."accounting_budget_vs_actual"(uuid, integer)
  to authenticated, service_role;

create or replace function "api"."set_accounting_fx_rates" (
  tenant uuid,
  rates  jsonb
)
  returns integer
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_accounting_fx_rates"($1, $2) $$;

revoke execute on function "api"."set_accounting_fx_rates"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."set_accounting_fx_rates"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."list_accounting_fx_targets"()
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_fx_targets"() $$;

revoke execute on function "api"."list_accounting_fx_targets"() from public, anon, authenticated;

grant execute on function "api"."list_accounting_fx_targets"() to service_role;

create or replace function "api"."revalue_accounting_currencies" (
  tenant     uuid,
  as_of      date,
  reverse_on date default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."revalue_accounting_currencies"($1, $2, $3) $$;

revoke execute on function "api"."revalue_accounting_currencies"(uuid, date, date) from public, anon;

grant execute
  on function "api"."revalue_accounting_currencies"(uuid, date, date)
  to authenticated, service_role;

create or replace function "api"."setup_accounting_consolidation" (
  tenant                 uuid,
  presentation_currency  text,
  translation_account_id uuid  default null,
  rate_types             jsonb default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."setup_accounting_consolidation"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."setup_accounting_consolidation"(uuid, text, uuid, jsonb)
  from public, anon;

grant execute
  on function "api"."setup_accounting_consolidation"(uuid, text, uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."get_accounting_consolidation" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_accounting_consolidation"($1) $$;

revoke execute on function "api"."get_accounting_consolidation"(uuid) from public, anon;

grant execute on function "api"."get_accounting_consolidation"(uuid) to authenticated, service_role;

create or replace function "api"."upsert_accounting_entity" (
  tenant          uuid,
  code            text,
  name            text,
  currency        text,
  legal_entity_id uuid default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_entity"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."upsert_accounting_entity"(uuid, text, text, text, uuid)
  from public, anon;

grant execute
  on function "api"."upsert_accounting_entity"(uuid, text, text, text, uuid)
  to authenticated, service_role;

create or replace function "api"."list_accounting_entities" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_entities"($1) $$;

revoke execute on function "api"."list_accounting_entities"(uuid) from public, anon;

grant execute on function "api"."list_accounting_entities"(uuid) to authenticated, service_role;

create or replace function "api"."set_accounting_interentity_accounts" (
  tenant              uuid,
  entity              text,
  counterparty        text,
  due_from_account_id uuid,
  due_to_account_id   uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_accounting_interentity_accounts"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."set_accounting_interentity_accounts"(uuid, text, text, uuid, uuid)
  from public, anon;

grant execute
  on function "api"."set_accounting_interentity_accounts"(uuid, text, text, uuid, uuid)
  to authenticated, service_role;

create or replace function "api"."list_accounting_interentity_accounts" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_interentity_accounts"($1) $$;

revoke execute on function "api"."list_accounting_interentity_accounts"(uuid) from public, anon;

grant execute
  on function "api"."list_accounting_interentity_accounts"(uuid)
  to authenticated, service_role;

create or replace function "api"."post_interentity" (
  tenant          uuid,
  journal_id      uuid,
  entry_date      date,
  from_entity     text,
  to_entity       text,
  amount          bigint,
  currency        text,
  from_account_id uuid,
  to_account_id   uuid,
  memo            text   default null,
  reference       text   default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."post_interentity"($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11) $$;

revoke execute
  on function
    "api"."post_interentity"(uuid, uuid, date, text, text, bigint, text, uuid, uuid, text, text)
  from public, anon;

grant execute
  on function
    "api"."post_interentity"(uuid, uuid, date, text, text, bigint, text, uuid, uuid, text, text)
  to authenticated, service_role;

create or replace function "api"."list_accounting_interentity_links" (
  tenant uuid,
  entity text default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_interentity_links"($1, $2) $$;

revoke execute on function "api"."list_accounting_interentity_links"(uuid, text) from public, anon;

grant execute
  on function "api"."list_accounting_interentity_links"(uuid, text)
  to authenticated, service_role;

create or replace function "api"."set_accounting_consolidation_rate" (
  tenant    uuid,
  base      text,
  quote     text,
  as_of     date,
  rate_type text,
  rate      numeric
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_accounting_consolidation_rate"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."set_accounting_consolidation_rate"(uuid, text, text, date, text, numeric)
  from public, anon;

grant execute
  on function "api"."set_accounting_consolidation_rate"(uuid, text, text, date, text, numeric)
  to authenticated, service_role;

create or replace function "api"."list_accounting_consolidation_rates" (
  tenant uuid,
  since  date default null,
  until  date default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_consolidation_rates"($1, $2, $3) $$;

revoke execute
  on function "api"."list_accounting_consolidation_rates"(uuid, date, date)
  from public, anon;

grant execute
  on function "api"."list_accounting_consolidation_rates"(uuid, date, date)
  to authenticated, service_role;

create or replace function "api"."upsert_accounting_consolidation_group" (
  tenant  uuid,
  code    text,
  name    text,
  members jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_accounting_consolidation_group"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."upsert_accounting_consolidation_group"(uuid, text, text, jsonb)
  from public, anon;

grant execute
  on function "api"."upsert_accounting_consolidation_group"(uuid, text, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."list_accounting_consolidation_groups" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_accounting_consolidation_groups"($1) $$;

revoke execute on function "api"."list_accounting_consolidation_groups"(uuid) from public, anon;

grant execute
  on function "api"."list_accounting_consolidation_groups"(uuid)
  to authenticated, service_role;

create or replace function "api"."consolidate_accounting" (
  tenant     uuid,
  group_code text default null,
  since      date default null,
  until      date default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."consolidate_accounting"($1, $2, $3, $4) $$;

revoke execute on function "api"."consolidate_accounting"(uuid, text, date, date) from public, anon;

grant execute
  on function "api"."consolidate_accounting"(uuid, text, date, date)
  to authenticated, service_role;

create or replace function "api"."seed_accounting_defaults" (
  p_tenant  uuid,
  p_variant text default null,
  p_locale  text default 'en'
)
  returns void
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."seed_accounting_defaults"($1, $2, $3) $$;

revoke execute
  on function "api"."seed_accounting_defaults"(uuid, text, text)
  from public, anon, authenticated;

grant execute on function "api"."seed_accounting_defaults"(uuid, text, text) to service_role;
