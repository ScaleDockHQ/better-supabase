-- ==== alone: schema supabase/schemas/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block billable-time@1 managed
-- @bsb-hash sha256:abb1c4516f78ed5bc755a6d5e8bc60c7215fd089b875375c9b6cf3589c1b349f
-- A rate card for time entries, by member, record or organization with effective dates, and draft invoices from unbilled billable time with one line per record, member or entry, in bigint minor units. Billed entries lock until the invoice is voided.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Billable time: a rate card for time entries and invoices drafted from
-- unbilled time, in bigint minor units.

create table "better_supabase"."time_rates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid,
  "subject_type" text,
  "subject_id" text,
  -- Minor units of currency per hour (ADR 0037).
  "rate" bigint not null constraint bsb_time_rates_rate_check check ("rate" >= 0),
  "currency" char(3) not null constraint bsb_time_rates_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "effective_from" date not null default current_date,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_time_rates_check check (("subject_type" is null) = ("subject_id" is null)),
  unique nulls not distinct ("tenant_id", "user_id", "subject_type", "subject_id", "effective_from")
);
-- What an hour costs the organization, in the rate's currency (project costing).
alter table "better_supabase"."time_rates" add column "cost_amount" bigint constraint bsb_time_rates_cost_amount_check check ("cost_amount" >= 0);
create index "time_rates_lookup_idx" on "better_supabase"."time_rates" ("tenant_id", "subject_type", "subject_id", "user_id", "effective_from" desc);
alter table "better_supabase"."time_rates" enable row level security;
revoke all on "better_supabase"."time_rates" from public, anon, authenticated;
grant select on "better_supabase"."time_rates" to authenticated;
grant all on "better_supabase"."time_rates" to service_role;
create policy bsb_time_rates_read on "better_supabase"."time_rates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- One row per billed time entry: the invoice and the rate it was billed at.
create table "better_supabase"."time_invoice_entries" (
  "entry_id" uuid primary key references "better_supabase"."time_entries" ("id") on delete restrict,
  "tenant_id" uuid not null,
  "invoice_id" uuid not null references "better_supabase"."invoices" ("id") on delete cascade,
  "rate" bigint not null,
  "currency" char(3) not null,
  "seconds" bigint not null,
  "created_at" timestamptz not null default now()
);
create index "time_invoice_entries_invoice_idx" on "better_supabase"."time_invoice_entries" ("invoice_id");
create index "time_invoice_entries_tenant_idx" on "better_supabase"."time_invoice_entries" ("tenant_id");
alter table "better_supabase"."time_invoice_entries" enable row level security;
revoke all on "better_supabase"."time_invoice_entries" from public, anon, authenticated;
grant select on "better_supabase"."time_invoice_entries" to authenticated;
grant all on "better_supabase"."time_invoice_entries" to service_role;
create policy bsb_time_invoice_entries_read on "better_supabase"."time_invoice_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- What to bill and when: a fixed fee on a record's completion, a date or a
-- percent complete, or a cost passed through with a markup.
create table "better_supabase"."billing_charge_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_billing_charge_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  "kind" text not null constraint bsb_billing_charge_rules_kind_check check ("kind" in ('fixed_fee', 'expense', 'purchase')),
  "trigger" text not null constraint bsb_billing_charge_rules_trigger_check check ("trigger" in ('completion', 'date', 'percent', 'source')),
  "subject_type" text,
  "subject_id" text,
  "ref_type" text,
  "ref_id" text,
  "due_on" date,
  "recurrence" text constraint bsb_billing_charge_rules_recurrence_check check ("recurrence" in ('monthly', 'quarterly', 'yearly')),
  "percent" numeric(5, 2) constraint bsb_billing_charge_rules_percent_check check ("percent" > 0 and "percent" <= 100),
  -- Minor units of a fixed fee.
  "amount" bigint constraint bsb_billing_charge_rules_amount_check check ("amount" >= 0),
  "currency" char(3) constraint bsb_billing_charge_rules_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- Basis points added to a passed-through cost: 1500 is 15 percent.
  "markup_bps" integer constraint bsb_billing_charge_rules_markup_bps_check check ("markup_bps" >= 0),
  "description" text,
  "active" boolean not null default true,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_billing_charge_rules_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_billing_charge_rules_check1 check (("ref_type" is null) = ("ref_id" is null)),
  constraint bsb_billing_charge_rules_check2 check ("recurrence" is null or "trigger" = 'date'),
  constraint bsb_billing_charge_rules_check3 check ("kind" <> 'fixed_fee' or ("amount" is not null and "currency" is not null and "trigger" <> 'source')),
  constraint bsb_billing_charge_rules_check4 check ("kind" = 'fixed_fee' or ("trigger" = 'source' and "markup_bps" is not null)),
  constraint bsb_billing_charge_rules_check5 check ("trigger" not in ('completion', 'percent') or "ref_type" is not null),
  constraint bsb_billing_charge_rules_check6 check ("trigger" <> 'percent' or "percent" is not null),
  constraint bsb_billing_charge_rules_check7 check ("trigger" <> 'date' or "due_on" is not null)
);
create index "billing_charge_rules_tenant_idx" on "better_supabase"."billing_charge_rules" ("tenant_id", "trigger") where "active";
alter table "better_supabase"."billing_charge_rules" enable row level security;
revoke all on "better_supabase"."billing_charge_rules" from public, anon, authenticated;
grant select on "better_supabase"."billing_charge_rules" to authenticated;
grant all on "better_supabase"."billing_charge_rules" to service_role;
create policy bsb_billing_charge_rules_read on "better_supabase"."billing_charge_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- The pending-charge queue. One charge per rule and trigger key, so a trigger
-- that fires twice bills once.
create table "better_supabase"."billing_charges" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rule_id" uuid not null references "better_supabase"."billing_charge_rules" ("id") on delete restrict,
  "kind" text not null,
  "trigger_key" text not null,
  "subject_type" text,
  "subject_id" text,
  "source_type" text,
  "source_id" text,
  -- The member who logged the cost; they can't approve its charge.
  "source_user" uuid,
  "amount" bigint not null constraint bsb_billing_charges_amount_check check ("amount" >= 0),
  "cost_amount" bigint constraint bsb_billing_charges_cost_amount_check check ("cost_amount" >= 0),
  "currency" char(3) not null constraint bsb_billing_charges_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "description" text not null,
  "status" text not null default 'pending' constraint bsb_billing_charges_status_check check ("status" in ('pending', 'approved', 'invoiced', 'voided')),
  "invoice_id" uuid references "better_supabase"."invoices" ("id") on delete set null,
  "approved_by" uuid,
  "approved_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("rule_id", "trigger_key"),
  constraint bsb_billing_charges_check check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_billing_charges_check1 check ("status" <> 'invoiced' or "invoice_id" is not null)
);
create index "billing_charges_queue_idx" on "better_supabase"."billing_charges" ("tenant_id", "status", "subject_type", "subject_id");
create index "billing_charges_invoice_idx" on "better_supabase"."billing_charges" ("invoice_id") where "invoice_id" is not null;
alter table "better_supabase"."billing_charges" enable row level security;
revoke all on "better_supabase"."billing_charges" from public, anon, authenticated;
grant select on "better_supabase"."billing_charges" to authenticated;
grant all on "better_supabase"."billing_charges" to service_role;
create policy bsb_billing_charges_read on "better_supabase"."billing_charges"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- A billed entry keeps what it was billed for: it can't be deleted, and its
-- time, billable flag and rate can't change until the invoice is voided. Its
-- record can, so a merge can move it.
create or replace function "better_supabase"."billable_time_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = old."id") then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  -- restrict_violation, so an organization purge retries the table later.
  if tg_op = 'DELETE' then
    raise exception 'this entry is on an invoice; void the invoice to delete it' using errcode = '23001', hint = 'TIME_ENTRY_INVOICED';
  end if;
  if old."started_at" is distinct from new."started_at" or old."ended_at" is distinct from new."ended_at" or old."billable" is distinct from new."billable" or old."rate" is distinct from new."rate" or old."rate_currency" is distinct from new."rate_currency" or old."archived_at" is distinct from new."archived_at" then
    raise exception 'this entry is on an invoice; void the invoice to change it' using errcode = '55000', hint = 'TIME_ENTRY_INVOICED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."billable_time_guard"() from public, anon, authenticated;
create trigger bsb_billable_time_guard
  before update or delete on "better_supabase"."time_entries"
  for each row execute function "better_supabase"."billable_time_guard"();

-- Voiding an invoice releases its entries so they can be billed again.
create or replace function "better_supabase"."billable_time_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "better_supabase"."time_invoice_entries" d where d."invoice_id" = new."id";
  return new;
end;
$$;
revoke execute on function "better_supabase"."billable_time_release"() from public, anon, authenticated;
create trigger bsb_billable_time_release
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "better_supabase"."billable_time_release"();

-- Sets the hourly rate for a member, a record, both, or the organization
-- (neither), from effective_from (today by default), with what the hour costs
-- the organization (cost_amount, for project costing). The same key and day
-- replaces the rate.

create or replace function "better_supabase"."set_time_rate"(tenant uuid, rate bigint, currency text, user_id uuid default null, subject_type text default null, subject_id text default null, effective_from date default null, cost_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_time_rate.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if set_time_rate.rate is null or set_time_rate.rate < 0 then
    raise exception 'a rate is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.currency is null or set_time_rate.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.cost_amount < 0 then
    raise exception 'a cost is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if (set_time_rate.subject_type is null) <> (set_time_rate.subject_id is null) then
    raise exception 'name both subject_type and subject_id, or neither' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.subject_type is not null and not false then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'TIME_RATE_SUBJECT_INVALID';
  end if;
  if set_time_rate.user_id is not null and not exists (
    select 1 from "better_supabase"."memberships" m
    where m."organization_id" = set_time_rate.tenant and m."user_id" = set_time_rate.user_id
  ) then
    raise exception 'the user is not a member of this organization' using errcode = '22023', hint = 'TIME_RATE_MEMBER_INVALID';
  end if;
  insert into "better_supabase"."time_rates" ("tenant_id", "user_id", "subject_type", "subject_id", "rate", "currency", "effective_from", "cost_amount", "created_by")
  values (set_time_rate.tenant, set_time_rate.user_id, set_time_rate.subject_type, set_time_rate.subject_id, set_time_rate.rate, set_time_rate.currency,
    coalesce(set_time_rate.effective_from, current_date), set_time_rate.cost_amount, auth.uid())
  on conflict ("tenant_id", "user_id", "subject_type", "subject_id", "effective_from")
  do update set "rate" = excluded."rate", "currency" = excluded."currency", "cost_amount" = excluded."cost_amount", "created_by" = excluded."created_by"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) from public, anon;
grant execute on function "better_supabase"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) to authenticated, service_role;

create or replace function "better_supabase"."delete_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rates" x where x."id" = delete_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.manage'), false)) then
    raise exception 'no such rate you can change' using errcode = 'P0002', hint = 'TIME_RATE_NOT_FOUND';
  end if;
  delete from "better_supabase"."time_rates" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_time_rate"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_time_rate"(uuid) to authenticated, service_role;

-- The rate card, newest first per key. Filters narrow it to a member or a
-- record (organization-wide rates are those with neither).
create or replace function "better_supabase"."list_time_rates"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'userId', q."user_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'rate', q."rate"::text, 'currency', q."currency", 'effectiveFrom', q."effective_from", 'cost', q."cost_amount"::text, 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."subject_type" nulls first, q."subject_id" nulls first, q."user_id" nulls first, q."effective_from" desc), '[]'::jsonb)
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = list_time_rates.tenant
        and (list_time_rates.user_id is null or x."user_id" = list_time_rates.user_id)
        and (list_time_rates.subject_type is null or (x."subject_type" = list_time_rates.subject_type and x."subject_id" = list_time_rates.subject_id))
      order by x."effective_from" desc
      limit least(greatest(coalesce(list_time_rates.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rates"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_time_rates"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The rate card as a keyset page, newest effective date first (ADR 1077). Needs
-- billable_time.read. filters is { userId, subjectType, subjectId, currency
-- (each a value or a list), search (record type and id), sort (effectiveFrom,
-- rate), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_time_rates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_time_rates.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency', 'subjectType') then
      raise exception 'facet is one of currency, subjectType' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text when 'subjectType' then (coalesce(x."subject_type", ''))::text end) as v
      from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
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
      select 1 from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('effectiveFrom', 'rate') then
    raise exception 'sort is one of effectiveFrom, rate' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."rate" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate" <= (v_after ->> 0)::bigint and ((x."rate" < (v_after ->> 0)::bigint) or (x."rate" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid))))
      order by x."rate" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_time_rates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_time_rates"(uuid, jsonb) to authenticated, service_role;

-- One rate card entry, or a not-found error. Needs billable_time.read.
create or replace function "better_supabase"."get_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rates" x where x."id" = get_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.read'), false)) then
    raise exception 'time rate not found' using errcode = 'P0002', hint = 'BILLABLE_TIME_RATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_time_rate"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rate"(uuid) to authenticated, service_role;

-- The rate card entry that applies to a member's time on a record on a day:
-- member and record first, then the record, the member, the organization.
create or replace function "better_supabase"."time_rate"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, on_day date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rate.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('id', c."id", 'organizationId', c."tenant_id", 'userId', c."user_id", 'subjectType', c."subject_type", 'subjectId', c."subject_id", 'rate', c."rate"::text, 'currency', c."currency", 'effectiveFrom', c."effective_from", 'cost', c."cost_amount"::text, 'createdBy', c."created_by", 'createdAt', c."created_at") from "better_supabase"."time_rates" c
    where c."tenant_id" = time_rate.tenant
      and (c."user_id" is null or c."user_id" = time_rate.user_id)
      and (c."subject_type" is null or (c."subject_type" = time_rate.subject_type and c."subject_id" = time_rate.subject_id))
      and c."effective_from" <= coalesce(time_rate.on_day, current_date)
    order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
    limit 1
  );
end;
$$;
revoke execute on function "better_supabase"."time_rate"(uuid, uuid, text, text, date) from public, anon;
grant execute on function "better_supabase"."time_rate"(uuid, uuid, text, text, date) to authenticated, service_role;

-- What invoice_from_time would bill: the lines per currency, their totals,
-- and the billable entries no rate covers. scope: subject ({ type, id }),
-- userId, starts, ends (on started_at) and entryIds.
create or replace function "better_supabase"."unbilled_time"(tenant uuid, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(unbilled_time.scope, '{}'::jsonb);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unbilled_time.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if unbilled_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return jsonb_build_object(
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text, 'currency', l.currency, 'amount', round(l.quantity * l.rate)::bigint::text, 'entryIds', l.entry_ids, 'subjectType', l.subject_type, 'subjectId', l.subject_id, 'userId', coalesce(l.member_text, l.user_text)) order by l.currency, l.first_at), '[]'::jsonb)
      from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('amount', t.amount::text, 'currency', t.currency) order by t.currency), '[]'::jsonb)
      from (select l.currency, sum(round(l.quantity * l.rate))::bigint as amount
        from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l group by l.currency) t),
    'unrated', (select coalesce(jsonb_agg(u.id order by u.started_at), '[]'::jsonb)
      from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u where u.rate is null)
  );
end;
$$;
revoke execute on function "better_supabase"."unbilled_time"(uuid, jsonb, text) from public, anon;
grant execute on function "better_supabase"."unbilled_time"(uuid, jsonb, text) to authenticated, service_role;

-- Bills the unbilled time a scope selects on a new draft invoice. attrs go to
-- create_invoice (title, default Time; company; contact; termsDays; note); its currency
-- picks the entries in that currency, and without one the entries must share
-- one. Fails while a selected billable entry has no rate.
create or replace function "better_supabase"."invoice_from_time"(tenant uuid, attrs jsonb, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_from_time.scope, '{}'::jsonb);
  v_currency text := upper(invoice_from_time.attrs ->> 'currency');
  v_currencies text[];
  v_unrated integer;
  v_lines jsonb;
  v_entries jsonb;
  v_total bigint;
  v_invoice jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_from_time.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if invoice_from_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_from_time.tenant::text, 0));
  select count(*) filter (where u.rate is null), array_agg(distinct u.currency) filter (where u.rate is not null)
    into v_unrated, v_currencies
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u;
  if v_unrated > 0 then
    raise exception 'some billable entries have no rate; set one on the entry or the rate card' using errcode = '22023', hint = 'TIME_RATE_MISSING';
  end if;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the entries are billed in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text) order by l.first_at), '[]'::jsonb),
    coalesce(jsonb_agg(l.entry_ids), '[]'::jsonb),
    coalesce(sum(round(l.quantity * l.rate)), 0)::bigint
    into v_lines, v_entries, v_total
  from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when invoice_from_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when invoice_from_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when invoice_from_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when invoice_from_time.group_by in ('member', 'entry') then u.user_id end,
      case when invoice_from_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l
  where l.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no unbilled billable time matches' using errcode = 'P0002', hint = 'BILLABLE_TIME_EMPTY';
  end if;
  select coalesce(jsonb_agg(x.value order by x.value), '[]'::jsonb) into v_entries
  from jsonb_array_elements(v_entries) g, jsonb_array_elements(g.value) x;
  v_invoice := "better_supabase"."create_invoice"(invoice_from_time.tenant,
    (coalesce(invoice_from_time.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_from_time.attrs ->> 'title'), ''), 'Time')), v_lines);
  insert into "better_supabase"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
  select u.id, invoice_from_time.tenant, (v_invoice ->> 'id')::uuid, u.rate, u.currency, round(u.seconds)::bigint
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
  where u.id::text in (select jsonb_array_elements_text(v_entries));
  null;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'entryIds', v_entries);
end;
$$;
revoke execute on function "better_supabase"."invoice_from_time"(uuid, jsonb, jsonb, text) from public, anon;
grant execute on function "better_supabase"."invoice_from_time"(uuid, jsonb, jsonb, text) to authenticated, service_role;

-- The lines of unbilled time for invoice_from_sources: one per record and rate (or per
-- member or entry), each with its entries. Entries without a rate are left out.
-- Internal: invoices calls it with the permission already checked.
create or replace function "better_supabase"."time_lines_for_invoice"(tenant uuid, scope jsonb, group_by text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(time_lines_for_invoice.scope, '{}'::jsonb);
  v_group text := coalesce(time_lines_for_invoice.group_by, 'subject');
begin
  if v_group not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity::text, 'unitAmount', l.rate::text,
      'currency', l.currency, 'entryIds', l.entry_ids) order by l.first_at)
    from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when v_group = 'entry' then min(u.user_id::text) end as user_text,
      case when v_group = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when v_group = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = time_lines_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when v_group in ('member', 'entry') then u.user_id end,
      case when v_group = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."time_lines_for_invoice"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."time_lines_for_invoice"(uuid, jsonb, text) to service_role;

-- Marks entries billed on an invoice and returns { entryId, seconds } for each. Only
-- entries that are still unbilled are claimed; a stale list fails.
create or replace function "better_supabase"."claim_time_for_invoice"(tenant uuid, invoice uuid, entry_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_claimed jsonb;
  v_expected integer := jsonb_array_length(claim_time_for_invoice.entry_ids);
begin
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || claim_time_for_invoice.tenant::text, 0));
  with claimed as (
    insert into "better_supabase"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
    select u.id, claim_time_for_invoice.tenant, claim_time_for_invoice.invoice, u.rate, u.currency, round(u.seconds)::bigint
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = claim_time_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' is null or (x."subject_type" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'type' and x."subject_id" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'id'))
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId' is null or x."user_id" = (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId')::uuid)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts' is null or x."started_at" >= (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends' is null or x."started_at" < (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds')))) u
    where u.rate is not null
    returning "entry_id" as entry_id, "seconds" as seconds)
  select coalesce(jsonb_agg(jsonb_build_object('entryId', c.entry_id, 'seconds', c.seconds)), '[]'::jsonb) into v_claimed from claimed c;
  if jsonb_array_length(v_claimed) <> v_expected then
    raise exception 'some time entries were billed in the meantime' using errcode = '55000', hint = 'BILLABLE_TIME_STALE';
  end if;
  return v_claimed;
end;
$$;
revoke execute on function "better_supabase"."claim_time_for_invoice"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_time_for_invoice"(uuid, uuid, jsonb) to service_role;

-- The entries an invoice billed, with the rate and seconds it billed.
create or replace function "better_supabase"."list_invoiced_time"(invoice uuid, page_size integer default 500)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."invoices" x where x."id" = list_invoiced_time.invoice;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'billable_time.read'), false)) then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('entryId', q."entry_id", 'invoiceId', q."invoice_id", 'userId', q.user_id,
      'subjectType', q.subject_type, 'subjectId', q.subject_id, 'startedAt', q.started_at, 'seconds', q."seconds",
      'rate', q."rate"::text, 'currency', q."currency", 'createdAt', q."created_at") order by q.started_at, q."entry_id"), '[]'::jsonb)
    from (
      select d.*, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id, x."started_at" as started_at
      from "better_supabase"."time_invoice_entries" d join "better_supabase"."time_entries" x on x."id" = d."entry_id"
      where d."invoice_id" = list_invoiced_time.invoice
      order by x."started_at"
      limit least(greatest(coalesce(list_invoiced_time.page_size, 500), 1), 2000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_invoiced_time"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_invoiced_time"(uuid, integer) to authenticated, service_role;

-- Creates the pending charges of every active rule a trigger matches. Safe to
-- call again: one charge per rule and trigger key. trigger is completion (a
-- record completed), percent (a record reached p_percent), date (the day
-- p_day) or source (a cost on a record, with kind expense or purchase).
-- Internal: the triggers and fire_charges call it after their own check.
create or replace function "better_supabase"."generate_charges"(tenant uuid, trigger text, ref_type text default null, ref_id text default null, percent numeric default null, day date default null, kind text default null, subject_type text default null, subject_id text default null, cost_amount bigint default null, cost_currency text default null, source_user uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ids uuid[] := '{}';
  v_got uuid[];
  v_row "better_supabase"."billing_charges"%rowtype;
begin
  if generate_charges.trigger = 'completion' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'completion:' || r."ref_type" || ':' || r."ref_id",
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'completion'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'percent' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'percent:' || r."ref_type" || ':' || r."ref_id" || ':' || r."percent"::text,
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'percent'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
        and r."percent" <= generate_charges.percent
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'date' then
    -- Every occurrence up to the day, so a missed tick catches up.
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'date:' || o.occurs::date::text,
        r."subject_type", r."subject_id", r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      cross join lateral generate_series(r."due_on"::timestamp,
        case when r."recurrence" is null then r."due_on"::timestamp else generate_charges.day::timestamp end,
        case r."recurrence" when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months' when 'yearly' then interval '1 year' else interval '1 day' end) o(occurs)
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'date'
        and o.occurs::date <= generate_charges.day
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'source' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "source_user", "amount", "cost_amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'source:' || generate_charges.ref_type || ':' || generate_charges.ref_id,
        generate_charges.subject_type, generate_charges.subject_id, generate_charges.ref_type, generate_charges.ref_id, generate_charges.source_user,
        round(generate_charges.cost_amount * (10000 + r."markup_bps") / 10000.0)::bigint, generate_charges.cost_amount, generate_charges.cost_currency,
        coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'source'
        and r."kind" = generate_charges.kind
        and (r."subject_type" is null or (r."subject_type" = generate_charges.subject_type and r."subject_id" = generate_charges.subject_id))
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_ids));
end;
$$;
revoke execute on function "better_supabase"."generate_charges"(uuid, text, text, text, numeric, date, text, text, text, bigint, text, uuid) from public, anon, authenticated;

-- Fires the rules a trigger matches by hand or from an event: attrs is
-- { trigger, refType, refId, percent, day, kind, subjectType, subjectId,
-- costAmount, costCurrency, userId }. Returns the charges it created, none when
-- every charge already exists. Needs billable_time.manage.
create or replace function "better_supabase"."fire_charges"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_trigger text := fire_charges.attrs ->> 'trigger';
  v_kind text := fire_charges.attrs ->> 'kind';
  v_cost bigint;
  v_percent numeric;
  v_day date;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', fire_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to fire charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_trigger is null or v_trigger not in ('completion', 'date', 'percent', 'source') then
    raise exception 'trigger is completion, date, percent or source' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger in ('completion', 'percent', 'source') and (fire_charges.attrs ->> 'refType' is null or fire_charges.attrs ->> 'refId' is null) then
    raise exception 'name refType and refId' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger = 'percent' then
    v_percent := (fire_charges.attrs ->> 'percent')::numeric;
    if v_percent is null or v_percent <= 0 or v_percent > 100 then
      raise exception 'percent is above 0 and at most 100' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'source' then
    v_cost := (fire_charges.attrs ->> 'costAmount')::bigint;
    if v_kind is null or v_kind not in ('expense', 'purchase') or v_cost is null or v_cost < 0
      or fire_charges.attrs ->> 'costCurrency' is null or fire_charges.attrs ->> 'costCurrency' !~ '^[A-Z]{3}$' then
      raise exception 'a source needs kind expense or purchase, costAmount and costCurrency' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'date' then
    v_day := coalesce((fire_charges.attrs ->> 'day')::date, current_date);
  end if;
  return "better_supabase"."generate_charges"(fire_charges.tenant, v_trigger, fire_charges.attrs ->> 'refType', fire_charges.attrs ->> 'refId', v_percent, v_day,
    v_kind, fire_charges.attrs ->> 'subjectType', fire_charges.attrs ->> 'subjectId', v_cost, fire_charges.attrs ->> 'costCurrency',
    coalesce((fire_charges.attrs ->> 'userId')::uuid, auth.uid()));
end;
$$;
revoke execute on function "better_supabase"."fire_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."fire_charges"(uuid, jsonb) to authenticated, service_role;

-- Creates a charge rule, or changes the one rule_id names. Needs
-- billable_time.manage.
create or replace function "better_supabase"."save_charge_rule"(tenant uuid, attrs jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_old "better_supabase"."billing_charge_rules"%rowtype;
  v_row "better_supabase"."billing_charge_rules"%rowtype;
  v_a jsonb := coalesce(save_charge_rule.attrs, '{}'::jsonb);
  v_kind text;
  v_trigger text;
  v_subject_type text;
  v_subject_id text;
  v_ref_type text;
  v_ref_id text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_charge_rule.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if save_charge_rule.rule_id is not null then
    select * into v_old from "better_supabase"."billing_charge_rules" x where x."id" = save_charge_rule.rule_id and x."tenant_id" = save_charge_rule.tenant;
    if not found then
      raise exception 'no such charge rule' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
    end if;
  end if;
  v_kind := coalesce(v_a ->> 'kind', v_old."kind");
  v_trigger := coalesce(v_a ->> 'trigger', v_old."trigger");
  v_subject_type := case when v_a ? 'subjectType' then v_a ->> 'subjectType' else v_old."subject_type" end;
  v_subject_id := case when v_a ? 'subjectId' then v_a ->> 'subjectId' else v_old."subject_id" end;
  v_ref_type := case when v_a ? 'refType' then v_a ->> 'refType' else v_old."ref_type" end;
  v_ref_id := case when v_a ? 'refId' then v_a ->> 'refId' else v_old."ref_id" end;
  if v_subject_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_subject_type, v_subject_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  if v_ref_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_ref_type, v_ref_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  begin
    if save_charge_rule.rule_id is null then
      insert into "better_supabase"."billing_charge_rules" ("tenant_id", "name", "kind", "trigger", "subject_type", "subject_id", "ref_type", "ref_id", "due_on", "recurrence", "percent", "amount", "currency", "markup_bps", "description", "active", "created_by")
      values (save_charge_rule.tenant, v_a ->> 'name', v_kind, v_trigger, v_subject_type, v_subject_id, v_ref_type, v_ref_id,
        (v_a ->> 'dueOn')::date, v_a ->> 'recurrence', (v_a ->> 'percent')::numeric, (v_a ->> 'amount')::bigint, upper(v_a ->> 'currency'),
        case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, 0) end,
        v_a ->> 'description', coalesce((v_a ->> 'active')::boolean, true), auth.uid())
      returning * into v_row;
    else
      update "better_supabase"."billing_charge_rules" x set "name" = coalesce(v_a ->> 'name', x."name"), "kind" = v_kind, "trigger" = v_trigger,
        "subject_type" = v_subject_type, "subject_id" = v_subject_id, "ref_type" = v_ref_type, "ref_id" = v_ref_id,
        "due_on" = coalesce((v_a ->> 'dueOn')::date, x."due_on"), "recurrence" = case when v_a ? 'recurrence' then v_a ->> 'recurrence' else x."recurrence" end,
        "percent" = coalesce((v_a ->> 'percent')::numeric, x."percent"), "amount" = coalesce((v_a ->> 'amount')::bigint, x."amount"),
        "currency" = coalesce(upper(v_a ->> 'currency'), x."currency"), "markup_bps" = case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, x."markup_bps", 0) end,
        "description" = case when v_a ? 'description' then v_a ->> 'description' else x."description" end, "active" = coalesce((v_a ->> 'active')::boolean, x."active")
      where x."id" = save_charge_rule.rule_id
      returning * into v_row;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format then
    raise exception 'the rule is incomplete: a fixed fee needs an amount and currency and a trigger other than source, a pass-through needs trigger source, completion and percent need a record, percent a percentage, date a due day' using errcode = '22023', hint = 'CHARGE_RULE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."save_charge_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."save_charge_rule"(uuid, jsonb, uuid) to authenticated, service_role;

-- Deletes a rule that has made no charge; turn a used rule off with
-- save_charge_rule instead. Needs billable_time.manage.
create or replace function "better_supabase"."delete_charge_rule"(rule_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."billing_charge_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."billing_charge_rules" x where x."id" = delete_charge_rule.rule_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.manage'), false)) then
    raise exception 'no such charge rule you can change' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."billing_charges" y where y."rule_id" = v_row."id") then
    raise exception 'the rule has made charges; turn it off instead' using errcode = 'PT409', hint = 'CHARGE_RULE_IN_USE';
  end if;
  delete from "better_supabase"."billing_charge_rules" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_charge_rule"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_charge_rule"(uuid) to authenticated, service_role;

-- The charge rules, newest first. Needs billable_time.read.
create or replace function "better_supabase"."list_charge_rules"(tenant uuid, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charge_rules.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'name', q."name", 'kind', q."kind", 'trigger', q."trigger", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'refType', q."ref_type", 'refId', q."ref_id", 'dueOn', q."due_on", 'recurrence', q."recurrence", 'percent', q."percent"::text, 'amount', q."amount"::text, 'currency', q."currency", 'markupBps', q."markup_bps", 'description', q."description", 'active', q."active", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."created_at" desc, q."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."billing_charge_rules" x
      where x."tenant_id" = list_charge_rules.tenant
        and (list_charge_rules.subject_type is null or (x."subject_type" = list_charge_rules.subject_type and x."subject_id" = list_charge_rules.subject_id))
      order by x."created_at" desc, x."id"
      limit least(greatest(coalesce(list_charge_rules.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_charge_rules"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_charge_rules"(uuid, text, text, integer) to authenticated, service_role;

-- The charge queue, oldest first. status and a record narrow it. Needs
-- billable_time.read.
create or replace function "better_supabase"."list_charges"(tenant uuid, status text default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charges.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'ruleId', q."rule_id", 'kind', q."kind", 'triggerKey', q."trigger_key", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'sourceType', q."source_type", 'sourceId', q."source_id", 'amount', q."amount"::text, 'cost', q."cost_amount"::text, 'currency', q."currency", 'description', q."description", 'status', q."status", 'invoiceId', q."invoice_id", 'approvedBy', q."approved_by", 'approvedAt', q."approved_at", 'createdAt', q."created_at") order by q."created_at", q."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."billing_charges" x
      where x."tenant_id" = list_charges.tenant
        and (list_charges.status is null or x."status" = list_charges.status)
        and (list_charges.subject_type is null or (x."subject_type" = list_charges.subject_type and x."subject_id" = list_charges.subject_id))
      order by x."created_at", x."id"
      limit least(greatest(coalesce(list_charges.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_charges"(uuid, text, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_charges"(uuid, text, text, text, integer) to authenticated, service_role;

-- Approves pending charges for billing. Needs billable_time.approve, which
-- invoicing does not grant. A charge for a cost someone logged can't be
-- approved by that member. A charge that isn't pending fails the call.
create or replace function "better_supabase"."approve_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(approve_charges.charge_ids) x);
  v_row "better_supabase"."billing_charges"%rowtype;
  v_done uuid[] := '{}';
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', approve_charges.tenant, 'billable_time.approve'), false)) then
    raise exception 'not allowed to approve charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if coalesce(array_length(v_ids, 1), 0) = 0 then
    raise exception 'name the charges to approve' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
    select 1 from "better_supabase"."billing_charges" x where x."id" = any(v_ids) and x."tenant_id" = approve_charges.tenant and x."source_user" = auth.uid()
  ) then
    raise exception 'a member can''t approve the charge for a cost they logged' using errcode = '42501', hint = 'CHARGE_SELF_APPROVAL';
  end if;
  for v_row in
    update "better_supabase"."billing_charges" x set "status" = 'approved', "approved_by" = auth.uid(), "approved_at" = now()
    where x."id" = any(v_ids) and x."tenant_id" = approve_charges.tenant and x."status" = 'pending'
    returning *
  loop
    v_done := v_done || v_row."id";
    null;
  end loop;
  if coalesce(array_length(v_done, 1), 0) <> cardinality(v_ids) then
    raise exception 'some charges are unknown or not pending' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "better_supabase"."approve_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."approve_charges"(uuid, jsonb) to authenticated, service_role;

-- Voids pending or approved charges, which keeps them out of invoices. Needs
-- billable_time.manage.
create or replace function "better_supabase"."void_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(void_charges.charge_ids) x);
  v_done uuid[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', void_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to void charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  with changed as (
    update "better_supabase"."billing_charges" x set "status" = 'voided'
    where x."id" = any(v_ids) and x."tenant_id" = void_charges.tenant and x."status" in ('pending', 'approved')
    returning x."id")
  select coalesce(array_agg(y."id"), '{}') into v_done from changed y;
  if cardinality(v_done) <> cardinality(v_ids) then
    raise exception 'some charges are unknown, invoiced or already voided' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "better_supabase"."void_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."void_charges"(uuid, jsonb) to authenticated, service_role;

-- Bills the approved charges a scope selects on a new draft invoice, one line
-- per charge. scope: subject ({ type, id }) and chargeIds. attrs go to
-- create_invoice as for invoice_from_time. A deposit invoice made elsewhere
-- creates no charge. Needs billable_time.invoice.
create or replace function "better_supabase"."invoice_charges"(tenant uuid, attrs jsonb, scope jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_charges.scope, '{}'::jsonb);
  v_currency text := upper(invoice_charges.attrs ->> 'currency');
  v_currencies text[];
  v_lines jsonb;
  v_ids uuid[];
  v_total bigint;
  v_invoice jsonb;
  v_row "better_supabase"."billing_charges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_charges.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_charges.tenant::text, 0));
  select array_agg(distinct p.currency::text) into v_currencies from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "better_supabase"."billing_charges" x
    where x."tenant_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the charges are in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', p.description, 'quantity', 1, 'unitAmount', p.amount::text) order by p.at, p.id), '[]'::jsonb),
    coalesce(array_agg(p.id), '{}'::uuid[]), coalesce(sum(p.amount), 0)::bigint
    into v_lines, v_ids, v_total
  from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "better_supabase"."billing_charges" x
    where x."tenant_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p where p.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no approved charges match' using errcode = 'P0002', hint = 'CHARGE_EMPTY';
  end if;
  v_invoice := "better_supabase"."create_invoice"(invoice_charges.tenant,
    (coalesce(invoice_charges.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_charges.attrs ->> 'title'), ''), 'Charges')), v_lines);
  for v_row in
    update "better_supabase"."billing_charges" x set "status" = 'invoiced', "invoice_id" = (v_invoice ->> 'id')::uuid
    where x."id" = any(v_ids)
    returning *
  loop
    null;
  end loop;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'chargeIds', to_jsonb(v_ids));
end;
$$;
revoke execute on function "better_supabase"."invoice_charges"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."invoice_charges"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Voiding an invoice returns its charges to approved so they can be billed again.
create or replace function "better_supabase"."billing_charge_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update "better_supabase"."billing_charges" x set "status" = 'approved', "invoice_id" = null
  where x."invoice_id" = new."id" and x."status" = 'invoiced';
  return new;
end;
$$;
revoke execute on function "better_supabase"."billing_charge_release"() from public, anon, authenticated;
create trigger "bsb_billing_charge_release"
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "better_supabase"."billing_charge_release"();

-- The work in progress of unbilled time on as_of (today by default): the
-- finished, billable entries started on or before it that no invoice has
-- billed, per currency at the rate card's cost and at the billing rate (an
-- entry's own rate first). Entries without a cost or a rate are counted in
-- uncostedHours and unratedHours and left out of the amounts. Stock
-- consumed into production is not part of it (ADR 0144).
create or replace function "better_supabase"."wip_valuation"(tenant uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_as_of date := coalesce(wip_valuation.as_of, current_date);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', wip_valuation.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    with open as (
      select extract(epoch from x."ended_at" - x."started_at") as seconds,
        card.cost, card.currency as cost_currency,
        coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency
      from "better_supabase"."time_entries" x
      left join lateral (
        select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
        from "better_supabase"."time_rates" c
        where c."tenant_id" = x."tenant_id"
          and (c."user_id" is null or c."user_id" = x."user_id")
          and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
          and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
        order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
        limit 1
      ) card on true
      where x."tenant_id" = wip_valuation.tenant
        and x."billable" and x."ended_at" is not null and x."archived_at" is null
        and (x."started_at" at time zone 'UTC')::date <= v_as_of
        and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
    ),
    amounts as (
      select o.cost_currency as currency, round(o.seconds / 3600.0 * o.cost)::bigint as cost, 0::bigint as billable
      from open o where o.cost is not null
      union all
      select o.rate_currency, 0, round(o.seconds / 3600.0 * o.rate)::bigint
      from open o where o.rate is not null
    )
    select jsonb_build_object(
      'asOf', v_as_of,
      'hours', (select round(coalesce(sum(o.seconds), 0) / 3600.0, 2) from open o),
      'uncostedHours', (select round(coalesce(sum(o.seconds) filter (where o.cost is null), 0) / 3600.0, 2) from open o),
      'unratedHours', (select round(coalesce(sum(o.seconds) filter (where o.rate is null), 0) / 3600.0, 2) from open o),
      'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billable', t.billable::text) order by t.currency), '[]'::jsonb)
        from (select a.currency, sum(a.cost)::bigint as cost, sum(a.billable)::bigint as billable from amounts a group by a.currency) t)
    )
  );
end;
$$;
revoke execute on function "better_supabase"."wip_valuation"(uuid, date) from public, anon;
grant execute on function "better_supabase"."wip_valuation"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."time_rates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_invoice_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_invoice_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_invoice_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_invoice_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."billing_charge_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."billing_charge_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."billing_charge_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."billing_charge_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."billing_charges" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."billing_charges" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."billing_charges" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."billing_charges" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block-data billable-time
-- @bsb-hash sha256:e03d1cc092ec5ad01389ac485d7354915fad1cc6732344906a9f3d41034c5eb8
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('billable-time', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block billable-time@1 managed
-- @bsb-hash sha256:7378ffc31f46c83dbcca67aaa3327594997b28f8e7d1e5feb305dbb1538bc9a5
-- A rate card for time entries, by member, record or organization with effective dates, and draft invoices from unbilled billable time with one line per record, member or entry, in bigint minor units. Billed entries lock until the invoice is voided.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Billable time: a rate card for time entries and invoices drafted from
-- unbilled time, in bigint minor units.

create table "better_supabase"."time_rates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid,
  "subject_type" text,
  "subject_id" text,
  -- Minor units of currency per hour (ADR 0037).
  "rate" bigint not null constraint bsb_time_rates_rate_check check ("rate" >= 0),
  "currency" char(3) not null constraint bsb_time_rates_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "effective_from" date not null default current_date,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_time_rates_check check (("subject_type" is null) = ("subject_id" is null)),
  unique nulls not distinct ("tenant_id", "user_id", "subject_type", "subject_id", "effective_from")
);
-- What an hour costs the organization, in the rate's currency (project costing).
alter table "better_supabase"."time_rates" add column "cost_amount" bigint constraint bsb_time_rates_cost_amount_check check ("cost_amount" >= 0);
create index "time_rates_lookup_idx" on "better_supabase"."time_rates" ("tenant_id", "subject_type", "subject_id", "user_id", "effective_from" desc);
alter table "better_supabase"."time_rates" enable row level security;
revoke all on "better_supabase"."time_rates" from public, anon, authenticated;
grant select on "better_supabase"."time_rates" to authenticated;
grant all on "better_supabase"."time_rates" to service_role;
create policy bsb_time_rates_read on "better_supabase"."time_rates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- One row per billed time entry: the invoice and the rate it was billed at.
create table "better_supabase"."time_invoice_entries" (
  "entry_id" uuid primary key references "better_supabase"."time_entries" ("id") on delete restrict,
  "tenant_id" uuid not null,
  "invoice_id" uuid not null references "better_supabase"."invoices" ("id") on delete cascade,
  "rate" bigint not null,
  "currency" char(3) not null,
  "seconds" bigint not null,
  "created_at" timestamptz not null default now()
);
create index "time_invoice_entries_invoice_idx" on "better_supabase"."time_invoice_entries" ("invoice_id");
create index "time_invoice_entries_tenant_idx" on "better_supabase"."time_invoice_entries" ("tenant_id");
alter table "better_supabase"."time_invoice_entries" enable row level security;
revoke all on "better_supabase"."time_invoice_entries" from public, anon, authenticated;
grant select on "better_supabase"."time_invoice_entries" to authenticated;
grant all on "better_supabase"."time_invoice_entries" to service_role;
create policy bsb_time_invoice_entries_read on "better_supabase"."time_invoice_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- What to bill and when: a fixed fee on a record's completion, a date or a
-- percent complete, or a cost passed through with a markup.
create table "better_supabase"."billing_charge_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_billing_charge_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  "kind" text not null constraint bsb_billing_charge_rules_kind_check check ("kind" in ('fixed_fee', 'expense', 'purchase')),
  "trigger" text not null constraint bsb_billing_charge_rules_trigger_check check ("trigger" in ('completion', 'date', 'percent', 'source')),
  "subject_type" text,
  "subject_id" text,
  "ref_type" text,
  "ref_id" text,
  "due_on" date,
  "recurrence" text constraint bsb_billing_charge_rules_recurrence_check check ("recurrence" in ('monthly', 'quarterly', 'yearly')),
  "percent" numeric(5, 2) constraint bsb_billing_charge_rules_percent_check check ("percent" > 0 and "percent" <= 100),
  -- Minor units of a fixed fee.
  "amount" bigint constraint bsb_billing_charge_rules_amount_check check ("amount" >= 0),
  "currency" char(3) constraint bsb_billing_charge_rules_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- Basis points added to a passed-through cost: 1500 is 15 percent.
  "markup_bps" integer constraint bsb_billing_charge_rules_markup_bps_check check ("markup_bps" >= 0),
  "description" text,
  "active" boolean not null default true,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_billing_charge_rules_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_billing_charge_rules_check1 check (("ref_type" is null) = ("ref_id" is null)),
  constraint bsb_billing_charge_rules_check2 check ("recurrence" is null or "trigger" = 'date'),
  constraint bsb_billing_charge_rules_check3 check ("kind" <> 'fixed_fee' or ("amount" is not null and "currency" is not null and "trigger" <> 'source')),
  constraint bsb_billing_charge_rules_check4 check ("kind" = 'fixed_fee' or ("trigger" = 'source' and "markup_bps" is not null)),
  constraint bsb_billing_charge_rules_check5 check ("trigger" not in ('completion', 'percent') or "ref_type" is not null),
  constraint bsb_billing_charge_rules_check6 check ("trigger" <> 'percent' or "percent" is not null),
  constraint bsb_billing_charge_rules_check7 check ("trigger" <> 'date' or "due_on" is not null)
);
create index "billing_charge_rules_tenant_idx" on "better_supabase"."billing_charge_rules" ("tenant_id", "trigger") where "active";
alter table "better_supabase"."billing_charge_rules" enable row level security;
revoke all on "better_supabase"."billing_charge_rules" from public, anon, authenticated;
grant select on "better_supabase"."billing_charge_rules" to authenticated;
grant all on "better_supabase"."billing_charge_rules" to service_role;
create policy bsb_billing_charge_rules_read on "better_supabase"."billing_charge_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- The pending-charge queue. One charge per rule and trigger key, so a trigger
-- that fires twice bills once.
create table "better_supabase"."billing_charges" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rule_id" uuid not null references "better_supabase"."billing_charge_rules" ("id") on delete restrict,
  "kind" text not null,
  "trigger_key" text not null,
  "subject_type" text,
  "subject_id" text,
  "source_type" text,
  "source_id" text,
  -- The member who logged the cost; they can't approve its charge.
  "source_user" uuid,
  "amount" bigint not null constraint bsb_billing_charges_amount_check check ("amount" >= 0),
  "cost_amount" bigint constraint bsb_billing_charges_cost_amount_check check ("cost_amount" >= 0),
  "currency" char(3) not null constraint bsb_billing_charges_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "description" text not null,
  "status" text not null default 'pending' constraint bsb_billing_charges_status_check check ("status" in ('pending', 'approved', 'invoiced', 'voided')),
  "invoice_id" uuid references "better_supabase"."invoices" ("id") on delete set null,
  "approved_by" uuid,
  "approved_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("rule_id", "trigger_key"),
  constraint bsb_billing_charges_check check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_billing_charges_check1 check ("status" <> 'invoiced' or "invoice_id" is not null)
);
create index "billing_charges_queue_idx" on "better_supabase"."billing_charges" ("tenant_id", "status", "subject_type", "subject_id");
create index "billing_charges_invoice_idx" on "better_supabase"."billing_charges" ("invoice_id") where "invoice_id" is not null;
alter table "better_supabase"."billing_charges" enable row level security;
revoke all on "better_supabase"."billing_charges" from public, anon, authenticated;
grant select on "better_supabase"."billing_charges" to authenticated;
grant all on "better_supabase"."billing_charges" to service_role;
create policy bsb_billing_charges_read on "better_supabase"."billing_charges"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- A billed entry keeps what it was billed for: it can't be deleted, and its
-- time, billable flag and rate can't change until the invoice is voided. Its
-- record can, so a merge can move it.
create or replace function "better_supabase"."billable_time_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = old."id") then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  -- restrict_violation, so an organization purge retries the table later.
  if tg_op = 'DELETE' then
    raise exception 'this entry is on an invoice; void the invoice to delete it' using errcode = '23001', hint = 'TIME_ENTRY_INVOICED';
  end if;
  if old."started_at" is distinct from new."started_at" or old."ended_at" is distinct from new."ended_at" or old."billable" is distinct from new."billable" or old."rate" is distinct from new."rate" or old."rate_currency" is distinct from new."rate_currency" or old."archived_at" is distinct from new."archived_at" then
    raise exception 'this entry is on an invoice; void the invoice to change it' using errcode = '55000', hint = 'TIME_ENTRY_INVOICED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."billable_time_guard"() from public, anon, authenticated;
create trigger bsb_billable_time_guard
  before update or delete on "better_supabase"."time_entries"
  for each row execute function "better_supabase"."billable_time_guard"();

-- Voiding an invoice releases its entries so they can be billed again.
create or replace function "better_supabase"."billable_time_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "better_supabase"."time_invoice_entries" d where d."invoice_id" = new."id";
  return new;
end;
$$;
revoke execute on function "better_supabase"."billable_time_release"() from public, anon, authenticated;
create trigger bsb_billable_time_release
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "better_supabase"."billable_time_release"();

-- Sets the hourly rate for a member, a record, both, or the organization
-- (neither), from effective_from (today by default), with what the hour costs
-- the organization (cost_amount, for project costing). The same key and day
-- replaces the rate.

create or replace function "better_supabase"."set_time_rate"(tenant uuid, rate bigint, currency text, user_id uuid default null, subject_type text default null, subject_id text default null, effective_from date default null, cost_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_time_rate.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if set_time_rate.rate is null or set_time_rate.rate < 0 then
    raise exception 'a rate is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.currency is null or set_time_rate.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.cost_amount < 0 then
    raise exception 'a cost is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if (set_time_rate.subject_type is null) <> (set_time_rate.subject_id is null) then
    raise exception 'name both subject_type and subject_id, or neither' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.subject_type is not null and not false then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'TIME_RATE_SUBJECT_INVALID';
  end if;
  if set_time_rate.user_id is not null and not exists (
    select 1 from "better_supabase"."memberships" m
    where m."organization_id" = set_time_rate.tenant and m."user_id" = set_time_rate.user_id
  ) then
    raise exception 'the user is not a member of this organization' using errcode = '22023', hint = 'TIME_RATE_MEMBER_INVALID';
  end if;
  insert into "better_supabase"."time_rates" ("tenant_id", "user_id", "subject_type", "subject_id", "rate", "currency", "effective_from", "cost_amount", "created_by")
  values (set_time_rate.tenant, set_time_rate.user_id, set_time_rate.subject_type, set_time_rate.subject_id, set_time_rate.rate, set_time_rate.currency,
    coalesce(set_time_rate.effective_from, current_date), set_time_rate.cost_amount, auth.uid())
  on conflict ("tenant_id", "user_id", "subject_type", "subject_id", "effective_from")
  do update set "rate" = excluded."rate", "currency" = excluded."currency", "cost_amount" = excluded."cost_amount", "created_by" = excluded."created_by"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) from public, anon;
grant execute on function "better_supabase"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) to authenticated, service_role;

create or replace function "better_supabase"."delete_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rates" x where x."id" = delete_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.manage'), false)) then
    raise exception 'no such rate you can change' using errcode = 'P0002', hint = 'TIME_RATE_NOT_FOUND';
  end if;
  delete from "better_supabase"."time_rates" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_time_rate"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_time_rate"(uuid) to authenticated, service_role;

-- The rate card, newest first per key. Filters narrow it to a member or a
-- record (organization-wide rates are those with neither).
create or replace function "better_supabase"."list_time_rates"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'userId', q."user_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'rate', q."rate"::text, 'currency', q."currency", 'effectiveFrom', q."effective_from", 'cost', q."cost_amount"::text, 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."subject_type" nulls first, q."subject_id" nulls first, q."user_id" nulls first, q."effective_from" desc), '[]'::jsonb)
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = list_time_rates.tenant
        and (list_time_rates.user_id is null or x."user_id" = list_time_rates.user_id)
        and (list_time_rates.subject_type is null or (x."subject_type" = list_time_rates.subject_type and x."subject_id" = list_time_rates.subject_id))
      order by x."effective_from" desc
      limit least(greatest(coalesce(list_time_rates.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rates"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_time_rates"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The rate card as a keyset page, newest effective date first (ADR 1077). Needs
-- billable_time.read. filters is { userId, subjectType, subjectId, currency
-- (each a value or a list), search (record type and id), sort (effectiveFrom,
-- rate), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_time_rates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_time_rates.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency', 'subjectType') then
      raise exception 'facet is one of currency, subjectType' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text when 'subjectType' then (coalesce(x."subject_type", ''))::text end) as v
      from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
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
      select 1 from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('effectiveFrom', 'rate') then
    raise exception 'sort is one of effectiveFrom, rate' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."rate" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate" <= (v_after ->> 0)::bigint and ((x."rate" < (v_after ->> 0)::bigint) or (x."rate" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid))))
      order by x."rate" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_time_rates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_time_rates"(uuid, jsonb) to authenticated, service_role;

-- One rate card entry, or a not-found error. Needs billable_time.read.
create or replace function "better_supabase"."get_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rates" x where x."id" = get_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.read'), false)) then
    raise exception 'time rate not found' using errcode = 'P0002', hint = 'BILLABLE_TIME_RATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_time_rate"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rate"(uuid) to authenticated, service_role;

-- The rate card entry that applies to a member's time on a record on a day:
-- member and record first, then the record, the member, the organization.
create or replace function "better_supabase"."time_rate"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, on_day date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rate.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('id', c."id", 'organizationId', c."tenant_id", 'userId', c."user_id", 'subjectType', c."subject_type", 'subjectId', c."subject_id", 'rate', c."rate"::text, 'currency', c."currency", 'effectiveFrom', c."effective_from", 'cost', c."cost_amount"::text, 'createdBy', c."created_by", 'createdAt', c."created_at") from "better_supabase"."time_rates" c
    where c."tenant_id" = time_rate.tenant
      and (c."user_id" is null or c."user_id" = time_rate.user_id)
      and (c."subject_type" is null or (c."subject_type" = time_rate.subject_type and c."subject_id" = time_rate.subject_id))
      and c."effective_from" <= coalesce(time_rate.on_day, current_date)
    order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
    limit 1
  );
end;
$$;
revoke execute on function "better_supabase"."time_rate"(uuid, uuid, text, text, date) from public, anon;
grant execute on function "better_supabase"."time_rate"(uuid, uuid, text, text, date) to authenticated, service_role;

-- What invoice_from_time would bill: the lines per currency, their totals,
-- and the billable entries no rate covers. scope: subject ({ type, id }),
-- userId, starts, ends (on started_at) and entryIds.
create or replace function "better_supabase"."unbilled_time"(tenant uuid, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(unbilled_time.scope, '{}'::jsonb);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unbilled_time.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if unbilled_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return jsonb_build_object(
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text, 'currency', l.currency, 'amount', round(l.quantity * l.rate)::bigint::text, 'entryIds', l.entry_ids, 'subjectType', l.subject_type, 'subjectId', l.subject_id, 'userId', coalesce(l.member_text, l.user_text)) order by l.currency, l.first_at), '[]'::jsonb)
      from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('amount', t.amount::text, 'currency', t.currency) order by t.currency), '[]'::jsonb)
      from (select l.currency, sum(round(l.quantity * l.rate))::bigint as amount
        from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l group by l.currency) t),
    'unrated', (select coalesce(jsonb_agg(u.id order by u.started_at), '[]'::jsonb)
      from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u where u.rate is null)
  );
end;
$$;
revoke execute on function "better_supabase"."unbilled_time"(uuid, jsonb, text) from public, anon;
grant execute on function "better_supabase"."unbilled_time"(uuid, jsonb, text) to authenticated, service_role;

-- Bills the unbilled time a scope selects on a new draft invoice. attrs go to
-- create_invoice (title, default Time; company; contact; termsDays; note); its currency
-- picks the entries in that currency, and without one the entries must share
-- one. Fails while a selected billable entry has no rate.
create or replace function "better_supabase"."invoice_from_time"(tenant uuid, attrs jsonb, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_from_time.scope, '{}'::jsonb);
  v_currency text := upper(invoice_from_time.attrs ->> 'currency');
  v_currencies text[];
  v_unrated integer;
  v_lines jsonb;
  v_entries jsonb;
  v_total bigint;
  v_invoice jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_from_time.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if invoice_from_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_from_time.tenant::text, 0));
  select count(*) filter (where u.rate is null), array_agg(distinct u.currency) filter (where u.rate is not null)
    into v_unrated, v_currencies
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u;
  if v_unrated > 0 then
    raise exception 'some billable entries have no rate; set one on the entry or the rate card' using errcode = '22023', hint = 'TIME_RATE_MISSING';
  end if;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the entries are billed in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text) order by l.first_at), '[]'::jsonb),
    coalesce(jsonb_agg(l.entry_ids), '[]'::jsonb),
    coalesce(sum(round(l.quantity * l.rate)), 0)::bigint
    into v_lines, v_entries, v_total
  from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when invoice_from_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when invoice_from_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when invoice_from_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when invoice_from_time.group_by in ('member', 'entry') then u.user_id end,
      case when invoice_from_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l
  where l.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no unbilled billable time matches' using errcode = 'P0002', hint = 'BILLABLE_TIME_EMPTY';
  end if;
  select coalesce(jsonb_agg(x.value order by x.value), '[]'::jsonb) into v_entries
  from jsonb_array_elements(v_entries) g, jsonb_array_elements(g.value) x;
  v_invoice := "better_supabase"."create_invoice"(invoice_from_time.tenant,
    (coalesce(invoice_from_time.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_from_time.attrs ->> 'title'), ''), 'Time')), v_lines);
  insert into "better_supabase"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
  select u.id, invoice_from_time.tenant, (v_invoice ->> 'id')::uuid, u.rate, u.currency, round(u.seconds)::bigint
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
  where u.id::text in (select jsonb_array_elements_text(v_entries));
  perform "better_supabase".emit_event('time_entry.invoiced', jsonb_build_object('organizationId', invoice_from_time.tenant, 'invoiceId', v_invoice ->> 'id', 'entryIds', v_entries, 'currency', v_currency, 'total', v_total::text), 'invoices/' || (v_invoice ->> 'id'), (invoice_from_time.tenant::text)::text, null, 'better-supabase/billable-time');
  perform better_supabase.audit_event(
    event_type => 'time_entry.invoiced',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_invoice ->> 'id',
    summary => 'invoiced time',
    tenant => (invoice_from_time.tenant::text)::uuid,
    metadata => jsonb_build_object('organizationId', invoice_from_time.tenant, 'invoiceId', v_invoice ->> 'id', 'entryIds', v_entries, 'currency', v_currency, 'total', v_total::text)
  );
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'entryIds', v_entries);
end;
$$;
revoke execute on function "better_supabase"."invoice_from_time"(uuid, jsonb, jsonb, text) from public, anon;
grant execute on function "better_supabase"."invoice_from_time"(uuid, jsonb, jsonb, text) to authenticated, service_role;

-- The lines of unbilled time for invoice_from_sources: one per record and rate (or per
-- member or entry), each with its entries. Entries without a rate are left out.
-- Internal: invoices calls it with the permission already checked.
create or replace function "better_supabase"."time_lines_for_invoice"(tenant uuid, scope jsonb, group_by text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(time_lines_for_invoice.scope, '{}'::jsonb);
  v_group text := coalesce(time_lines_for_invoice.group_by, 'subject');
begin
  if v_group not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity::text, 'unitAmount', l.rate::text,
      'currency', l.currency, 'entryIds', l.entry_ids) order by l.first_at)
    from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when v_group = 'entry' then min(u.user_id::text) end as user_text,
      case when v_group = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when v_group = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = time_lines_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when v_group in ('member', 'entry') then u.user_id end,
      case when v_group = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."time_lines_for_invoice"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."time_lines_for_invoice"(uuid, jsonb, text) to service_role;

-- Marks entries billed on an invoice and returns { entryId, seconds } for each. Only
-- entries that are still unbilled are claimed; a stale list fails.
create or replace function "better_supabase"."claim_time_for_invoice"(tenant uuid, invoice uuid, entry_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_claimed jsonb;
  v_expected integer := jsonb_array_length(claim_time_for_invoice.entry_ids);
begin
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || claim_time_for_invoice.tenant::text, 0));
  with claimed as (
    insert into "better_supabase"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
    select u.id, claim_time_for_invoice.tenant, claim_time_for_invoice.invoice, u.rate, u.currency, round(u.seconds)::bigint
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = claim_time_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' is null or (x."subject_type" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'type' and x."subject_id" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'id'))
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId' is null or x."user_id" = (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId')::uuid)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts' is null or x."started_at" >= (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends' is null or x."started_at" < (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds')))) u
    where u.rate is not null
    returning "entry_id" as entry_id, "seconds" as seconds)
  select coalesce(jsonb_agg(jsonb_build_object('entryId', c.entry_id, 'seconds', c.seconds)), '[]'::jsonb) into v_claimed from claimed c;
  if jsonb_array_length(v_claimed) <> v_expected then
    raise exception 'some time entries were billed in the meantime' using errcode = '55000', hint = 'BILLABLE_TIME_STALE';
  end if;
  return v_claimed;
end;
$$;
revoke execute on function "better_supabase"."claim_time_for_invoice"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_time_for_invoice"(uuid, uuid, jsonb) to service_role;

-- The entries an invoice billed, with the rate and seconds it billed.
create or replace function "better_supabase"."list_invoiced_time"(invoice uuid, page_size integer default 500)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."invoices" x where x."id" = list_invoiced_time.invoice;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'billable_time.read'), false)) then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('entryId', q."entry_id", 'invoiceId', q."invoice_id", 'userId', q.user_id,
      'subjectType', q.subject_type, 'subjectId', q.subject_id, 'startedAt', q.started_at, 'seconds', q."seconds",
      'rate', q."rate"::text, 'currency', q."currency", 'createdAt', q."created_at") order by q.started_at, q."entry_id"), '[]'::jsonb)
    from (
      select d.*, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id, x."started_at" as started_at
      from "better_supabase"."time_invoice_entries" d join "better_supabase"."time_entries" x on x."id" = d."entry_id"
      where d."invoice_id" = list_invoiced_time.invoice
      order by x."started_at"
      limit least(greatest(coalesce(list_invoiced_time.page_size, 500), 1), 2000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_invoiced_time"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_invoiced_time"(uuid, integer) to authenticated, service_role;

-- Creates the pending charges of every active rule a trigger matches. Safe to
-- call again: one charge per rule and trigger key. trigger is completion (a
-- record completed), percent (a record reached p_percent), date (the day
-- p_day) or source (a cost on a record, with kind expense or purchase).
-- Internal: the triggers and fire_charges call it after their own check.
create or replace function "better_supabase"."generate_charges"(tenant uuid, trigger text, ref_type text default null, ref_id text default null, percent numeric default null, day date default null, kind text default null, subject_type text default null, subject_id text default null, cost_amount bigint default null, cost_currency text default null, source_user uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ids uuid[] := '{}';
  v_got uuid[];
  v_row "better_supabase"."billing_charges"%rowtype;
begin
  if generate_charges.trigger = 'completion' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'completion:' || r."ref_type" || ':' || r."ref_id",
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'completion'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'percent' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'percent:' || r."ref_type" || ':' || r."ref_id" || ':' || r."percent"::text,
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'percent'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
        and r."percent" <= generate_charges.percent
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'date' then
    -- Every occurrence up to the day, so a missed tick catches up.
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'date:' || o.occurs::date::text,
        r."subject_type", r."subject_id", r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      cross join lateral generate_series(r."due_on"::timestamp,
        case when r."recurrence" is null then r."due_on"::timestamp else generate_charges.day::timestamp end,
        case r."recurrence" when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months' when 'yearly' then interval '1 year' else interval '1 day' end) o(occurs)
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'date'
        and o.occurs::date <= generate_charges.day
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'source' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "source_user", "amount", "cost_amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'source:' || generate_charges.ref_type || ':' || generate_charges.ref_id,
        generate_charges.subject_type, generate_charges.subject_id, generate_charges.ref_type, generate_charges.ref_id, generate_charges.source_user,
        round(generate_charges.cost_amount * (10000 + r."markup_bps") / 10000.0)::bigint, generate_charges.cost_amount, generate_charges.cost_currency,
        coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'source'
        and r."kind" = generate_charges.kind
        and (r."subject_type" is null or (r."subject_type" = generate_charges.subject_type and r."subject_id" = generate_charges.subject_id))
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_ids));
end;
$$;
revoke execute on function "better_supabase"."generate_charges"(uuid, text, text, text, numeric, date, text, text, text, bigint, text, uuid) from public, anon, authenticated;

-- A task that completes fires its completion rules, once: the key is the same
-- when the task is reopened and completed again.
create or replace function "better_supabase"."charge_task_completed"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new."state" = 'completed' then
    perform "better_supabase"."generate_charges"(new."tenant_id", 'completion', 'task', new."id"::text);
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."charge_task_completed"() from public, anon, authenticated;
create trigger bsb_charge_task_completed
  after update on "better_supabase"."tasks"
  for each row when (old."closed_at" is null and new."closed_at" is not null)
  execute function "better_supabase"."charge_task_completed"();

create or replace function "better_supabase"."charge_project_completed"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform "better_supabase"."generate_charges"(new."tenant_id", 'completion', 'project', new."id"::text);
  return null;
end;
$$;
revoke execute on function "better_supabase"."charge_project_completed"() from public, anon, authenticated;
create trigger bsb_charge_project_completed
  after update on "better_supabase"."projects"
  for each row when (old."completed_at" is null and new."completed_at" is not null)
  execute function "better_supabase"."charge_project_completed"();

-- Fires the rules a trigger matches by hand or from an event: attrs is
-- { trigger, refType, refId, percent, day, kind, subjectType, subjectId,
-- costAmount, costCurrency, userId }. Returns the charges it created, none when
-- every charge already exists. Needs billable_time.manage.
create or replace function "better_supabase"."fire_charges"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_trigger text := fire_charges.attrs ->> 'trigger';
  v_kind text := fire_charges.attrs ->> 'kind';
  v_cost bigint;
  v_percent numeric;
  v_day date;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', fire_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to fire charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_trigger is null or v_trigger not in ('completion', 'date', 'percent', 'source') then
    raise exception 'trigger is completion, date, percent or source' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger in ('completion', 'percent', 'source') and (fire_charges.attrs ->> 'refType' is null or fire_charges.attrs ->> 'refId' is null) then
    raise exception 'name refType and refId' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger = 'percent' then
    v_percent := (fire_charges.attrs ->> 'percent')::numeric;
    if v_percent is null or v_percent <= 0 or v_percent > 100 then
      raise exception 'percent is above 0 and at most 100' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'source' then
    v_cost := (fire_charges.attrs ->> 'costAmount')::bigint;
    if v_kind is null or v_kind not in ('expense', 'purchase') or v_cost is null or v_cost < 0
      or fire_charges.attrs ->> 'costCurrency' is null or fire_charges.attrs ->> 'costCurrency' !~ '^[A-Z]{3}$' then
      raise exception 'a source needs kind expense or purchase, costAmount and costCurrency' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'date' then
    v_day := coalesce((fire_charges.attrs ->> 'day')::date, current_date);
  end if;
  return "better_supabase"."generate_charges"(fire_charges.tenant, v_trigger, fire_charges.attrs ->> 'refType', fire_charges.attrs ->> 'refId', v_percent, v_day,
    v_kind, fire_charges.attrs ->> 'subjectType', fire_charges.attrs ->> 'subjectId', v_cost, fire_charges.attrs ->> 'costCurrency',
    coalesce((fire_charges.attrs ->> 'userId')::uuid, auth.uid()));
end;
$$;
revoke execute on function "better_supabase"."fire_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."fire_charges"(uuid, jsonb) to authenticated, service_role;

-- Creates a charge rule, or changes the one rule_id names. Needs
-- billable_time.manage.
create or replace function "better_supabase"."save_charge_rule"(tenant uuid, attrs jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_old "better_supabase"."billing_charge_rules"%rowtype;
  v_row "better_supabase"."billing_charge_rules"%rowtype;
  v_a jsonb := coalesce(save_charge_rule.attrs, '{}'::jsonb);
  v_kind text;
  v_trigger text;
  v_subject_type text;
  v_subject_id text;
  v_ref_type text;
  v_ref_id text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_charge_rule.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if save_charge_rule.rule_id is not null then
    select * into v_old from "better_supabase"."billing_charge_rules" x where x."id" = save_charge_rule.rule_id and x."tenant_id" = save_charge_rule.tenant;
    if not found then
      raise exception 'no such charge rule' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
    end if;
  end if;
  v_kind := coalesce(v_a ->> 'kind', v_old."kind");
  v_trigger := coalesce(v_a ->> 'trigger', v_old."trigger");
  v_subject_type := case when v_a ? 'subjectType' then v_a ->> 'subjectType' else v_old."subject_type" end;
  v_subject_id := case when v_a ? 'subjectId' then v_a ->> 'subjectId' else v_old."subject_id" end;
  v_ref_type := case when v_a ? 'refType' then v_a ->> 'refType' else v_old."ref_type" end;
  v_ref_id := case when v_a ? 'refId' then v_a ->> 'refId' else v_old."ref_id" end;
  if v_subject_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_subject_type, v_subject_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  if v_ref_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_ref_type, v_ref_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  begin
    if save_charge_rule.rule_id is null then
      insert into "better_supabase"."billing_charge_rules" ("tenant_id", "name", "kind", "trigger", "subject_type", "subject_id", "ref_type", "ref_id", "due_on", "recurrence", "percent", "amount", "currency", "markup_bps", "description", "active", "created_by")
      values (save_charge_rule.tenant, v_a ->> 'name', v_kind, v_trigger, v_subject_type, v_subject_id, v_ref_type, v_ref_id,
        (v_a ->> 'dueOn')::date, v_a ->> 'recurrence', (v_a ->> 'percent')::numeric, (v_a ->> 'amount')::bigint, upper(v_a ->> 'currency'),
        case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, 0) end,
        v_a ->> 'description', coalesce((v_a ->> 'active')::boolean, true), auth.uid())
      returning * into v_row;
    else
      update "better_supabase"."billing_charge_rules" x set "name" = coalesce(v_a ->> 'name', x."name"), "kind" = v_kind, "trigger" = v_trigger,
        "subject_type" = v_subject_type, "subject_id" = v_subject_id, "ref_type" = v_ref_type, "ref_id" = v_ref_id,
        "due_on" = coalesce((v_a ->> 'dueOn')::date, x."due_on"), "recurrence" = case when v_a ? 'recurrence' then v_a ->> 'recurrence' else x."recurrence" end,
        "percent" = coalesce((v_a ->> 'percent')::numeric, x."percent"), "amount" = coalesce((v_a ->> 'amount')::bigint, x."amount"),
        "currency" = coalesce(upper(v_a ->> 'currency'), x."currency"), "markup_bps" = case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, x."markup_bps", 0) end,
        "description" = case when v_a ? 'description' then v_a ->> 'description' else x."description" end, "active" = coalesce((v_a ->> 'active')::boolean, x."active")
      where x."id" = save_charge_rule.rule_id
      returning * into v_row;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format then
    raise exception 'the rule is incomplete: a fixed fee needs an amount and currency and a trigger other than source, a pass-through needs trigger source, completion and percent need a record, percent a percentage, date a due day' using errcode = '22023', hint = 'CHARGE_RULE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."save_charge_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."save_charge_rule"(uuid, jsonb, uuid) to authenticated, service_role;

-- Deletes a rule that has made no charge; turn a used rule off with
-- save_charge_rule instead. Needs billable_time.manage.
create or replace function "better_supabase"."delete_charge_rule"(rule_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."billing_charge_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."billing_charge_rules" x where x."id" = delete_charge_rule.rule_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.manage'), false)) then
    raise exception 'no such charge rule you can change' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."billing_charges" y where y."rule_id" = v_row."id") then
    raise exception 'the rule has made charges; turn it off instead' using errcode = 'PT409', hint = 'CHARGE_RULE_IN_USE';
  end if;
  delete from "better_supabase"."billing_charge_rules" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_charge_rule"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_charge_rule"(uuid) to authenticated, service_role;

-- The charge rules, newest first. Needs billable_time.read.
create or replace function "better_supabase"."list_charge_rules"(tenant uuid, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charge_rules.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'name', q."name", 'kind', q."kind", 'trigger', q."trigger", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'refType', q."ref_type", 'refId', q."ref_id", 'dueOn', q."due_on", 'recurrence', q."recurrence", 'percent', q."percent"::text, 'amount', q."amount"::text, 'currency', q."currency", 'markupBps', q."markup_bps", 'description', q."description", 'active', q."active", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."created_at" desc, q."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."billing_charge_rules" x
      where x."tenant_id" = list_charge_rules.tenant
        and (list_charge_rules.subject_type is null or (x."subject_type" = list_charge_rules.subject_type and x."subject_id" = list_charge_rules.subject_id))
      order by x."created_at" desc, x."id"
      limit least(greatest(coalesce(list_charge_rules.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_charge_rules"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_charge_rules"(uuid, text, text, integer) to authenticated, service_role;

-- The charge queue, oldest first. status and a record narrow it. Needs
-- billable_time.read.
create or replace function "better_supabase"."list_charges"(tenant uuid, status text default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charges.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'ruleId', q."rule_id", 'kind', q."kind", 'triggerKey', q."trigger_key", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'sourceType', q."source_type", 'sourceId', q."source_id", 'amount', q."amount"::text, 'cost', q."cost_amount"::text, 'currency', q."currency", 'description', q."description", 'status', q."status", 'invoiceId', q."invoice_id", 'approvedBy', q."approved_by", 'approvedAt', q."approved_at", 'createdAt', q."created_at") order by q."created_at", q."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."billing_charges" x
      where x."tenant_id" = list_charges.tenant
        and (list_charges.status is null or x."status" = list_charges.status)
        and (list_charges.subject_type is null or (x."subject_type" = list_charges.subject_type and x."subject_id" = list_charges.subject_id))
      order by x."created_at", x."id"
      limit least(greatest(coalesce(list_charges.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_charges"(uuid, text, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_charges"(uuid, text, text, text, integer) to authenticated, service_role;

-- Approves pending charges for billing. Needs billable_time.approve, which
-- invoicing does not grant. A charge for a cost someone logged can't be
-- approved by that member. A charge that isn't pending fails the call.
create or replace function "better_supabase"."approve_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(approve_charges.charge_ids) x);
  v_row "better_supabase"."billing_charges"%rowtype;
  v_done uuid[] := '{}';
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', approve_charges.tenant, 'billable_time.approve'), false)) then
    raise exception 'not allowed to approve charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if coalesce(array_length(v_ids, 1), 0) = 0 then
    raise exception 'name the charges to approve' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
    select 1 from "better_supabase"."billing_charges" x where x."id" = any(v_ids) and x."tenant_id" = approve_charges.tenant and x."source_user" = auth.uid()
  ) then
    raise exception 'a member can''t approve the charge for a cost they logged' using errcode = '42501', hint = 'CHARGE_SELF_APPROVAL';
  end if;
  for v_row in
    update "better_supabase"."billing_charges" x set "status" = 'approved', "approved_by" = auth.uid(), "approved_at" = now()
    where x."id" = any(v_ids) and x."tenant_id" = approve_charges.tenant and x."status" = 'pending'
    returning *
  loop
    v_done := v_done || v_row."id";
    perform "better_supabase".emit_event('billing_charge.approved', jsonb_build_object('organizationId', v_row."tenant_id", 'chargeId', v_row."id", 'ruleId', v_row."rule_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'invoiceId', v_row."invoice_id"), 'charges/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/billable-time');
  perform better_supabase.audit_event(
    event_type => 'billing_charge.approved',
    category => 'billing',
    target_type => 'billing_charge',
    record_id => v_row."id"::text,
    summary => 'approved a charge',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'chargeId', v_row."id", 'ruleId', v_row."rule_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'invoiceId', v_row."invoice_id")
  );
  end loop;
  if coalesce(array_length(v_done, 1), 0) <> cardinality(v_ids) then
    raise exception 'some charges are unknown or not pending' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "better_supabase"."approve_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."approve_charges"(uuid, jsonb) to authenticated, service_role;

-- Voids pending or approved charges, which keeps them out of invoices. Needs
-- billable_time.manage.
create or replace function "better_supabase"."void_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(void_charges.charge_ids) x);
  v_done uuid[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', void_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to void charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  with changed as (
    update "better_supabase"."billing_charges" x set "status" = 'voided'
    where x."id" = any(v_ids) and x."tenant_id" = void_charges.tenant and x."status" in ('pending', 'approved')
    returning x."id")
  select coalesce(array_agg(y."id"), '{}') into v_done from changed y;
  if cardinality(v_done) <> cardinality(v_ids) then
    raise exception 'some charges are unknown, invoiced or already voided' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "better_supabase"."void_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."void_charges"(uuid, jsonb) to authenticated, service_role;

-- Bills the approved charges a scope selects on a new draft invoice, one line
-- per charge. scope: subject ({ type, id }) and chargeIds. attrs go to
-- create_invoice as for invoice_from_time. A deposit invoice made elsewhere
-- creates no charge. Needs billable_time.invoice.
create or replace function "better_supabase"."invoice_charges"(tenant uuid, attrs jsonb, scope jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_charges.scope, '{}'::jsonb);
  v_currency text := upper(invoice_charges.attrs ->> 'currency');
  v_currencies text[];
  v_lines jsonb;
  v_ids uuid[];
  v_total bigint;
  v_invoice jsonb;
  v_row "better_supabase"."billing_charges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_charges.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_charges.tenant::text, 0));
  select array_agg(distinct p.currency::text) into v_currencies from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "better_supabase"."billing_charges" x
    where x."tenant_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the charges are in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', p.description, 'quantity', 1, 'unitAmount', p.amount::text) order by p.at, p.id), '[]'::jsonb),
    coalesce(array_agg(p.id), '{}'::uuid[]), coalesce(sum(p.amount), 0)::bigint
    into v_lines, v_ids, v_total
  from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "better_supabase"."billing_charges" x
    where x."tenant_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p where p.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no approved charges match' using errcode = 'P0002', hint = 'CHARGE_EMPTY';
  end if;
  v_invoice := "better_supabase"."create_invoice"(invoice_charges.tenant,
    (coalesce(invoice_charges.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_charges.attrs ->> 'title'), ''), 'Charges')), v_lines);
  for v_row in
    update "better_supabase"."billing_charges" x set "status" = 'invoiced', "invoice_id" = (v_invoice ->> 'id')::uuid
    where x."id" = any(v_ids)
    returning *
  loop
    perform "better_supabase".emit_event('billing_charge.invoiced', jsonb_build_object('organizationId', v_row."tenant_id", 'chargeId', v_row."id", 'ruleId', v_row."rule_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'invoiceId', v_row."invoice_id"), 'charges/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/billable-time');
  perform better_supabase.audit_event(
    event_type => 'billing_charge.invoiced',
    category => 'billing',
    target_type => 'billing_charge',
    record_id => v_row."id"::text,
    summary => 'invoiced a charge',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'chargeId', v_row."id", 'ruleId', v_row."rule_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'amount', v_row."amount"::text, 'currency', v_row."currency", 'invoiceId', v_row."invoice_id")
  );
  end loop;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'chargeIds', to_jsonb(v_ids));
end;
$$;
revoke execute on function "better_supabase"."invoice_charges"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."invoice_charges"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Voiding an invoice returns its charges to approved so they can be billed again.
create or replace function "better_supabase"."billing_charge_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update "better_supabase"."billing_charges" x set "status" = 'approved', "invoice_id" = null
  where x."invoice_id" = new."id" and x."status" = 'invoiced';
  return new;
end;
$$;
revoke execute on function "better_supabase"."billing_charge_release"() from public, anon, authenticated;
create trigger "bsb_billing_charge_release"
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "better_supabase"."billing_charge_release"();

-- What a project cost and earned, per currency: its time at the rate card's
-- cost (on the project and its work items), the time billed on invoices at
-- the billed rate (left out when the invoice's booked revenue is already on
-- the project dimension) and, with accounting, the posted expense and income
-- lines on its project dimension (expense claims and purchase bills). The margin is
-- the billed time and income less the time cost and expenses; budget use
-- compares the hours and, in the budget's currency, the cost to the budget.
create or replace function "better_supabase"."project_costs"(project_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_project "better_supabase"."projects"%rowtype;
  v_result jsonb;
begin
  select * into v_project from "better_supabase"."projects" x where x."id" = project_costs.project_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_project."tenant_id", 'billable_time.read'), false)) then
    raise exception 'project not found' using errcode = 'P0002', hint = 'TASK_PROJECT_NOT_FOUND';
  end if;
  with spent as (
    select extract(epoch from x."ended_at" - x."started_at") as seconds, card.cost, card.currency,
      d."rate" as billed_rate, d."currency"::text as billed_currency, d."seconds" as billed_seconds
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."cost_amount" as cost, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on true
    left join "better_supabase"."time_invoice_entries" d on d."entry_id" = x."id"
      and not exists (
        select 1 from "better_supabase"."accounting_entries" n
        join "better_supabase"."accounting_entry_lines" l on l."entry_id" = n."id"
        join "better_supabase"."accounting_accounts" a on a."id" = l."account_id"
        where n."tenant_id" = v_project."tenant_id"
          and n."source_type" = 'invoice' and n."source_id" = d."invoice_id"::text
          and n."status" in ('posted', 'reversed')
          and a."type" = 'income'
          and l."dimensions" ->> 'project' = v_project."id"::text
      )
    where x."tenant_id" = v_project."tenant_id"
      and x."ended_at" is not null and x."archived_at" is null
      and ((x."subject_type" = 'project' and x."subject_id" = v_project."id"::text) or (x."subject_type" = 'task' and x."subject_id" in (
        select y."id"::text from "better_supabase"."tasks" y where y."project_id" = v_project."id"
      )))
  ),
  totals as (
    select u.currency, sum(u.time_cost)::bigint as time_cost, sum(u.billed)::bigint as billed,
      sum(u.expenses)::bigint as expenses, sum(u.income)::bigint as income
    from (
      select s.currency, round(s.seconds / 3600.0 * s.cost)::bigint as time_cost, 0::bigint as billed, 0::bigint as expenses, 0::bigint as income
      from spent s where s.cost is not null
      union all
      select s.billed_currency, 0, round(s.billed_seconds / 3600.0 * s.billed_rate)::bigint, 0, 0
      from spent s where s.billed_rate is not null
      union all
      select q.currency, 0, 0, q.expenses, q.income from (select l."currency"::text as currency,
        coalesce(sum(l."debit" - l."credit") filter (where a."type" = 'expense'), 0)::bigint as expenses,
        coalesce(sum(l."credit" - l."debit") filter (where a."type" = 'income'), 0)::bigint as income
      from "better_supabase"."accounting_entry_lines" l
      join "better_supabase"."accounting_entries" n on n."id" = l."entry_id"
      join "better_supabase"."accounting_accounts" a on a."id" = l."account_id"
      where l."tenant_id" = v_project."tenant_id"
        and n."status" in ('posted', 'reversed')
        and l."dimensions" ->> 'project' = v_project."id"::text
      group by l."currency") q
    ) u
    group by u.currency
  )
  select jsonb_build_object(
    'projectId', v_project."id",
    'organizationId', v_project."tenant_id",
    'hours', (select round(coalesce(sum(s.seconds), 0) / 3600.0, 2) from spent s),
    'uncostedHours', (select round(coalesce(sum(s.seconds) filter (where s.cost is null), 0) / 3600.0, 2) from spent s),
    'budgetAmount', v_project."budget_amount"::text,
    'budgetCurrency', v_project."budget_currency",
    'budgetHours', v_project."budget_hours",
    'totals', (
      select coalesce(jsonb_agg(jsonb_build_object(
          'currency', t.currency,
          'timeCost', t.time_cost::text,
          'billed', t.billed::text,
          'expenses', t.expenses::text,
          'income', t.income::text,
          'margin', (t.billed + t.income - t.time_cost - t.expenses)::text
        ) order by t.currency), '[]'::jsonb)
      from totals t))
  into v_result;
  return v_result;
end;
$$;
revoke execute on function "better_supabase"."project_costs"(uuid) from public, anon;
grant execute on function "better_supabase"."project_costs"(uuid) to authenticated, service_role;

-- The work in progress of unbilled time on as_of (today by default): the
-- finished, billable entries started on or before it that no invoice has
-- billed, per currency at the rate card's cost and at the billing rate (an
-- entry's own rate first). Entries without a cost or a rate are counted in
-- uncostedHours and unratedHours and left out of the amounts. Stock
-- consumed into production is not part of it (ADR 0144).
create or replace function "better_supabase"."wip_valuation"(tenant uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_as_of date := coalesce(wip_valuation.as_of, current_date);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', wip_valuation.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    with open as (
      select extract(epoch from x."ended_at" - x."started_at") as seconds,
        card.cost, card.currency as cost_currency,
        coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency
      from "better_supabase"."time_entries" x
      left join lateral (
        select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
        from "better_supabase"."time_rates" c
        where c."tenant_id" = x."tenant_id"
          and (c."user_id" is null or c."user_id" = x."user_id")
          and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
          and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
        order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
        limit 1
      ) card on true
      where x."tenant_id" = wip_valuation.tenant
        and x."billable" and x."ended_at" is not null and x."archived_at" is null
        and (x."started_at" at time zone 'UTC')::date <= v_as_of
        and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
    ),
    amounts as (
      select o.cost_currency as currency, round(o.seconds / 3600.0 * o.cost)::bigint as cost, 0::bigint as billable
      from open o where o.cost is not null
      union all
      select o.rate_currency, 0, round(o.seconds / 3600.0 * o.rate)::bigint
      from open o where o.rate is not null
    )
    select jsonb_build_object(
      'asOf', v_as_of,
      'hours', (select round(coalesce(sum(o.seconds), 0) / 3600.0, 2) from open o),
      'uncostedHours', (select round(coalesce(sum(o.seconds) filter (where o.cost is null), 0) / 3600.0, 2) from open o),
      'unratedHours', (select round(coalesce(sum(o.seconds) filter (where o.rate is null), 0) / 3600.0, 2) from open o),
      'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billable', t.billable::text) order by t.currency), '[]'::jsonb)
        from (select a.currency, sum(a.cost)::bigint as cost, sum(a.billable)::bigint as billable from amounts a group by a.currency) t)
    )
  );
end;
$$;
revoke execute on function "better_supabase"."wip_valuation"(uuid, date) from public, anon;
grant execute on function "better_supabase"."wip_valuation"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."time_rates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_invoice_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_invoice_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_invoice_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_invoice_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."billing_charge_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."billing_charge_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."billing_charge_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."billing_charge_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."billing_charges" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."billing_charges" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."billing_charges" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."billing_charges" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.time_rates deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"time_rate","event_prefix":"time_rate"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.billing_charge_rules deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"billing_charge_rule","event_prefix":"billing_charge_rule"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.billing_charges deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"billing_charge","event_prefix":"billing_charge"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block-data billable-time
-- @bsb-hash sha256:e03d1cc092ec5ad01389ac485d7354915fad1cc6732344906a9f3d41034c5eb8
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('billable-time', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block billable-time@1 managed
-- @bsb-hash sha256:aec352a2c6c7631b8f397219027a2d7719835d6edeb114b0df3db2dce95d5ed1
-- A rate card for time entries, by member, record or organization with effective dates, and draft invoices from unbilled billable time with one line per record, member or entry, in bigint minor units. Billed entries lock until the invoice is voided.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Billable time: a rate card for time entries and invoices drafted from
-- unbilled time, in bigint minor units.

create table "app_private"."time_rates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid,
  "subject_type" text,
  "subject_id" text,
  -- Minor units of currency per hour (ADR 0037).
  "rate" bigint not null constraint bsb_time_rates_rate_check check ("rate" >= 0),
  "currency" char(3) not null constraint bsb_time_rates_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "effective_from" date not null default current_date,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_time_rates_check check (("subject_type" is null) = ("subject_id" is null)),
  unique nulls not distinct ("tenant_id", "user_id", "subject_type", "subject_id", "effective_from")
);
-- What an hour costs the organization, in the rate's currency (project costing).
alter table "app_private"."time_rates" add column "cost_amount" bigint constraint bsb_time_rates_cost_amount_check check ("cost_amount" >= 0);
create index "time_rates_lookup_idx" on "app_private"."time_rates" ("tenant_id", "subject_type", "subject_id", "user_id", "effective_from" desc);
alter table "app_private"."time_rates" enable row level security;
revoke all on "app_private"."time_rates" from public, anon, authenticated;
grant select on "app_private"."time_rates" to authenticated;
grant all on "app_private"."time_rates" to service_role;
create policy bsb_time_rates_read on "app_private"."time_rates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- One row per billed time entry: the invoice and the rate it was billed at.
create table "app_private"."time_invoice_entries" (
  "entry_id" uuid primary key references "better_supabase"."time_entries" ("id") on delete restrict,
  "tenant_id" uuid not null,
  "invoice_id" uuid not null references "better_supabase"."invoices" ("id") on delete cascade,
  "rate" bigint not null,
  "currency" char(3) not null,
  "seconds" bigint not null,
  "created_at" timestamptz not null default now()
);
create index "time_invoice_entries_invoice_idx" on "app_private"."time_invoice_entries" ("invoice_id");
create index "time_invoice_entries_tenant_idx" on "app_private"."time_invoice_entries" ("tenant_id");
alter table "app_private"."time_invoice_entries" enable row level security;
revoke all on "app_private"."time_invoice_entries" from public, anon, authenticated;
grant select on "app_private"."time_invoice_entries" to authenticated;
grant all on "app_private"."time_invoice_entries" to service_role;
create policy bsb_time_invoice_entries_read on "app_private"."time_invoice_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- What to bill and when: a fixed fee on a record's completion, a date or a
-- percent complete, or a cost passed through with a markup.
create table "app_private"."billing_charge_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_billing_charge_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  "kind" text not null constraint bsb_billing_charge_rules_kind_check check ("kind" in ('fixed_fee', 'expense', 'purchase')),
  "trigger" text not null constraint bsb_billing_charge_rules_trigger_check check ("trigger" in ('completion', 'date', 'percent', 'source')),
  "subject_type" text,
  "subject_id" text,
  "ref_type" text,
  "ref_id" text,
  "due_on" date,
  "recurrence" text constraint bsb_billing_charge_rules_recurrence_check check ("recurrence" in ('monthly', 'quarterly', 'yearly')),
  "percent" numeric(5, 2) constraint bsb_billing_charge_rules_percent_check check ("percent" > 0 and "percent" <= 100),
  -- Minor units of a fixed fee.
  "amount" bigint constraint bsb_billing_charge_rules_amount_check check ("amount" >= 0),
  "currency" char(3) constraint bsb_billing_charge_rules_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- Basis points added to a passed-through cost: 1500 is 15 percent.
  "markup_bps" integer constraint bsb_billing_charge_rules_markup_bps_check check ("markup_bps" >= 0),
  "description" text,
  "active" boolean not null default true,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_billing_charge_rules_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_billing_charge_rules_check1 check (("ref_type" is null) = ("ref_id" is null)),
  constraint bsb_billing_charge_rules_check2 check ("recurrence" is null or "trigger" = 'date'),
  constraint bsb_billing_charge_rules_check3 check ("kind" <> 'fixed_fee' or ("amount" is not null and "currency" is not null and "trigger" <> 'source')),
  constraint bsb_billing_charge_rules_check4 check ("kind" = 'fixed_fee' or ("trigger" = 'source' and "markup_bps" is not null)),
  constraint bsb_billing_charge_rules_check5 check ("trigger" not in ('completion', 'percent') or "ref_type" is not null),
  constraint bsb_billing_charge_rules_check6 check ("trigger" <> 'percent' or "percent" is not null),
  constraint bsb_billing_charge_rules_check7 check ("trigger" <> 'date' or "due_on" is not null)
);
create index "billing_charge_rules_tenant_idx" on "app_private"."billing_charge_rules" ("tenant_id", "trigger") where "active";
alter table "app_private"."billing_charge_rules" enable row level security;
revoke all on "app_private"."billing_charge_rules" from public, anon, authenticated;
grant select on "app_private"."billing_charge_rules" to authenticated;
grant all on "app_private"."billing_charge_rules" to service_role;
create policy bsb_billing_charge_rules_read on "app_private"."billing_charge_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- The pending-charge queue. One charge per rule and trigger key, so a trigger
-- that fires twice bills once.
create table "app_private"."billing_charges" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rule_id" uuid not null references "app_private"."billing_charge_rules" ("id") on delete restrict,
  "kind" text not null,
  "trigger_key" text not null,
  "subject_type" text,
  "subject_id" text,
  "source_type" text,
  "source_id" text,
  -- The member who logged the cost; they can't approve its charge.
  "source_user" uuid,
  "amount" bigint not null constraint bsb_billing_charges_amount_check check ("amount" >= 0),
  "cost_amount" bigint constraint bsb_billing_charges_cost_amount_check check ("cost_amount" >= 0),
  "currency" char(3) not null constraint bsb_billing_charges_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "description" text not null,
  "status" text not null default 'pending' constraint bsb_billing_charges_status_check check ("status" in ('pending', 'approved', 'invoiced', 'voided')),
  "invoice_id" uuid references "better_supabase"."invoices" ("id") on delete set null,
  "approved_by" uuid,
  "approved_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("rule_id", "trigger_key"),
  constraint bsb_billing_charges_check check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_billing_charges_check1 check ("status" <> 'invoiced' or "invoice_id" is not null)
);
create index "billing_charges_queue_idx" on "app_private"."billing_charges" ("tenant_id", "status", "subject_type", "subject_id");
create index "billing_charges_invoice_idx" on "app_private"."billing_charges" ("invoice_id") where "invoice_id" is not null;
alter table "app_private"."billing_charges" enable row level security;
revoke all on "app_private"."billing_charges" from public, anon, authenticated;
grant select on "app_private"."billing_charges" to authenticated;
grant all on "app_private"."billing_charges" to service_role;
create policy bsb_billing_charges_read on "app_private"."billing_charges"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- A billed entry keeps what it was billed for: it can't be deleted, and its
-- time, billable flag and rate can't change until the invoice is voided. Its
-- record can, so a merge can move it.
create or replace function "app_private"."billable_time_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "app_private"."time_invoice_entries" d where d."entry_id" = old."id") then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  -- restrict_violation, so an organization purge retries the table later.
  if tg_op = 'DELETE' then
    raise exception 'this entry is on an invoice; void the invoice to delete it' using errcode = '23001', hint = 'TIME_ENTRY_INVOICED';
  end if;
  if old."started_at" is distinct from new."started_at" or old."ended_at" is distinct from new."ended_at" or old."billable" is distinct from new."billable" or old."rate" is distinct from new."rate" or old."rate_currency" is distinct from new."rate_currency" or old."archived_at" is distinct from new."archived_at" then
    raise exception 'this entry is on an invoice; void the invoice to change it' using errcode = '55000', hint = 'TIME_ENTRY_INVOICED';
  end if;
  return new;
end;
$$;
revoke execute on function "app_private"."billable_time_guard"() from public, anon, authenticated;
create trigger bsb_billable_time_guard
  before update or delete on "better_supabase"."time_entries"
  for each row execute function "app_private"."billable_time_guard"();

-- Voiding an invoice releases its entries so they can be billed again.
create or replace function "app_private"."billable_time_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "app_private"."time_invoice_entries" d where d."invoice_id" = new."id";
  return new;
end;
$$;
revoke execute on function "app_private"."billable_time_release"() from public, anon, authenticated;
create trigger bsb_billable_time_release
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "app_private"."billable_time_release"();

-- Sets the hourly rate for a member, a record, both, or the organization
-- (neither), from effective_from (today by default), with what the hour costs
-- the organization (cost_amount, for project costing). The same key and day
-- replaces the rate.

create or replace function "app_private"."set_time_rate"(tenant uuid, rate bigint, currency text, user_id uuid default null, subject_type text default null, subject_id text default null, effective_from date default null, cost_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_time_rate.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if set_time_rate.rate is null or set_time_rate.rate < 0 then
    raise exception 'a rate is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.currency is null or set_time_rate.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.cost_amount < 0 then
    raise exception 'a cost is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if (set_time_rate.subject_type is null) <> (set_time_rate.subject_id is null) then
    raise exception 'name both subject_type and subject_id, or neither' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.subject_type is not null and not false then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'TIME_RATE_SUBJECT_INVALID';
  end if;
  if set_time_rate.user_id is not null and not exists (
    select 1 from "better_supabase"."memberships" m
    where m."organization_id" = set_time_rate.tenant and m."user_id" = set_time_rate.user_id
  ) then
    raise exception 'the user is not a member of this organization' using errcode = '22023', hint = 'TIME_RATE_MEMBER_INVALID';
  end if;
  insert into "app_private"."time_rates" ("tenant_id", "user_id", "subject_type", "subject_id", "rate", "currency", "effective_from", "cost_amount", "created_by")
  values (set_time_rate.tenant, set_time_rate.user_id, set_time_rate.subject_type, set_time_rate.subject_id, set_time_rate.rate, set_time_rate.currency,
    coalesce(set_time_rate.effective_from, current_date), set_time_rate.cost_amount, auth.uid())
  on conflict ("tenant_id", "user_id", "subject_type", "subject_id", "effective_from")
  do update set "rate" = excluded."rate", "currency" = excluded."currency", "cost_amount" = excluded."cost_amount", "created_by" = excluded."created_by"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) from public, anon;
grant execute on function "app_private"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) to authenticated, service_role;

create or replace function "app_private"."delete_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."time_rates" x where x."id" = delete_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.manage'), false)) then
    raise exception 'no such rate you can change' using errcode = 'P0002', hint = 'TIME_RATE_NOT_FOUND';
  end if;
  delete from "app_private"."time_rates" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."delete_time_rate"(uuid) from public, anon;
grant execute on function "app_private"."delete_time_rate"(uuid) to authenticated, service_role;

-- The rate card, newest first per key. Filters narrow it to a member or a
-- record (organization-wide rates are those with neither).
create or replace function "app_private"."list_time_rates"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'userId', q."user_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'rate', q."rate"::text, 'currency', q."currency", 'effectiveFrom', q."effective_from", 'cost', q."cost_amount"::text, 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."subject_type" nulls first, q."subject_id" nulls first, q."user_id" nulls first, q."effective_from" desc), '[]'::jsonb)
    from (
      select * from "app_private"."time_rates" x
      where x."tenant_id" = list_time_rates.tenant
        and (list_time_rates.user_id is null or x."user_id" = list_time_rates.user_id)
        and (list_time_rates.subject_type is null or (x."subject_type" = list_time_rates.subject_type and x."subject_id" = list_time_rates.subject_id))
      order by x."effective_from" desc
      limit least(greatest(coalesce(list_time_rates.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "app_private"."list_time_rates"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "app_private"."list_time_rates"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The rate card as a keyset page, newest effective date first (ADR 1077). Needs
-- billable_time.read. filters is { userId, subjectType, subjectId, currency
-- (each a value or a list), search (record type and id), sort (effectiveFrom,
-- rate), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "app_private"."page_time_rates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_time_rates.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency', 'subjectType') then
      raise exception 'facet is one of currency, subjectType' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text when 'subjectType' then (coalesce(x."subject_type", ''))::text end) as v
      from "app_private"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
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
      select 1 from "app_private"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('effectiveFrom', 'rate') then
    raise exception 'sort is one of effectiveFrom, rate' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "app_private"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "app_private"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "app_private"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "app_private"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "app_private"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."rate" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "app_private"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate" <= (v_after ->> 0)::bigint and ((x."rate" < (v_after ->> 0)::bigint) or (x."rate" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid))))
      order by x."rate" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_time_rates"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_time_rates"(uuid, jsonb) to authenticated, service_role;

-- One rate card entry, or a not-found error. Needs billable_time.read.
create or replace function "app_private"."get_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."time_rates"%rowtype;
begin
  select * into v_row from "app_private"."time_rates" x where x."id" = get_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.read'), false)) then
    raise exception 'time rate not found' using errcode = 'P0002', hint = 'BILLABLE_TIME_RATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."get_time_rate"(uuid) from public, anon;
grant execute on function "app_private"."get_time_rate"(uuid) to authenticated, service_role;

-- The rate card entry that applies to a member's time on a record on a day:
-- member and record first, then the record, the member, the organization.
create or replace function "app_private"."time_rate"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, on_day date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rate.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('id', c."id", 'organizationId', c."tenant_id", 'userId', c."user_id", 'subjectType', c."subject_type", 'subjectId', c."subject_id", 'rate', c."rate"::text, 'currency', c."currency", 'effectiveFrom', c."effective_from", 'cost', c."cost_amount"::text, 'createdBy', c."created_by", 'createdAt', c."created_at") from "app_private"."time_rates" c
    where c."tenant_id" = time_rate.tenant
      and (c."user_id" is null or c."user_id" = time_rate.user_id)
      and (c."subject_type" is null or (c."subject_type" = time_rate.subject_type and c."subject_id" = time_rate.subject_id))
      and c."effective_from" <= coalesce(time_rate.on_day, current_date)
    order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
    limit 1
  );
end;
$$;
revoke execute on function "app_private"."time_rate"(uuid, uuid, text, text, date) from public, anon;
grant execute on function "app_private"."time_rate"(uuid, uuid, text, text, date) to authenticated, service_role;

-- What invoice_from_time would bill: the lines per currency, their totals,
-- and the billable entries no rate covers. scope: subject ({ type, id }),
-- userId, starts, ends (on started_at) and entryIds.
create or replace function "app_private"."unbilled_time"(tenant uuid, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(unbilled_time.scope, '{}'::jsonb);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unbilled_time.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if unbilled_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return jsonb_build_object(
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text, 'currency', l.currency, 'amount', round(l.quantity * l.rate)::bigint::text, 'entryIds', l.entry_ids, 'subjectType', l.subject_type, 'subjectId', l.subject_id, 'userId', coalesce(l.member_text, l.user_text)) order by l.currency, l.first_at), '[]'::jsonb)
      from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "app_private"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "app_private"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('amount', t.amount::text, 'currency', t.currency) order by t.currency), '[]'::jsonb)
      from (select l.currency, sum(round(l.quantity * l.rate))::bigint as amount
        from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "app_private"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "app_private"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l group by l.currency) t),
    'unrated', (select coalesce(jsonb_agg(u.id order by u.started_at), '[]'::jsonb)
      from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "app_private"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "app_private"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u where u.rate is null)
  );
end;
$$;
revoke execute on function "app_private"."unbilled_time"(uuid, jsonb, text) from public, anon;
grant execute on function "app_private"."unbilled_time"(uuid, jsonb, text) to authenticated, service_role;

-- Bills the unbilled time a scope selects on a new draft invoice. attrs go to
-- create_invoice (title, default Time; company; contact; termsDays; note); its currency
-- picks the entries in that currency, and without one the entries must share
-- one. Fails while a selected billable entry has no rate.
create or replace function "app_private"."invoice_from_time"(tenant uuid, attrs jsonb, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_from_time.scope, '{}'::jsonb);
  v_currency text := upper(invoice_from_time.attrs ->> 'currency');
  v_currencies text[];
  v_unrated integer;
  v_lines jsonb;
  v_entries jsonb;
  v_total bigint;
  v_invoice jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_from_time.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if invoice_from_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_from_time.tenant::text, 0));
  select count(*) filter (where u.rate is null), array_agg(distinct u.currency) filter (where u.rate is not null)
    into v_unrated, v_currencies
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "app_private"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "app_private"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u;
  if v_unrated > 0 then
    raise exception 'some billable entries have no rate; set one on the entry or the rate card' using errcode = '22023', hint = 'TIME_RATE_MISSING';
  end if;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the entries are billed in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text) order by l.first_at), '[]'::jsonb),
    coalesce(jsonb_agg(l.entry_ids), '[]'::jsonb),
    coalesce(sum(round(l.quantity * l.rate)), 0)::bigint
    into v_lines, v_entries, v_total
  from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when invoice_from_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when invoice_from_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when invoice_from_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "app_private"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "app_private"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when invoice_from_time.group_by in ('member', 'entry') then u.user_id end,
      case when invoice_from_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l
  where l.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no unbilled billable time matches' using errcode = 'P0002', hint = 'BILLABLE_TIME_EMPTY';
  end if;
  select coalesce(jsonb_agg(x.value order by x.value), '[]'::jsonb) into v_entries
  from jsonb_array_elements(v_entries) g, jsonb_array_elements(g.value) x;
  v_invoice := "better_supabase"."create_invoice"(invoice_from_time.tenant,
    (coalesce(invoice_from_time.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_from_time.attrs ->> 'title'), ''), 'Time')), v_lines);
  insert into "app_private"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
  select u.id, invoice_from_time.tenant, (v_invoice ->> 'id')::uuid, u.rate, u.currency, round(u.seconds)::bigint
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "app_private"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "app_private"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
  where u.id::text in (select jsonb_array_elements_text(v_entries));
  null;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'entryIds', v_entries);
end;
$$;
revoke execute on function "app_private"."invoice_from_time"(uuid, jsonb, jsonb, text) from public, anon;
grant execute on function "app_private"."invoice_from_time"(uuid, jsonb, jsonb, text) to authenticated, service_role;

-- The lines of unbilled time for invoice_from_sources: one per record and rate (or per
-- member or entry), each with its entries. Entries without a rate are left out.
-- Internal: invoices calls it with the permission already checked.
create or replace function "app_private"."time_lines_for_invoice"(tenant uuid, scope jsonb, group_by text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(time_lines_for_invoice.scope, '{}'::jsonb);
  v_group text := coalesce(time_lines_for_invoice.group_by, 'subject');
begin
  if v_group not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity::text, 'unitAmount', l.rate::text,
      'currency', l.currency, 'entryIds', l.entry_ids) order by l.first_at)
    from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when v_group = 'entry' then min(u.user_id::text) end as user_text,
      case when v_group = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when v_group = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "app_private"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = time_lines_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "app_private"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when v_group in ('member', 'entry') then u.user_id end,
      case when v_group = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l), '[]'::jsonb);
end;
$$;
revoke execute on function "app_private"."time_lines_for_invoice"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "app_private"."time_lines_for_invoice"(uuid, jsonb, text) to service_role;

-- Marks entries billed on an invoice and returns { entryId, seconds } for each. Only
-- entries that are still unbilled are claimed; a stale list fails.
create or replace function "app_private"."claim_time_for_invoice"(tenant uuid, invoice uuid, entry_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_claimed jsonb;
  v_expected integer := jsonb_array_length(claim_time_for_invoice.entry_ids);
begin
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || claim_time_for_invoice.tenant::text, 0));
  with claimed as (
    insert into "app_private"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
    select u.id, claim_time_for_invoice.tenant, claim_time_for_invoice.invoice, u.rate, u.currency, round(u.seconds)::bigint
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "app_private"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = claim_time_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "app_private"."time_invoice_entries" d where d."entry_id" = x."id")
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' is null or (x."subject_type" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'type' and x."subject_id" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'id'))
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId' is null or x."user_id" = (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId')::uuid)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts' is null or x."started_at" >= (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends' is null or x."started_at" < (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds')))) u
    where u.rate is not null
    returning "entry_id" as entry_id, "seconds" as seconds)
  select coalesce(jsonb_agg(jsonb_build_object('entryId', c.entry_id, 'seconds', c.seconds)), '[]'::jsonb) into v_claimed from claimed c;
  if jsonb_array_length(v_claimed) <> v_expected then
    raise exception 'some time entries were billed in the meantime' using errcode = '55000', hint = 'BILLABLE_TIME_STALE';
  end if;
  return v_claimed;
end;
$$;
revoke execute on function "app_private"."claim_time_for_invoice"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."claim_time_for_invoice"(uuid, uuid, jsonb) to service_role;

-- The entries an invoice billed, with the rate and seconds it billed.
create or replace function "app_private"."list_invoiced_time"(invoice uuid, page_size integer default 500)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."invoices" x where x."id" = list_invoiced_time.invoice;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'billable_time.read'), false)) then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('entryId', q."entry_id", 'invoiceId', q."invoice_id", 'userId', q.user_id,
      'subjectType', q.subject_type, 'subjectId', q.subject_id, 'startedAt', q.started_at, 'seconds', q."seconds",
      'rate', q."rate"::text, 'currency', q."currency", 'createdAt', q."created_at") order by q.started_at, q."entry_id"), '[]'::jsonb)
    from (
      select d.*, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id, x."started_at" as started_at
      from "app_private"."time_invoice_entries" d join "better_supabase"."time_entries" x on x."id" = d."entry_id"
      where d."invoice_id" = list_invoiced_time.invoice
      order by x."started_at"
      limit least(greatest(coalesce(list_invoiced_time.page_size, 500), 1), 2000)
    ) q
  );
end;
$$;
revoke execute on function "app_private"."list_invoiced_time"(uuid, integer) from public, anon;
grant execute on function "app_private"."list_invoiced_time"(uuid, integer) to authenticated, service_role;

-- Creates the pending charges of every active rule a trigger matches. Safe to
-- call again: one charge per rule and trigger key. trigger is completion (a
-- record completed), percent (a record reached p_percent), date (the day
-- p_day) or source (a cost on a record, with kind expense or purchase).
-- Internal: the triggers and fire_charges call it after their own check.
create or replace function "app_private"."generate_charges"(tenant uuid, trigger text, ref_type text default null, ref_id text default null, percent numeric default null, day date default null, kind text default null, subject_type text default null, subject_id text default null, cost_amount bigint default null, cost_currency text default null, source_user uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ids uuid[] := '{}';
  v_got uuid[];
  v_row "app_private"."billing_charges"%rowtype;
begin
  if generate_charges.trigger = 'completion' then
    with made as (
      insert into "app_private"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'completion:' || r."ref_type" || ':' || r."ref_id",
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "app_private"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'completion'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'percent' then
    with made as (
      insert into "app_private"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'percent:' || r."ref_type" || ':' || r."ref_id" || ':' || r."percent"::text,
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "app_private"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'percent'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
        and r."percent" <= generate_charges.percent
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'date' then
    -- Every occurrence up to the day, so a missed tick catches up.
    with made as (
      insert into "app_private"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'date:' || o.occurs::date::text,
        r."subject_type", r."subject_id", r."amount", r."currency", coalesce(r."description", r."name")
      from "app_private"."billing_charge_rules" r
      cross join lateral generate_series(r."due_on"::timestamp,
        case when r."recurrence" is null then r."due_on"::timestamp else generate_charges.day::timestamp end,
        case r."recurrence" when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months' when 'yearly' then interval '1 year' else interval '1 day' end) o(occurs)
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'date'
        and o.occurs::date <= generate_charges.day
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'source' then
    with made as (
      insert into "app_private"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "source_user", "amount", "cost_amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'source:' || generate_charges.ref_type || ':' || generate_charges.ref_id,
        generate_charges.subject_type, generate_charges.subject_id, generate_charges.ref_type, generate_charges.ref_id, generate_charges.source_user,
        round(generate_charges.cost_amount * (10000 + r."markup_bps") / 10000.0)::bigint, generate_charges.cost_amount, generate_charges.cost_currency,
        coalesce(r."description", r."name")
      from "app_private"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'source'
        and r."kind" = generate_charges.kind
        and (r."subject_type" is null or (r."subject_type" = generate_charges.subject_type and r."subject_id" = generate_charges.subject_id))
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "app_private"."billing_charges" x where x."id" = any(v_ids));
end;
$$;
revoke execute on function "app_private"."generate_charges"(uuid, text, text, text, numeric, date, text, text, text, bigint, text, uuid) from public, anon, authenticated;

-- Fires the rules a trigger matches by hand or from an event: attrs is
-- { trigger, refType, refId, percent, day, kind, subjectType, subjectId,
-- costAmount, costCurrency, userId }. Returns the charges it created, none when
-- every charge already exists. Needs billable_time.manage.
create or replace function "app_private"."fire_charges"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_trigger text := fire_charges.attrs ->> 'trigger';
  v_kind text := fire_charges.attrs ->> 'kind';
  v_cost bigint;
  v_percent numeric;
  v_day date;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', fire_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to fire charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_trigger is null or v_trigger not in ('completion', 'date', 'percent', 'source') then
    raise exception 'trigger is completion, date, percent or source' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger in ('completion', 'percent', 'source') and (fire_charges.attrs ->> 'refType' is null or fire_charges.attrs ->> 'refId' is null) then
    raise exception 'name refType and refId' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger = 'percent' then
    v_percent := (fire_charges.attrs ->> 'percent')::numeric;
    if v_percent is null or v_percent <= 0 or v_percent > 100 then
      raise exception 'percent is above 0 and at most 100' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'source' then
    v_cost := (fire_charges.attrs ->> 'costAmount')::bigint;
    if v_kind is null or v_kind not in ('expense', 'purchase') or v_cost is null or v_cost < 0
      or fire_charges.attrs ->> 'costCurrency' is null or fire_charges.attrs ->> 'costCurrency' !~ '^[A-Z]{3}$' then
      raise exception 'a source needs kind expense or purchase, costAmount and costCurrency' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'date' then
    v_day := coalesce((fire_charges.attrs ->> 'day')::date, current_date);
  end if;
  return "app_private"."generate_charges"(fire_charges.tenant, v_trigger, fire_charges.attrs ->> 'refType', fire_charges.attrs ->> 'refId', v_percent, v_day,
    v_kind, fire_charges.attrs ->> 'subjectType', fire_charges.attrs ->> 'subjectId', v_cost, fire_charges.attrs ->> 'costCurrency',
    coalesce((fire_charges.attrs ->> 'userId')::uuid, auth.uid()));
end;
$$;
revoke execute on function "app_private"."fire_charges"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."fire_charges"(uuid, jsonb) to authenticated, service_role;

-- Creates a charge rule, or changes the one rule_id names. Needs
-- billable_time.manage.
create or replace function "app_private"."save_charge_rule"(tenant uuid, attrs jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_old "app_private"."billing_charge_rules"%rowtype;
  v_row "app_private"."billing_charge_rules"%rowtype;
  v_a jsonb := coalesce(save_charge_rule.attrs, '{}'::jsonb);
  v_kind text;
  v_trigger text;
  v_subject_type text;
  v_subject_id text;
  v_ref_type text;
  v_ref_id text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_charge_rule.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if save_charge_rule.rule_id is not null then
    select * into v_old from "app_private"."billing_charge_rules" x where x."id" = save_charge_rule.rule_id and x."tenant_id" = save_charge_rule.tenant;
    if not found then
      raise exception 'no such charge rule' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
    end if;
  end if;
  v_kind := coalesce(v_a ->> 'kind', v_old."kind");
  v_trigger := coalesce(v_a ->> 'trigger', v_old."trigger");
  v_subject_type := case when v_a ? 'subjectType' then v_a ->> 'subjectType' else v_old."subject_type" end;
  v_subject_id := case when v_a ? 'subjectId' then v_a ->> 'subjectId' else v_old."subject_id" end;
  v_ref_type := case when v_a ? 'refType' then v_a ->> 'refType' else v_old."ref_type" end;
  v_ref_id := case when v_a ? 'refId' then v_a ->> 'refId' else v_old."ref_id" end;
  if v_subject_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_subject_type, v_subject_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  if v_ref_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_ref_type, v_ref_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  begin
    if save_charge_rule.rule_id is null then
      insert into "app_private"."billing_charge_rules" ("tenant_id", "name", "kind", "trigger", "subject_type", "subject_id", "ref_type", "ref_id", "due_on", "recurrence", "percent", "amount", "currency", "markup_bps", "description", "active", "created_by")
      values (save_charge_rule.tenant, v_a ->> 'name', v_kind, v_trigger, v_subject_type, v_subject_id, v_ref_type, v_ref_id,
        (v_a ->> 'dueOn')::date, v_a ->> 'recurrence', (v_a ->> 'percent')::numeric, (v_a ->> 'amount')::bigint, upper(v_a ->> 'currency'),
        case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, 0) end,
        v_a ->> 'description', coalesce((v_a ->> 'active')::boolean, true), auth.uid())
      returning * into v_row;
    else
      update "app_private"."billing_charge_rules" x set "name" = coalesce(v_a ->> 'name', x."name"), "kind" = v_kind, "trigger" = v_trigger,
        "subject_type" = v_subject_type, "subject_id" = v_subject_id, "ref_type" = v_ref_type, "ref_id" = v_ref_id,
        "due_on" = coalesce((v_a ->> 'dueOn')::date, x."due_on"), "recurrence" = case when v_a ? 'recurrence' then v_a ->> 'recurrence' else x."recurrence" end,
        "percent" = coalesce((v_a ->> 'percent')::numeric, x."percent"), "amount" = coalesce((v_a ->> 'amount')::bigint, x."amount"),
        "currency" = coalesce(upper(v_a ->> 'currency'), x."currency"), "markup_bps" = case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, x."markup_bps", 0) end,
        "description" = case when v_a ? 'description' then v_a ->> 'description' else x."description" end, "active" = coalesce((v_a ->> 'active')::boolean, x."active")
      where x."id" = save_charge_rule.rule_id
      returning * into v_row;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format then
    raise exception 'the rule is incomplete: a fixed fee needs an amount and currency and a trigger other than source, a pass-through needs trigger source, completion and percent need a record, percent a percentage, date a due day' using errcode = '22023', hint = 'CHARGE_RULE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."save_charge_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "app_private"."save_charge_rule"(uuid, jsonb, uuid) to authenticated, service_role;

-- Deletes a rule that has made no charge; turn a used rule off with
-- save_charge_rule instead. Needs billable_time.manage.
create or replace function "app_private"."delete_charge_rule"(rule_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."billing_charge_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."billing_charge_rules" x where x."id" = delete_charge_rule.rule_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.manage'), false)) then
    raise exception 'no such charge rule you can change' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
  end if;
  if exists (select 1 from "app_private"."billing_charges" y where y."rule_id" = v_row."id") then
    raise exception 'the rule has made charges; turn it off instead' using errcode = 'PT409', hint = 'CHARGE_RULE_IN_USE';
  end if;
  delete from "app_private"."billing_charge_rules" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "app_private"."delete_charge_rule"(uuid) from public, anon;
grant execute on function "app_private"."delete_charge_rule"(uuid) to authenticated, service_role;

-- The charge rules, newest first. Needs billable_time.read.
create or replace function "app_private"."list_charge_rules"(tenant uuid, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charge_rules.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'name', q."name", 'kind', q."kind", 'trigger', q."trigger", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'refType', q."ref_type", 'refId', q."ref_id", 'dueOn', q."due_on", 'recurrence', q."recurrence", 'percent', q."percent"::text, 'amount', q."amount"::text, 'currency', q."currency", 'markupBps', q."markup_bps", 'description', q."description", 'active', q."active", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."created_at" desc, q."id"), '[]'::jsonb)
    from (
      select * from "app_private"."billing_charge_rules" x
      where x."tenant_id" = list_charge_rules.tenant
        and (list_charge_rules.subject_type is null or (x."subject_type" = list_charge_rules.subject_type and x."subject_id" = list_charge_rules.subject_id))
      order by x."created_at" desc, x."id"
      limit least(greatest(coalesce(list_charge_rules.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "app_private"."list_charge_rules"(uuid, text, text, integer) from public, anon;
grant execute on function "app_private"."list_charge_rules"(uuid, text, text, integer) to authenticated, service_role;

-- The charge queue, oldest first. status and a record narrow it. Needs
-- billable_time.read.
create or replace function "app_private"."list_charges"(tenant uuid, status text default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charges.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'ruleId', q."rule_id", 'kind', q."kind", 'triggerKey', q."trigger_key", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'sourceType', q."source_type", 'sourceId', q."source_id", 'amount', q."amount"::text, 'cost', q."cost_amount"::text, 'currency', q."currency", 'description', q."description", 'status', q."status", 'invoiceId', q."invoice_id", 'approvedBy', q."approved_by", 'approvedAt', q."approved_at", 'createdAt', q."created_at") order by q."created_at", q."id"), '[]'::jsonb)
    from (
      select * from "app_private"."billing_charges" x
      where x."tenant_id" = list_charges.tenant
        and (list_charges.status is null or x."status" = list_charges.status)
        and (list_charges.subject_type is null or (x."subject_type" = list_charges.subject_type and x."subject_id" = list_charges.subject_id))
      order by x."created_at", x."id"
      limit least(greatest(coalesce(list_charges.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "app_private"."list_charges"(uuid, text, text, text, integer) from public, anon;
grant execute on function "app_private"."list_charges"(uuid, text, text, text, integer) to authenticated, service_role;

-- Approves pending charges for billing. Needs billable_time.approve, which
-- invoicing does not grant. A charge for a cost someone logged can't be
-- approved by that member. A charge that isn't pending fails the call.
create or replace function "app_private"."approve_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(approve_charges.charge_ids) x);
  v_row "app_private"."billing_charges"%rowtype;
  v_done uuid[] := '{}';
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', approve_charges.tenant, 'billable_time.approve'), false)) then
    raise exception 'not allowed to approve charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if coalesce(array_length(v_ids, 1), 0) = 0 then
    raise exception 'name the charges to approve' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
    select 1 from "app_private"."billing_charges" x where x."id" = any(v_ids) and x."tenant_id" = approve_charges.tenant and x."source_user" = auth.uid()
  ) then
    raise exception 'a member can''t approve the charge for a cost they logged' using errcode = '42501', hint = 'CHARGE_SELF_APPROVAL';
  end if;
  for v_row in
    update "app_private"."billing_charges" x set "status" = 'approved', "approved_by" = auth.uid(), "approved_at" = now()
    where x."id" = any(v_ids) and x."tenant_id" = approve_charges.tenant and x."status" = 'pending'
    returning *
  loop
    v_done := v_done || v_row."id";
    null;
  end loop;
  if coalesce(array_length(v_done, 1), 0) <> cardinality(v_ids) then
    raise exception 'some charges are unknown or not pending' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "app_private"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "app_private"."approve_charges"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."approve_charges"(uuid, jsonb) to authenticated, service_role;

-- Voids pending or approved charges, which keeps them out of invoices. Needs
-- billable_time.manage.
create or replace function "app_private"."void_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(void_charges.charge_ids) x);
  v_done uuid[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', void_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to void charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  with changed as (
    update "app_private"."billing_charges" x set "status" = 'voided'
    where x."id" = any(v_ids) and x."tenant_id" = void_charges.tenant and x."status" in ('pending', 'approved')
    returning x."id")
  select coalesce(array_agg(y."id"), '{}') into v_done from changed y;
  if cardinality(v_done) <> cardinality(v_ids) then
    raise exception 'some charges are unknown, invoiced or already voided' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "app_private"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "app_private"."void_charges"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."void_charges"(uuid, jsonb) to authenticated, service_role;

-- Bills the approved charges a scope selects on a new draft invoice, one line
-- per charge. scope: subject ({ type, id }) and chargeIds. attrs go to
-- create_invoice as for invoice_from_time. A deposit invoice made elsewhere
-- creates no charge. Needs billable_time.invoice.
create or replace function "app_private"."invoice_charges"(tenant uuid, attrs jsonb, scope jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_charges.scope, '{}'::jsonb);
  v_currency text := upper(invoice_charges.attrs ->> 'currency');
  v_currencies text[];
  v_lines jsonb;
  v_ids uuid[];
  v_total bigint;
  v_invoice jsonb;
  v_row "app_private"."billing_charges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_charges.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_charges.tenant::text, 0));
  select array_agg(distinct p.currency::text) into v_currencies from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "app_private"."billing_charges" x
    where x."tenant_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the charges are in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', p.description, 'quantity', 1, 'unitAmount', p.amount::text) order by p.at, p.id), '[]'::jsonb),
    coalesce(array_agg(p.id), '{}'::uuid[]), coalesce(sum(p.amount), 0)::bigint
    into v_lines, v_ids, v_total
  from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "app_private"."billing_charges" x
    where x."tenant_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p where p.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no approved charges match' using errcode = 'P0002', hint = 'CHARGE_EMPTY';
  end if;
  v_invoice := "better_supabase"."create_invoice"(invoice_charges.tenant,
    (coalesce(invoice_charges.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_charges.attrs ->> 'title'), ''), 'Charges')), v_lines);
  for v_row in
    update "app_private"."billing_charges" x set "status" = 'invoiced', "invoice_id" = (v_invoice ->> 'id')::uuid
    where x."id" = any(v_ids)
    returning *
  loop
    null;
  end loop;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'chargeIds', to_jsonb(v_ids));
end;
$$;
revoke execute on function "app_private"."invoice_charges"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "app_private"."invoice_charges"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Voiding an invoice returns its charges to approved so they can be billed again.
create or replace function "app_private"."billing_charge_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update "app_private"."billing_charges" x set "status" = 'approved', "invoice_id" = null
  where x."invoice_id" = new."id" and x."status" = 'invoiced';
  return new;
end;
$$;
revoke execute on function "app_private"."billing_charge_release"() from public, anon, authenticated;
create trigger "bsb_billing_charge_release"
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "app_private"."billing_charge_release"();

-- The work in progress of unbilled time on as_of (today by default): the
-- finished, billable entries started on or before it that no invoice has
-- billed, per currency at the rate card's cost and at the billing rate (an
-- entry's own rate first). Entries without a cost or a rate are counted in
-- uncostedHours and unratedHours and left out of the amounts. Stock
-- consumed into production is not part of it (ADR 0144).
create or replace function "app_private"."wip_valuation"(tenant uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_as_of date := coalesce(wip_valuation.as_of, current_date);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', wip_valuation.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    with open as (
      select extract(epoch from x."ended_at" - x."started_at") as seconds,
        card.cost, card.currency as cost_currency,
        coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency
      from "better_supabase"."time_entries" x
      left join lateral (
        select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
        from "app_private"."time_rates" c
        where c."tenant_id" = x."tenant_id"
          and (c."user_id" is null or c."user_id" = x."user_id")
          and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
          and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
        order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
        limit 1
      ) card on true
      where x."tenant_id" = wip_valuation.tenant
        and x."billable" and x."ended_at" is not null and x."archived_at" is null
        and (x."started_at" at time zone 'UTC')::date <= v_as_of
        and not exists (select 1 from "app_private"."time_invoice_entries" d where d."entry_id" = x."id")
    ),
    amounts as (
      select o.cost_currency as currency, round(o.seconds / 3600.0 * o.cost)::bigint as cost, 0::bigint as billable
      from open o where o.cost is not null
      union all
      select o.rate_currency, 0, round(o.seconds / 3600.0 * o.rate)::bigint
      from open o where o.rate is not null
    )
    select jsonb_build_object(
      'asOf', v_as_of,
      'hours', (select round(coalesce(sum(o.seconds), 0) / 3600.0, 2) from open o),
      'uncostedHours', (select round(coalesce(sum(o.seconds) filter (where o.cost is null), 0) / 3600.0, 2) from open o),
      'unratedHours', (select round(coalesce(sum(o.seconds) filter (where o.rate is null), 0) / 3600.0, 2) from open o),
      'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billable', t.billable::text) order by t.currency), '[]'::jsonb)
        from (select a.currency, sum(a.cost)::bigint as cost, sum(a.billable)::bigint as billable from amounts a group by a.currency) t)
    )
  );
end;
$$;
revoke execute on function "app_private"."wip_valuation"(uuid, date) from public, anon;
grant execute on function "app_private"."wip_valuation"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."time_rates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."time_rates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."time_rates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."time_rates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."time_invoice_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."time_invoice_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."time_invoice_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."time_invoice_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."billing_charge_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."billing_charge_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."billing_charge_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."billing_charge_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."billing_charges" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."billing_charges" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."billing_charges" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."billing_charges" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block-data billable-time
-- @bsb-hash sha256:e03d1cc092ec5ad01389ac485d7354915fad1cc6732344906a9f3d41034c5eb8
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('billable-time', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block billable-time@1 managed
-- @bsb-hash sha256:75a7420b1f2707684e7ea353697cfdfabd2ac20d2adef48111b2b1da969d4fee
-- A rate card for time entries, by member, record or organization with effective dates, and draft invoices from unbilled billable time with one line per record, member or entry, in bigint minor units. Billed entries lock until the invoice is voided.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Billable time: a rate card for time entries and invoices drafted from
-- unbilled time, in bigint minor units.

create table "better_supabase"."time_rates" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid,
  "subject_type" text,
  "subject_id" text,
  -- Minor units of currency per hour (ADR 0037).
  "rate" bigint not null constraint bsb_time_rates_rate_check check ("rate" >= 0),
  "currency" char(3) not null constraint bsb_time_rates_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "effective_from" date not null default current_date,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_time_rates_check check (("subject_type" is null) = ("subject_id" is null)),
  unique nulls not distinct ("tenant_id", "user_id", "subject_type", "subject_id", "effective_from")
);
-- What an hour costs the organization, in the rate's currency (project costing).
alter table "better_supabase"."time_rates" add column "cost_amount" bigint constraint bsb_time_rates_cost_amount_check check ("cost_amount" >= 0);
create index "time_rates_lookup_idx" on "better_supabase"."time_rates" ("tenant_id", "subject_type", "subject_id", "user_id", "effective_from" desc);
alter table "better_supabase"."time_rates" enable row level security;
revoke all on "better_supabase"."time_rates" from public, anon, authenticated;
grant select on "better_supabase"."time_rates" to authenticated;
grant all on "better_supabase"."time_rates" to service_role;
create policy bsb_time_rates_read on "better_supabase"."time_rates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- One row per billed time entry: the invoice and the rate it was billed at.
create table "better_supabase"."time_invoice_entries" (
  "entry_id" uuid primary key references "better_supabase"."time_entries" ("id") on delete restrict,
  "tenant_id" uuid not null,
  "invoice_id" uuid not null references "better_supabase"."invoices" ("id") on delete cascade,
  "rate" bigint not null,
  "currency" char(3) not null,
  "seconds" bigint not null,
  "created_at" timestamptz not null default now()
);
create index "time_invoice_entries_invoice_idx" on "better_supabase"."time_invoice_entries" ("invoice_id");
create index "time_invoice_entries_tenant_idx" on "better_supabase"."time_invoice_entries" ("tenant_id");
alter table "better_supabase"."time_invoice_entries" enable row level security;
revoke all on "better_supabase"."time_invoice_entries" from public, anon, authenticated;
grant select on "better_supabase"."time_invoice_entries" to authenticated;
grant all on "better_supabase"."time_invoice_entries" to service_role;
create policy bsb_time_invoice_entries_read on "better_supabase"."time_invoice_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- What to bill and when: a fixed fee on a record's completion, a date or a
-- percent complete, or a cost passed through with a markup.
create table "better_supabase"."billing_charge_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "name" text not null constraint bsb_billing_charge_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  "kind" text not null constraint bsb_billing_charge_rules_kind_check check ("kind" in ('fixed_fee', 'expense', 'purchase')),
  "trigger" text not null constraint bsb_billing_charge_rules_trigger_check check ("trigger" in ('completion', 'date', 'percent', 'source')),
  "subject_type" text,
  "subject_id" text,
  "ref_type" text,
  "ref_id" text,
  "due_on" date,
  "recurrence" text constraint bsb_billing_charge_rules_recurrence_check check ("recurrence" in ('monthly', 'quarterly', 'yearly')),
  "percent" numeric(5, 2) constraint bsb_billing_charge_rules_percent_check check ("percent" > 0 and "percent" <= 100),
  -- Minor units of a fixed fee.
  "amount" bigint constraint bsb_billing_charge_rules_amount_check check ("amount" >= 0),
  "currency" char(3) constraint bsb_billing_charge_rules_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- Basis points added to a passed-through cost: 1500 is 15 percent.
  "markup_bps" integer constraint bsb_billing_charge_rules_markup_bps_check check ("markup_bps" >= 0),
  "description" text,
  "active" boolean not null default true,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_billing_charge_rules_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_billing_charge_rules_check1 check (("ref_type" is null) = ("ref_id" is null)),
  constraint bsb_billing_charge_rules_check2 check ("recurrence" is null or "trigger" = 'date'),
  constraint bsb_billing_charge_rules_check3 check ("kind" <> 'fixed_fee' or ("amount" is not null and "currency" is not null and "trigger" <> 'source')),
  constraint bsb_billing_charge_rules_check4 check ("kind" = 'fixed_fee' or ("trigger" = 'source' and "markup_bps" is not null)),
  constraint bsb_billing_charge_rules_check5 check ("trigger" not in ('completion', 'percent') or "ref_type" is not null),
  constraint bsb_billing_charge_rules_check6 check ("trigger" <> 'percent' or "percent" is not null),
  constraint bsb_billing_charge_rules_check7 check ("trigger" <> 'date' or "due_on" is not null)
);
create index "billing_charge_rules_tenant_idx" on "better_supabase"."billing_charge_rules" ("tenant_id", "trigger") where "active";
alter table "better_supabase"."billing_charge_rules" enable row level security;
revoke all on "better_supabase"."billing_charge_rules" from public, anon, authenticated;
grant select on "better_supabase"."billing_charge_rules" to authenticated;
grant all on "better_supabase"."billing_charge_rules" to service_role;
create policy bsb_billing_charge_rules_read on "better_supabase"."billing_charge_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- The pending-charge queue. One charge per rule and trigger key, so a trigger
-- that fires twice bills once.
create table "better_supabase"."billing_charges" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "rule_id" uuid not null references "better_supabase"."billing_charge_rules" ("id") on delete restrict,
  "kind" text not null,
  "trigger_key" text not null,
  "subject_type" text,
  "subject_id" text,
  "source_type" text,
  "source_id" text,
  -- The member who logged the cost; they can't approve its charge.
  "source_user" uuid,
  "amount" bigint not null constraint bsb_billing_charges_amount_check check ("amount" >= 0),
  "cost_amount" bigint constraint bsb_billing_charges_cost_amount_check check ("cost_amount" >= 0),
  "currency" char(3) not null constraint bsb_billing_charges_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "description" text not null,
  "status" text not null default 'pending' constraint bsb_billing_charges_status_check check ("status" in ('pending', 'approved', 'invoiced', 'voided')),
  "invoice_id" uuid references "better_supabase"."invoices" ("id") on delete set null,
  "approved_by" uuid,
  "approved_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("rule_id", "trigger_key"),
  constraint bsb_billing_charges_check check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_billing_charges_check1 check ("status" <> 'invoiced' or "invoice_id" is not null)
);
create index "billing_charges_queue_idx" on "better_supabase"."billing_charges" ("tenant_id", "status", "subject_type", "subject_id");
create index "billing_charges_invoice_idx" on "better_supabase"."billing_charges" ("invoice_id") where "invoice_id" is not null;
alter table "better_supabase"."billing_charges" enable row level security;
revoke all on "better_supabase"."billing_charges" from public, anon, authenticated;
grant select on "better_supabase"."billing_charges" to authenticated;
grant all on "better_supabase"."billing_charges" to service_role;
create policy bsb_billing_charges_read on "better_supabase"."billing_charges"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- A billed entry keeps what it was billed for: it can't be deleted, and its
-- time, billable flag and rate can't change until the invoice is voided. Its
-- record can, so a merge can move it.
create or replace function "better_supabase"."billable_time_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = old."id") then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  -- restrict_violation, so an organization purge retries the table later.
  if tg_op = 'DELETE' then
    raise exception 'this entry is on an invoice; void the invoice to delete it' using errcode = '23001', hint = 'TIME_ENTRY_INVOICED';
  end if;
  if old."started_at" is distinct from new."started_at" or old."ended_at" is distinct from new."ended_at" or old."billable" is distinct from new."billable" or old."rate" is distinct from new."rate" or old."rate_currency" is distinct from new."rate_currency" or old."archived_at" is distinct from new."archived_at" then
    raise exception 'this entry is on an invoice; void the invoice to change it' using errcode = '55000', hint = 'TIME_ENTRY_INVOICED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."billable_time_guard"() from public, anon, authenticated;
create trigger bsb_billable_time_guard
  before update or delete on "better_supabase"."time_entries"
  for each row execute function "better_supabase"."billable_time_guard"();

-- Voiding an invoice releases its entries so they can be billed again.
create or replace function "better_supabase"."billable_time_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "better_supabase"."time_invoice_entries" d where d."invoice_id" = new."id";
  return new;
end;
$$;
revoke execute on function "better_supabase"."billable_time_release"() from public, anon, authenticated;
create trigger bsb_billable_time_release
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "better_supabase"."billable_time_release"();

-- Sets the hourly rate for a member, a record, both, or the organization
-- (neither), from effective_from (today by default), with what the hour costs
-- the organization (cost_amount, for project costing). The same key and day
-- replaces the rate.

create or replace function "better_supabase"."set_time_rate"(tenant uuid, rate bigint, currency text, user_id uuid default null, subject_type text default null, subject_id text default null, effective_from date default null, cost_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_time_rate.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if set_time_rate.rate is null or set_time_rate.rate < 0 then
    raise exception 'a rate is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.currency is null or set_time_rate.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.cost_amount < 0 then
    raise exception 'a cost is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if (set_time_rate.subject_type is null) <> (set_time_rate.subject_id is null) then
    raise exception 'name both subject_type and subject_id, or neither' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.subject_type is not null and not false then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'TIME_RATE_SUBJECT_INVALID';
  end if;
  if set_time_rate.user_id is not null and not exists (
    select 1 from "better_supabase"."memberships" m
    where m."organization_id" = set_time_rate.tenant and m."user_id" = set_time_rate.user_id
  ) then
    raise exception 'the user is not a member of this organization' using errcode = '22023', hint = 'TIME_RATE_MEMBER_INVALID';
  end if;
  insert into "better_supabase"."time_rates" ("tenant_id", "user_id", "subject_type", "subject_id", "rate", "currency", "effective_from", "cost_amount", "created_by")
  values (set_time_rate.tenant, set_time_rate.user_id, set_time_rate.subject_type, set_time_rate.subject_id, set_time_rate.rate, set_time_rate.currency,
    coalesce(set_time_rate.effective_from, current_date), set_time_rate.cost_amount, auth.uid())
  on conflict ("tenant_id", "user_id", "subject_type", "subject_id", "effective_from")
  do update set "rate" = excluded."rate", "currency" = excluded."currency", "cost_amount" = excluded."cost_amount", "created_by" = excluded."created_by"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) from public, anon;
grant execute on function "better_supabase"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) to authenticated, service_role;

create or replace function "better_supabase"."delete_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rates" x where x."id" = delete_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.manage'), false)) then
    raise exception 'no such rate you can change' using errcode = 'P0002', hint = 'TIME_RATE_NOT_FOUND';
  end if;
  delete from "better_supabase"."time_rates" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_time_rate"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_time_rate"(uuid) to authenticated, service_role;

-- The rate card, newest first per key. Filters narrow it to a member or a
-- record (organization-wide rates are those with neither).
create or replace function "better_supabase"."list_time_rates"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'userId', q."user_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'rate', q."rate"::text, 'currency', q."currency", 'effectiveFrom', q."effective_from", 'cost', q."cost_amount"::text, 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."subject_type" nulls first, q."subject_id" nulls first, q."user_id" nulls first, q."effective_from" desc), '[]'::jsonb)
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = list_time_rates.tenant
        and (list_time_rates.user_id is null or x."user_id" = list_time_rates.user_id)
        and (list_time_rates.subject_type is null or (x."subject_type" = list_time_rates.subject_type and x."subject_id" = list_time_rates.subject_id))
      order by x."effective_from" desc
      limit least(greatest(coalesce(list_time_rates.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rates"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_time_rates"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The rate card as a keyset page, newest effective date first (ADR 1077). Needs
-- billable_time.read. filters is { userId, subjectType, subjectId, currency
-- (each a value or a list), search (record type and id), sort (effectiveFrom,
-- rate), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_time_rates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_time_rates.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency', 'subjectType') then
      raise exception 'facet is one of currency, subjectType' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text when 'subjectType' then (coalesce(x."subject_type", ''))::text end) as v
      from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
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
      select 1 from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('effectiveFrom', 'rate') then
    raise exception 'sort is one of effectiveFrom, rate' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."rate" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate" <= (v_after ->> 0)::bigint and ((x."rate" < (v_after ->> 0)::bigint) or (x."rate" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid))))
      order by x."rate" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_time_rates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_time_rates"(uuid, jsonb) to authenticated, service_role;

-- One rate card entry, or a not-found error. Needs billable_time.read.
create or replace function "better_supabase"."get_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rates" x where x."id" = get_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.read'), false)) then
    raise exception 'time rate not found' using errcode = 'P0002', hint = 'BILLABLE_TIME_RATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_time_rate"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rate"(uuid) to authenticated, service_role;

-- The rate card entry that applies to a member's time on a record on a day:
-- member and record first, then the record, the member, the organization.
create or replace function "better_supabase"."time_rate"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, on_day date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rate.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('id', c."id", 'organizationId', c."tenant_id", 'userId', c."user_id", 'subjectType', c."subject_type", 'subjectId', c."subject_id", 'rate', c."rate"::text, 'currency', c."currency", 'effectiveFrom', c."effective_from", 'cost', c."cost_amount"::text, 'createdBy', c."created_by", 'createdAt', c."created_at") from "better_supabase"."time_rates" c
    where c."tenant_id" = time_rate.tenant
      and (c."user_id" is null or c."user_id" = time_rate.user_id)
      and (c."subject_type" is null or (c."subject_type" = time_rate.subject_type and c."subject_id" = time_rate.subject_id))
      and c."effective_from" <= coalesce(time_rate.on_day, current_date)
    order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
    limit 1
  );
end;
$$;
revoke execute on function "better_supabase"."time_rate"(uuid, uuid, text, text, date) from public, anon;
grant execute on function "better_supabase"."time_rate"(uuid, uuid, text, text, date) to authenticated, service_role;

-- What invoice_from_time would bill: the lines per currency, their totals,
-- and the billable entries no rate covers. scope: subject ({ type, id }),
-- userId, starts, ends (on started_at) and entryIds.
create or replace function "better_supabase"."unbilled_time"(tenant uuid, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(unbilled_time.scope, '{}'::jsonb);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unbilled_time.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if unbilled_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return jsonb_build_object(
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text, 'currency', l.currency, 'amount', round(l.quantity * l.rate)::bigint::text, 'entryIds', l.entry_ids, 'subjectType', l.subject_type, 'subjectId', l.subject_id, 'userId', coalesce(l.member_text, l.user_text)) order by l.currency, l.first_at), '[]'::jsonb)
      from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('amount', t.amount::text, 'currency', t.currency) order by t.currency), '[]'::jsonb)
      from (select l.currency, sum(round(l.quantity * l.rate))::bigint as amount
        from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l group by l.currency) t),
    'unrated', (select coalesce(jsonb_agg(u.id order by u.started_at), '[]'::jsonb)
      from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u where u.rate is null)
  );
end;
$$;
revoke execute on function "better_supabase"."unbilled_time"(uuid, jsonb, text) from public, anon;
grant execute on function "better_supabase"."unbilled_time"(uuid, jsonb, text) to authenticated, service_role;

-- Bills the unbilled time a scope selects on a new draft invoice. attrs go to
-- create_invoice (title, default Time; company; contact; termsDays; note); its currency
-- picks the entries in that currency, and without one the entries must share
-- one. Fails while a selected billable entry has no rate.
create or replace function "better_supabase"."invoice_from_time"(tenant uuid, attrs jsonb, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_from_time.scope, '{}'::jsonb);
  v_currency text := upper(invoice_from_time.attrs ->> 'currency');
  v_currencies text[];
  v_unrated integer;
  v_lines jsonb;
  v_entries jsonb;
  v_total bigint;
  v_invoice jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_from_time.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if invoice_from_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_from_time.tenant::text, 0));
  select count(*) filter (where u.rate is null), array_agg(distinct u.currency) filter (where u.rate is not null)
    into v_unrated, v_currencies
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u;
  if v_unrated > 0 then
    raise exception 'some billable entries have no rate; set one on the entry or the rate card' using errcode = '22023', hint = 'TIME_RATE_MISSING';
  end if;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the entries are billed in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text) order by l.first_at), '[]'::jsonb),
    coalesce(jsonb_agg(l.entry_ids), '[]'::jsonb),
    coalesce(sum(round(l.quantity * l.rate)), 0)::bigint
    into v_lines, v_entries, v_total
  from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when invoice_from_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when invoice_from_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when invoice_from_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when invoice_from_time.group_by in ('member', 'entry') then u.user_id end,
      case when invoice_from_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l
  where l.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no unbilled billable time matches' using errcode = 'P0002', hint = 'BILLABLE_TIME_EMPTY';
  end if;
  select coalesce(jsonb_agg(x.value order by x.value), '[]'::jsonb) into v_entries
  from jsonb_array_elements(v_entries) g, jsonb_array_elements(g.value) x;
  v_invoice := "better_supabase"."create_invoice"(invoice_from_time.tenant,
    (coalesce(invoice_from_time.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_from_time.attrs ->> 'title'), ''), 'Time')), v_lines);
  insert into "better_supabase"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
  select u.id, invoice_from_time.tenant, (v_invoice ->> 'id')::uuid, u.rate, u.currency, round(u.seconds)::bigint
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
  where u.id::text in (select jsonb_array_elements_text(v_entries));
  null;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'entryIds', v_entries);
end;
$$;
revoke execute on function "better_supabase"."invoice_from_time"(uuid, jsonb, jsonb, text) from public, anon;
grant execute on function "better_supabase"."invoice_from_time"(uuid, jsonb, jsonb, text) to authenticated, service_role;

-- The lines of unbilled time for invoice_from_sources: one per record and rate (or per
-- member or entry), each with its entries. Entries without a rate are left out.
-- Internal: invoices calls it with the permission already checked.
create or replace function "better_supabase"."time_lines_for_invoice"(tenant uuid, scope jsonb, group_by text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(time_lines_for_invoice.scope, '{}'::jsonb);
  v_group text := coalesce(time_lines_for_invoice.group_by, 'subject');
begin
  if v_group not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity::text, 'unitAmount', l.rate::text,
      'currency', l.currency, 'entryIds', l.entry_ids) order by l.first_at)
    from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when v_group = 'entry' then min(u.user_id::text) end as user_text,
      case when v_group = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when v_group = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = time_lines_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when v_group in ('member', 'entry') then u.user_id end,
      case when v_group = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."time_lines_for_invoice"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."time_lines_for_invoice"(uuid, jsonb, text) to service_role;

-- Marks entries billed on an invoice and returns { entryId, seconds } for each. Only
-- entries that are still unbilled are claimed; a stale list fails.
create or replace function "better_supabase"."claim_time_for_invoice"(tenant uuid, invoice uuid, entry_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_claimed jsonb;
  v_expected integer := jsonb_array_length(claim_time_for_invoice.entry_ids);
begin
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || claim_time_for_invoice.tenant::text, 0));
  with claimed as (
    insert into "better_supabase"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
    select u.id, claim_time_for_invoice.tenant, claim_time_for_invoice.invoice, u.rate, u.currency, round(u.seconds)::bigint
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = claim_time_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' is null or (x."subject_type" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'type' and x."subject_id" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'id'))
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId' is null or x."user_id" = (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId')::uuid)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts' is null or x."started_at" >= (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends' is null or x."started_at" < (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds')))) u
    where u.rate is not null
    returning "entry_id" as entry_id, "seconds" as seconds)
  select coalesce(jsonb_agg(jsonb_build_object('entryId', c.entry_id, 'seconds', c.seconds)), '[]'::jsonb) into v_claimed from claimed c;
  if jsonb_array_length(v_claimed) <> v_expected then
    raise exception 'some time entries were billed in the meantime' using errcode = '55000', hint = 'BILLABLE_TIME_STALE';
  end if;
  return v_claimed;
end;
$$;
revoke execute on function "better_supabase"."claim_time_for_invoice"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_time_for_invoice"(uuid, uuid, jsonb) to service_role;

-- The entries an invoice billed, with the rate and seconds it billed.
create or replace function "better_supabase"."list_invoiced_time"(invoice uuid, page_size integer default 500)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."invoices" x where x."id" = list_invoiced_time.invoice;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'billable_time.read'), false)) then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('entryId', q."entry_id", 'invoiceId', q."invoice_id", 'userId', q.user_id,
      'subjectType', q.subject_type, 'subjectId', q.subject_id, 'startedAt', q.started_at, 'seconds', q."seconds",
      'rate', q."rate"::text, 'currency', q."currency", 'createdAt', q."created_at") order by q.started_at, q."entry_id"), '[]'::jsonb)
    from (
      select d.*, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id, x."started_at" as started_at
      from "better_supabase"."time_invoice_entries" d join "better_supabase"."time_entries" x on x."id" = d."entry_id"
      where d."invoice_id" = list_invoiced_time.invoice
      order by x."started_at"
      limit least(greatest(coalesce(list_invoiced_time.page_size, 500), 1), 2000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_invoiced_time"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_invoiced_time"(uuid, integer) to authenticated, service_role;

-- Creates the pending charges of every active rule a trigger matches. Safe to
-- call again: one charge per rule and trigger key. trigger is completion (a
-- record completed), percent (a record reached p_percent), date (the day
-- p_day) or source (a cost on a record, with kind expense or purchase).
-- Internal: the triggers and fire_charges call it after their own check.
create or replace function "better_supabase"."generate_charges"(tenant uuid, trigger text, ref_type text default null, ref_id text default null, percent numeric default null, day date default null, kind text default null, subject_type text default null, subject_id text default null, cost_amount bigint default null, cost_currency text default null, source_user uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ids uuid[] := '{}';
  v_got uuid[];
  v_row "better_supabase"."billing_charges"%rowtype;
begin
  if generate_charges.trigger = 'completion' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'completion:' || r."ref_type" || ':' || r."ref_id",
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'completion'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'percent' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'percent:' || r."ref_type" || ':' || r."ref_id" || ':' || r."percent"::text,
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'percent'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
        and r."percent" <= generate_charges.percent
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'date' then
    -- Every occurrence up to the day, so a missed tick catches up.
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'date:' || o.occurs::date::text,
        r."subject_type", r."subject_id", r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      cross join lateral generate_series(r."due_on"::timestamp,
        case when r."recurrence" is null then r."due_on"::timestamp else generate_charges.day::timestamp end,
        case r."recurrence" when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months' when 'yearly' then interval '1 year' else interval '1 day' end) o(occurs)
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'date'
        and o.occurs::date <= generate_charges.day
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'source' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "source_user", "amount", "cost_amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'source:' || generate_charges.ref_type || ':' || generate_charges.ref_id,
        generate_charges.subject_type, generate_charges.subject_id, generate_charges.ref_type, generate_charges.ref_id, generate_charges.source_user,
        round(generate_charges.cost_amount * (10000 + r."markup_bps") / 10000.0)::bigint, generate_charges.cost_amount, generate_charges.cost_currency,
        coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'source'
        and r."kind" = generate_charges.kind
        and (r."subject_type" is null or (r."subject_type" = generate_charges.subject_type and r."subject_id" = generate_charges.subject_id))
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_ids));
end;
$$;
revoke execute on function "better_supabase"."generate_charges"(uuid, text, text, text, numeric, date, text, text, text, bigint, text, uuid) from public, anon, authenticated;

-- Fires the rules a trigger matches by hand or from an event: attrs is
-- { trigger, refType, refId, percent, day, kind, subjectType, subjectId,
-- costAmount, costCurrency, userId }. Returns the charges it created, none when
-- every charge already exists. Needs billable_time.manage.
create or replace function "better_supabase"."fire_charges"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_trigger text := fire_charges.attrs ->> 'trigger';
  v_kind text := fire_charges.attrs ->> 'kind';
  v_cost bigint;
  v_percent numeric;
  v_day date;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', fire_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to fire charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_trigger is null or v_trigger not in ('completion', 'date', 'percent', 'source') then
    raise exception 'trigger is completion, date, percent or source' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger in ('completion', 'percent', 'source') and (fire_charges.attrs ->> 'refType' is null or fire_charges.attrs ->> 'refId' is null) then
    raise exception 'name refType and refId' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger = 'percent' then
    v_percent := (fire_charges.attrs ->> 'percent')::numeric;
    if v_percent is null or v_percent <= 0 or v_percent > 100 then
      raise exception 'percent is above 0 and at most 100' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'source' then
    v_cost := (fire_charges.attrs ->> 'costAmount')::bigint;
    if v_kind is null or v_kind not in ('expense', 'purchase') or v_cost is null or v_cost < 0
      or fire_charges.attrs ->> 'costCurrency' is null or fire_charges.attrs ->> 'costCurrency' !~ '^[A-Z]{3}$' then
      raise exception 'a source needs kind expense or purchase, costAmount and costCurrency' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'date' then
    v_day := coalesce((fire_charges.attrs ->> 'day')::date, current_date);
  end if;
  return "better_supabase"."generate_charges"(fire_charges.tenant, v_trigger, fire_charges.attrs ->> 'refType', fire_charges.attrs ->> 'refId', v_percent, v_day,
    v_kind, fire_charges.attrs ->> 'subjectType', fire_charges.attrs ->> 'subjectId', v_cost, fire_charges.attrs ->> 'costCurrency',
    coalesce((fire_charges.attrs ->> 'userId')::uuid, auth.uid()));
end;
$$;
revoke execute on function "better_supabase"."fire_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."fire_charges"(uuid, jsonb) to authenticated, service_role;

-- Creates a charge rule, or changes the one rule_id names. Needs
-- billable_time.manage.
create or replace function "better_supabase"."save_charge_rule"(tenant uuid, attrs jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_old "better_supabase"."billing_charge_rules"%rowtype;
  v_row "better_supabase"."billing_charge_rules"%rowtype;
  v_a jsonb := coalesce(save_charge_rule.attrs, '{}'::jsonb);
  v_kind text;
  v_trigger text;
  v_subject_type text;
  v_subject_id text;
  v_ref_type text;
  v_ref_id text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_charge_rule.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if save_charge_rule.rule_id is not null then
    select * into v_old from "better_supabase"."billing_charge_rules" x where x."id" = save_charge_rule.rule_id and x."tenant_id" = save_charge_rule.tenant;
    if not found then
      raise exception 'no such charge rule' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
    end if;
  end if;
  v_kind := coalesce(v_a ->> 'kind', v_old."kind");
  v_trigger := coalesce(v_a ->> 'trigger', v_old."trigger");
  v_subject_type := case when v_a ? 'subjectType' then v_a ->> 'subjectType' else v_old."subject_type" end;
  v_subject_id := case when v_a ? 'subjectId' then v_a ->> 'subjectId' else v_old."subject_id" end;
  v_ref_type := case when v_a ? 'refType' then v_a ->> 'refType' else v_old."ref_type" end;
  v_ref_id := case when v_a ? 'refId' then v_a ->> 'refId' else v_old."ref_id" end;
  if v_subject_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_subject_type, v_subject_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  if v_ref_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_ref_type, v_ref_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  begin
    if save_charge_rule.rule_id is null then
      insert into "better_supabase"."billing_charge_rules" ("tenant_id", "name", "kind", "trigger", "subject_type", "subject_id", "ref_type", "ref_id", "due_on", "recurrence", "percent", "amount", "currency", "markup_bps", "description", "active", "created_by")
      values (save_charge_rule.tenant, v_a ->> 'name', v_kind, v_trigger, v_subject_type, v_subject_id, v_ref_type, v_ref_id,
        (v_a ->> 'dueOn')::date, v_a ->> 'recurrence', (v_a ->> 'percent')::numeric, (v_a ->> 'amount')::bigint, upper(v_a ->> 'currency'),
        case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, 0) end,
        v_a ->> 'description', coalesce((v_a ->> 'active')::boolean, true), auth.uid())
      returning * into v_row;
    else
      update "better_supabase"."billing_charge_rules" x set "name" = coalesce(v_a ->> 'name', x."name"), "kind" = v_kind, "trigger" = v_trigger,
        "subject_type" = v_subject_type, "subject_id" = v_subject_id, "ref_type" = v_ref_type, "ref_id" = v_ref_id,
        "due_on" = coalesce((v_a ->> 'dueOn')::date, x."due_on"), "recurrence" = case when v_a ? 'recurrence' then v_a ->> 'recurrence' else x."recurrence" end,
        "percent" = coalesce((v_a ->> 'percent')::numeric, x."percent"), "amount" = coalesce((v_a ->> 'amount')::bigint, x."amount"),
        "currency" = coalesce(upper(v_a ->> 'currency'), x."currency"), "markup_bps" = case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, x."markup_bps", 0) end,
        "description" = case when v_a ? 'description' then v_a ->> 'description' else x."description" end, "active" = coalesce((v_a ->> 'active')::boolean, x."active")
      where x."id" = save_charge_rule.rule_id
      returning * into v_row;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format then
    raise exception 'the rule is incomplete: a fixed fee needs an amount and currency and a trigger other than source, a pass-through needs trigger source, completion and percent need a record, percent a percentage, date a due day' using errcode = '22023', hint = 'CHARGE_RULE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."save_charge_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."save_charge_rule"(uuid, jsonb, uuid) to authenticated, service_role;

-- Deletes a rule that has made no charge; turn a used rule off with
-- save_charge_rule instead. Needs billable_time.manage.
create or replace function "better_supabase"."delete_charge_rule"(rule_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."billing_charge_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."billing_charge_rules" x where x."id" = delete_charge_rule.rule_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.manage'), false)) then
    raise exception 'no such charge rule you can change' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."billing_charges" y where y."rule_id" = v_row."id") then
    raise exception 'the rule has made charges; turn it off instead' using errcode = 'PT409', hint = 'CHARGE_RULE_IN_USE';
  end if;
  delete from "better_supabase"."billing_charge_rules" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_charge_rule"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_charge_rule"(uuid) to authenticated, service_role;

-- The charge rules, newest first. Needs billable_time.read.
create or replace function "better_supabase"."list_charge_rules"(tenant uuid, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charge_rules.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'name', q."name", 'kind', q."kind", 'trigger', q."trigger", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'refType', q."ref_type", 'refId', q."ref_id", 'dueOn', q."due_on", 'recurrence', q."recurrence", 'percent', q."percent"::text, 'amount', q."amount"::text, 'currency', q."currency", 'markupBps', q."markup_bps", 'description', q."description", 'active', q."active", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."created_at" desc, q."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."billing_charge_rules" x
      where x."tenant_id" = list_charge_rules.tenant
        and (list_charge_rules.subject_type is null or (x."subject_type" = list_charge_rules.subject_type and x."subject_id" = list_charge_rules.subject_id))
      order by x."created_at" desc, x."id"
      limit least(greatest(coalesce(list_charge_rules.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_charge_rules"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_charge_rules"(uuid, text, text, integer) to authenticated, service_role;

-- The charge queue, oldest first. status and a record narrow it. Needs
-- billable_time.read.
create or replace function "better_supabase"."list_charges"(tenant uuid, status text default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charges.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'ruleId', q."rule_id", 'kind', q."kind", 'triggerKey', q."trigger_key", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'sourceType', q."source_type", 'sourceId', q."source_id", 'amount', q."amount"::text, 'cost', q."cost_amount"::text, 'currency', q."currency", 'description', q."description", 'status', q."status", 'invoiceId', q."invoice_id", 'approvedBy', q."approved_by", 'approvedAt', q."approved_at", 'createdAt', q."created_at") order by q."created_at", q."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."billing_charges" x
      where x."tenant_id" = list_charges.tenant
        and (list_charges.status is null or x."status" = list_charges.status)
        and (list_charges.subject_type is null or (x."subject_type" = list_charges.subject_type and x."subject_id" = list_charges.subject_id))
      order by x."created_at", x."id"
      limit least(greatest(coalesce(list_charges.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_charges"(uuid, text, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_charges"(uuid, text, text, text, integer) to authenticated, service_role;

-- Approves pending charges for billing. Needs billable_time.approve, which
-- invoicing does not grant. A charge for a cost someone logged can't be
-- approved by that member. A charge that isn't pending fails the call.
create or replace function "better_supabase"."approve_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(approve_charges.charge_ids) x);
  v_row "better_supabase"."billing_charges"%rowtype;
  v_done uuid[] := '{}';
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', approve_charges.tenant, 'billable_time.approve'), false)) then
    raise exception 'not allowed to approve charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if coalesce(array_length(v_ids, 1), 0) = 0 then
    raise exception 'name the charges to approve' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
    select 1 from "better_supabase"."billing_charges" x where x."id" = any(v_ids) and x."tenant_id" = approve_charges.tenant and x."source_user" = auth.uid()
  ) then
    raise exception 'a member can''t approve the charge for a cost they logged' using errcode = '42501', hint = 'CHARGE_SELF_APPROVAL';
  end if;
  for v_row in
    update "better_supabase"."billing_charges" x set "status" = 'approved', "approved_by" = auth.uid(), "approved_at" = now()
    where x."id" = any(v_ids) and x."tenant_id" = approve_charges.tenant and x."status" = 'pending'
    returning *
  loop
    v_done := v_done || v_row."id";
    null;
  end loop;
  if coalesce(array_length(v_done, 1), 0) <> cardinality(v_ids) then
    raise exception 'some charges are unknown or not pending' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "better_supabase"."approve_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."approve_charges"(uuid, jsonb) to authenticated, service_role;

-- Voids pending or approved charges, which keeps them out of invoices. Needs
-- billable_time.manage.
create or replace function "better_supabase"."void_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(void_charges.charge_ids) x);
  v_done uuid[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', void_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to void charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  with changed as (
    update "better_supabase"."billing_charges" x set "status" = 'voided'
    where x."id" = any(v_ids) and x."tenant_id" = void_charges.tenant and x."status" in ('pending', 'approved')
    returning x."id")
  select coalesce(array_agg(y."id"), '{}') into v_done from changed y;
  if cardinality(v_done) <> cardinality(v_ids) then
    raise exception 'some charges are unknown, invoiced or already voided' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "better_supabase"."void_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."void_charges"(uuid, jsonb) to authenticated, service_role;

-- Bills the approved charges a scope selects on a new draft invoice, one line
-- per charge. scope: subject ({ type, id }) and chargeIds. attrs go to
-- create_invoice as for invoice_from_time. A deposit invoice made elsewhere
-- creates no charge. Needs billable_time.invoice.
create or replace function "better_supabase"."invoice_charges"(tenant uuid, attrs jsonb, scope jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_charges.scope, '{}'::jsonb);
  v_currency text := upper(invoice_charges.attrs ->> 'currency');
  v_currencies text[];
  v_lines jsonb;
  v_ids uuid[];
  v_total bigint;
  v_invoice jsonb;
  v_row "better_supabase"."billing_charges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_charges.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_charges.tenant::text, 0));
  select array_agg(distinct p.currency::text) into v_currencies from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "better_supabase"."billing_charges" x
    where x."tenant_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the charges are in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', p.description, 'quantity', 1, 'unitAmount', p.amount::text) order by p.at, p.id), '[]'::jsonb),
    coalesce(array_agg(p.id), '{}'::uuid[]), coalesce(sum(p.amount), 0)::bigint
    into v_lines, v_ids, v_total
  from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "better_supabase"."billing_charges" x
    where x."tenant_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p where p.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no approved charges match' using errcode = 'P0002', hint = 'CHARGE_EMPTY';
  end if;
  v_invoice := "better_supabase"."create_invoice"(invoice_charges.tenant,
    (coalesce(invoice_charges.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_charges.attrs ->> 'title'), ''), 'Charges')), v_lines);
  for v_row in
    update "better_supabase"."billing_charges" x set "status" = 'invoiced', "invoice_id" = (v_invoice ->> 'id')::uuid
    where x."id" = any(v_ids)
    returning *
  loop
    null;
  end loop;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'chargeIds', to_jsonb(v_ids));
end;
$$;
revoke execute on function "better_supabase"."invoice_charges"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."invoice_charges"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Voiding an invoice returns its charges to approved so they can be billed again.
create or replace function "better_supabase"."billing_charge_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update "better_supabase"."billing_charges" x set "status" = 'approved', "invoice_id" = null
  where x."invoice_id" = new."id" and x."status" = 'invoiced';
  return new;
end;
$$;
revoke execute on function "better_supabase"."billing_charge_release"() from public, anon, authenticated;
create trigger "bsb_billing_charge_release"
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "better_supabase"."billing_charge_release"();

-- The work in progress of unbilled time on as_of (today by default): the
-- finished, billable entries started on or before it that no invoice has
-- billed, per currency at the rate card's cost and at the billing rate (an
-- entry's own rate first). Entries without a cost or a rate are counted in
-- uncostedHours and unratedHours and left out of the amounts. Stock
-- consumed into production is not part of it (ADR 0144).
create or replace function "better_supabase"."wip_valuation"(tenant uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_as_of date := coalesce(wip_valuation.as_of, current_date);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', wip_valuation.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    with open as (
      select extract(epoch from x."ended_at" - x."started_at") as seconds,
        card.cost, card.currency as cost_currency,
        coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency
      from "better_supabase"."time_entries" x
      left join lateral (
        select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
        from "better_supabase"."time_rates" c
        where c."tenant_id" = x."tenant_id"
          and (c."user_id" is null or c."user_id" = x."user_id")
          and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
          and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
        order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
        limit 1
      ) card on true
      where x."tenant_id" = wip_valuation.tenant
        and x."billable" and x."ended_at" is not null and x."archived_at" is null
        and (x."started_at" at time zone 'UTC')::date <= v_as_of
        and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
    ),
    amounts as (
      select o.cost_currency as currency, round(o.seconds / 3600.0 * o.cost)::bigint as cost, 0::bigint as billable
      from open o where o.cost is not null
      union all
      select o.rate_currency, 0, round(o.seconds / 3600.0 * o.rate)::bigint
      from open o where o.rate is not null
    )
    select jsonb_build_object(
      'asOf', v_as_of,
      'hours', (select round(coalesce(sum(o.seconds), 0) / 3600.0, 2) from open o),
      'uncostedHours', (select round(coalesce(sum(o.seconds) filter (where o.cost is null), 0) / 3600.0, 2) from open o),
      'unratedHours', (select round(coalesce(sum(o.seconds) filter (where o.rate is null), 0) / 3600.0, 2) from open o),
      'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billable', t.billable::text) order by t.currency), '[]'::jsonb)
        from (select a.currency, sum(a.cost)::bigint as cost, sum(a.billable)::bigint as billable from amounts a group by a.currency) t)
    )
  );
end;
$$;
revoke execute on function "better_supabase"."wip_valuation"(uuid, date) from public, anon;
grant execute on function "better_supabase"."wip_valuation"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."time_rates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_invoice_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_invoice_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_invoice_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_invoice_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."billing_charge_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."billing_charge_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."billing_charge_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."billing_charge_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."billing_charges" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."billing_charges" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."billing_charges" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."billing_charges" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- blocks.billable-time.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."set_time_rate"(tenant uuid, rate bigint, currency text, user_id uuid default null, subject_type text default null, subject_id text default null, effective_from date default null, cost_amount bigint default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_time_rate"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) from public, anon;
grant execute on function "api"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) to authenticated, service_role;

create or replace function "api"."delete_time_rate"(rate_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_time_rate"($1) $$;
revoke execute on function "api"."delete_time_rate"(uuid) from public, anon;
grant execute on function "api"."delete_time_rate"(uuid) to authenticated, service_role;

create or replace function "api"."list_time_rates"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_time_rates"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_time_rates"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "api"."list_time_rates"(uuid, uuid, text, text, integer) to authenticated, service_role;

create or replace function "api"."page_time_rates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_time_rates"($1, $2) $$;
revoke execute on function "api"."page_time_rates"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_time_rates"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_time_rate"(rate_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_time_rate"($1) $$;
revoke execute on function "api"."get_time_rate"(uuid) from public, anon;
grant execute on function "api"."get_time_rate"(uuid) to authenticated, service_role;

create or replace function "api"."time_rate"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, on_day date default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."time_rate"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."time_rate"(uuid, uuid, text, text, date) from public, anon;
grant execute on function "api"."time_rate"(uuid, uuid, text, text, date) to authenticated, service_role;

create or replace function "api"."unbilled_time"(tenant uuid, scope jsonb default null, group_by text default 'subject')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."unbilled_time"($1, $2, $3) $$;
revoke execute on function "api"."unbilled_time"(uuid, jsonb, text) from public, anon;
grant execute on function "api"."unbilled_time"(uuid, jsonb, text) to authenticated, service_role;

create or replace function "api"."invoice_from_time"(tenant uuid, attrs jsonb, scope jsonb default null, group_by text default 'subject')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."invoice_from_time"($1, $2, $3, $4) $$;
revoke execute on function "api"."invoice_from_time"(uuid, jsonb, jsonb, text) from public, anon;
grant execute on function "api"."invoice_from_time"(uuid, jsonb, jsonb, text) to authenticated, service_role;

create or replace function "api"."time_lines_for_invoice"(tenant uuid, scope jsonb, group_by text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."time_lines_for_invoice"($1, $2, $3) $$;
revoke execute on function "api"."time_lines_for_invoice"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "api"."time_lines_for_invoice"(uuid, jsonb, text) to service_role;

create or replace function "api"."claim_time_for_invoice"(tenant uuid, invoice uuid, entry_ids jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."claim_time_for_invoice"($1, $2, $3) $$;
revoke execute on function "api"."claim_time_for_invoice"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "api"."claim_time_for_invoice"(uuid, uuid, jsonb) to service_role;

create or replace function "api"."list_invoiced_time"(invoice uuid, page_size integer default 500)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_invoiced_time"($1, $2) $$;
revoke execute on function "api"."list_invoiced_time"(uuid, integer) from public, anon;
grant execute on function "api"."list_invoiced_time"(uuid, integer) to authenticated, service_role;

create or replace function "api"."fire_charges"(tenant uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."fire_charges"($1, $2) $$;
revoke execute on function "api"."fire_charges"(uuid, jsonb) from public, anon;
grant execute on function "api"."fire_charges"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."save_charge_rule"(tenant uuid, attrs jsonb, rule_id uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."save_charge_rule"($1, $2, $3) $$;
revoke execute on function "api"."save_charge_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "api"."save_charge_rule"(uuid, jsonb, uuid) to authenticated, service_role;

create or replace function "api"."delete_charge_rule"(rule_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_charge_rule"($1) $$;
revoke execute on function "api"."delete_charge_rule"(uuid) from public, anon;
grant execute on function "api"."delete_charge_rule"(uuid) to authenticated, service_role;

create or replace function "api"."list_charge_rules"(tenant uuid, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_charge_rules"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_charge_rules"(uuid, text, text, integer) from public, anon;
grant execute on function "api"."list_charge_rules"(uuid, text, text, integer) to authenticated, service_role;

create or replace function "api"."list_charges"(tenant uuid, status text default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_charges"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_charges"(uuid, text, text, text, integer) from public, anon;
grant execute on function "api"."list_charges"(uuid, text, text, text, integer) to authenticated, service_role;

create or replace function "api"."approve_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."approve_charges"($1, $2) $$;
revoke execute on function "api"."approve_charges"(uuid, jsonb) from public, anon;
grant execute on function "api"."approve_charges"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."void_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."void_charges"($1, $2) $$;
revoke execute on function "api"."void_charges"(uuid, jsonb) from public, anon;
grant execute on function "api"."void_charges"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."invoice_charges"(tenant uuid, attrs jsonb, scope jsonb default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."invoice_charges"($1, $2, $3) $$;
revoke execute on function "api"."invoice_charges"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "api"."invoice_charges"(uuid, jsonb, jsonb) to authenticated, service_role;

create or replace function "api"."wip_valuation"(tenant uuid, as_of date default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."wip_valuation"($1, $2) $$;
revoke execute on function "api"."wip_valuation"(uuid, date) from public, anon;
grant execute on function "api"."wip_valuation"(uuid, date) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block-data billable-time
-- @bsb-hash sha256:e03d1cc092ec5ad01389ac485d7354915fad1cc6732344906a9f3d41034c5eb8
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('billable-time', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block billable-time@1 managed
-- @bsb-hash sha256:9d4c947499bb72ceed310a2d0dcdc9e167d185b33ca4998482b344f8fb5a5c72
-- A rate card for time entries, by member, record or organization with effective dates, and draft invoices from unbilled billable time with one line per record, member or entry, in bigint minor units. Billed entries lock until the invoice is voided.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Billable time: a rate card for time entries and invoices drafted from
-- unbilled time, in bigint minor units.

-- better_supabase.time_rates is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."time_rates" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."time_rates" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."time_rates" add column if not exists "user_id" uuid;
alter table "better_supabase"."time_rates" add column if not exists "subject_type" text;
alter table "better_supabase"."time_rates" add column if not exists "subject_id" text;
alter table "better_supabase"."time_rates" add column if not exists "rate" bigint constraint bsb_time_rates_rate_check check ("rate" >= 0);
alter table "better_supabase"."time_rates" add column if not exists "currency" char(3) constraint bsb_time_rates_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."time_rates" add column if not exists "effective_from" date not null default current_date;
alter table "better_supabase"."time_rates" add column if not exists "created_by" uuid;
alter table "better_supabase"."time_rates" add column if not exists "created_at" timestamptz not null default now();
create unique index if not exists "bsb_time_rates_rate_key" on "better_supabase"."time_rates" ("tenant_id", "user_id", "subject_type", "subject_id", "effective_from") nulls not distinct;
-- What an hour costs the organization, in the rate's currency (project costing).
alter table "better_supabase"."time_rates" add column if not exists "cost_amount" bigint constraint bsb_time_rates_cost_amount_check check ("cost_amount" >= 0);
create index if not exists "time_rates_lookup_idx" on "better_supabase"."time_rates" ("tenant_id", "subject_type", "subject_id", "user_id", "effective_from" desc);
alter table "better_supabase"."time_rates" enable row level security;
grant select on "better_supabase"."time_rates" to authenticated;
grant all on "better_supabase"."time_rates" to service_role;
create policy bsb_time_rates_select on "better_supabase"."time_rates"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- One row per billed time entry: the invoice and the rate it was billed at.
-- better_supabase.time_invoice_entries is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."time_invoice_entries" add column if not exists "entry_id" uuid references "better_supabase"."time_entries" ("id") on delete restrict;
alter table "better_supabase"."time_invoice_entries" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."time_invoice_entries" add column if not exists "invoice_id" uuid references "better_supabase"."invoices" ("id") on delete cascade;
alter table "better_supabase"."time_invoice_entries" add column if not exists "rate" bigint;
alter table "better_supabase"."time_invoice_entries" add column if not exists "currency" char(3);
alter table "better_supabase"."time_invoice_entries" add column if not exists "seconds" bigint;
alter table "better_supabase"."time_invoice_entries" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "time_invoice_entries_invoice_idx" on "better_supabase"."time_invoice_entries" ("invoice_id");
create index if not exists "time_invoice_entries_tenant_idx" on "better_supabase"."time_invoice_entries" ("tenant_id");
alter table "better_supabase"."time_invoice_entries" enable row level security;
grant select on "better_supabase"."time_invoice_entries" to authenticated;
grant all on "better_supabase"."time_invoice_entries" to service_role;
create policy bsb_time_invoice_entries_select on "better_supabase"."time_invoice_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- What to bill and when: a fixed fee on a record's completion, a date or a
-- percent complete, or a cost passed through with a markup.
-- better_supabase.billing_charge_rules is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."billing_charge_rules" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."billing_charge_rules" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."billing_charge_rules" add column if not exists "name" text constraint bsb_billing_charge_rules_name_check check (length("name") >= 1 and length("name") <= 200);
alter table "better_supabase"."billing_charge_rules" add column if not exists "kind" text constraint bsb_billing_charge_rules_kind_check check ("kind" in ('fixed_fee', 'expense', 'purchase'));
alter table "better_supabase"."billing_charge_rules" add column if not exists "trigger" text constraint bsb_billing_charge_rules_trigger_check check ("trigger" in ('completion', 'date', 'percent', 'source'));
alter table "better_supabase"."billing_charge_rules" add column if not exists "subject_type" text;
alter table "better_supabase"."billing_charge_rules" add column if not exists "subject_id" text;
alter table "better_supabase"."billing_charge_rules" add column if not exists "ref_type" text;
alter table "better_supabase"."billing_charge_rules" add column if not exists "ref_id" text;
alter table "better_supabase"."billing_charge_rules" add column if not exists "due_on" date;
alter table "better_supabase"."billing_charge_rules" add column if not exists "recurrence" text constraint bsb_billing_charge_rules_recurrence_check check ("recurrence" in ('monthly', 'quarterly', 'yearly'));
alter table "better_supabase"."billing_charge_rules" add column if not exists "percent" numeric(5, 2) constraint bsb_billing_charge_rules_percent_check check ("percent" > 0 and "percent" <= 100);
alter table "better_supabase"."billing_charge_rules" add column if not exists "amount" bigint constraint bsb_billing_charge_rules_amount_check check ("amount" >= 0);
alter table "better_supabase"."billing_charge_rules" add column if not exists "currency" char(3) constraint bsb_billing_charge_rules_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."billing_charge_rules" add column if not exists "markup_bps" integer constraint bsb_billing_charge_rules_markup_bps_check check ("markup_bps" >= 0);
alter table "better_supabase"."billing_charge_rules" add column if not exists "description" text;
alter table "better_supabase"."billing_charge_rules" add column if not exists "active" boolean not null default true;
alter table "better_supabase"."billing_charge_rules" add column if not exists "created_by" uuid;
alter table "better_supabase"."billing_charge_rules" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "billing_charge_rules_tenant_idx" on "better_supabase"."billing_charge_rules" ("tenant_id", "trigger") where "active";
alter table "better_supabase"."billing_charge_rules" enable row level security;
grant select on "better_supabase"."billing_charge_rules" to authenticated;
grant all on "better_supabase"."billing_charge_rules" to service_role;
create policy bsb_billing_charge_rules_select on "better_supabase"."billing_charge_rules"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- The pending-charge queue. One charge per rule and trigger key, so a trigger
-- that fires twice bills once.
-- better_supabase.billing_charges is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."billing_charges" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."billing_charges" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."billing_charges" add column if not exists "rule_id" uuid references "better_supabase"."billing_charge_rules" ("id") on delete restrict;
alter table "better_supabase"."billing_charges" add column if not exists "kind" text;
alter table "better_supabase"."billing_charges" add column if not exists "trigger_key" text;
alter table "better_supabase"."billing_charges" add column if not exists "subject_type" text;
alter table "better_supabase"."billing_charges" add column if not exists "subject_id" text;
alter table "better_supabase"."billing_charges" add column if not exists "source_type" text;
alter table "better_supabase"."billing_charges" add column if not exists "source_id" text;
alter table "better_supabase"."billing_charges" add column if not exists "source_user" uuid;
alter table "better_supabase"."billing_charges" add column if not exists "amount" bigint constraint bsb_billing_charges_amount_check check ("amount" >= 0);
alter table "better_supabase"."billing_charges" add column if not exists "cost_amount" bigint constraint bsb_billing_charges_cost_amount_check check ("cost_amount" >= 0);
alter table "better_supabase"."billing_charges" add column if not exists "currency" char(3) constraint bsb_billing_charges_currency_check check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."billing_charges" add column if not exists "description" text;
alter table "better_supabase"."billing_charges" add column if not exists "status" text not null default 'pending' constraint bsb_billing_charges_status_check check ("status" in ('pending', 'approved', 'invoiced', 'voided'));
alter table "better_supabase"."billing_charges" add column if not exists "invoice_id" uuid references "better_supabase"."invoices" ("id") on delete set null;
alter table "better_supabase"."billing_charges" add column if not exists "approved_by" uuid;
alter table "better_supabase"."billing_charges" add column if not exists "approved_at" timestamptz;
alter table "better_supabase"."billing_charges" add column if not exists "created_at" timestamptz not null default now();
create unique index if not exists "bsb_billing_charges_rule_id_trigger_key_key" on "better_supabase"."billing_charges" ("rule_id", "trigger_key");
create index if not exists "billing_charges_queue_idx" on "better_supabase"."billing_charges" ("tenant_id", "status", "subject_type", "subject_id");
create index if not exists "billing_charges_invoice_idx" on "better_supabase"."billing_charges" ("invoice_id") where "invoice_id" is not null;
alter table "better_supabase"."billing_charges" enable row level security;
grant select on "better_supabase"."billing_charges" to authenticated;
grant all on "better_supabase"."billing_charges" to service_role;
create policy bsb_billing_charges_select on "better_supabase"."billing_charges"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- A billed entry keeps what it was billed for: it can't be deleted, and its
-- time, billable flag and rate can't change until the invoice is voided. Its
-- record can, so a merge can move it.
create or replace function "better_supabase"."billable_time_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = old."id") then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  -- restrict_violation, so an organization purge retries the table later.
  if tg_op = 'DELETE' then
    raise exception 'this entry is on an invoice; void the invoice to delete it' using errcode = '23001', hint = 'TIME_ENTRY_INVOICED';
  end if;
  if old."started_at" is distinct from new."started_at" or old."ended_at" is distinct from new."ended_at" or old."billable" is distinct from new."billable" or old."rate" is distinct from new."rate" or old."rate_currency" is distinct from new."rate_currency" or old."archived_at" is distinct from new."archived_at" then
    raise exception 'this entry is on an invoice; void the invoice to change it' using errcode = '55000', hint = 'TIME_ENTRY_INVOICED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."billable_time_guard"() from public, anon, authenticated;
create trigger bsb_billable_time_guard
  before update or delete on "better_supabase"."time_entries"
  for each row execute function "better_supabase"."billable_time_guard"();

-- Voiding an invoice releases its entries so they can be billed again.
create or replace function "better_supabase"."billable_time_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "better_supabase"."time_invoice_entries" d where d."invoice_id" = new."id";
  return new;
end;
$$;
revoke execute on function "better_supabase"."billable_time_release"() from public, anon, authenticated;
create trigger bsb_billable_time_release
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "better_supabase"."billable_time_release"();

-- Sets the hourly rate for a member, a record, both, or the organization
-- (neither), from effective_from (today by default), with what the hour costs
-- the organization (cost_amount, for project costing). The same key and day
-- replaces the rate.

create or replace function "better_supabase"."set_time_rate"(tenant uuid, rate bigint, currency text, user_id uuid default null, subject_type text default null, subject_id text default null, effective_from date default null, cost_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_time_rate.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if set_time_rate.rate is null or set_time_rate.rate < 0 then
    raise exception 'a rate is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.currency is null or set_time_rate.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.cost_amount < 0 then
    raise exception 'a cost is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if (set_time_rate.subject_type is null) <> (set_time_rate.subject_id is null) then
    raise exception 'name both subject_type and subject_id, or neither' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.subject_type is not null and not false then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'TIME_RATE_SUBJECT_INVALID';
  end if;
  if set_time_rate.user_id is not null and not exists (
    select 1 from "better_supabase"."memberships" m
    where m."organization_id" = set_time_rate.tenant and m."user_id" = set_time_rate.user_id
  ) then
    raise exception 'the user is not a member of this organization' using errcode = '22023', hint = 'TIME_RATE_MEMBER_INVALID';
  end if;
  insert into "better_supabase"."time_rates" ("tenant_id", "user_id", "subject_type", "subject_id", "rate", "currency", "effective_from", "cost_amount", "created_by")
  values (set_time_rate.tenant, set_time_rate.user_id, set_time_rate.subject_type, set_time_rate.subject_id, set_time_rate.rate, set_time_rate.currency,
    coalesce(set_time_rate.effective_from, current_date), set_time_rate.cost_amount, auth.uid())
  on conflict ("tenant_id", "user_id", "subject_type", "subject_id", "effective_from")
  do update set "rate" = excluded."rate", "currency" = excluded."currency", "cost_amount" = excluded."cost_amount", "created_by" = excluded."created_by"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) from public, anon;
grant execute on function "better_supabase"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) to authenticated, service_role;

create or replace function "better_supabase"."delete_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rates" x where x."id" = delete_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.manage'), false)) then
    raise exception 'no such rate you can change' using errcode = 'P0002', hint = 'TIME_RATE_NOT_FOUND';
  end if;
  delete from "better_supabase"."time_rates" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_time_rate"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_time_rate"(uuid) to authenticated, service_role;

-- The rate card, newest first per key. Filters narrow it to a member or a
-- record (organization-wide rates are those with neither).
create or replace function "better_supabase"."list_time_rates"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'userId', q."user_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'rate', q."rate"::text, 'currency', q."currency", 'effectiveFrom', q."effective_from", 'cost', q."cost_amount"::text, 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."subject_type" nulls first, q."subject_id" nulls first, q."user_id" nulls first, q."effective_from" desc), '[]'::jsonb)
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = list_time_rates.tenant
        and (list_time_rates.user_id is null or x."user_id" = list_time_rates.user_id)
        and (list_time_rates.subject_type is null or (x."subject_type" = list_time_rates.subject_type and x."subject_id" = list_time_rates.subject_id))
      order by x."effective_from" desc
      limit least(greatest(coalesce(list_time_rates.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rates"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_time_rates"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The rate card as a keyset page, newest effective date first (ADR 1077). Needs
-- billable_time.read. filters is { userId, subjectType, subjectId, currency
-- (each a value or a list), search (record type and id), sort (effectiveFrom,
-- rate), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_time_rates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_time_rates.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency', 'subjectType') then
      raise exception 'facet is one of currency, subjectType' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text when 'subjectType' then (coalesce(x."subject_type", ''))::text end) as v
      from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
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
      select 1 from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('effectiveFrom', 'rate') then
    raise exception 'sort is one of effectiveFrom, rate' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."rate" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate" <= (v_after ->> 0)::bigint and ((x."rate" < (v_after ->> 0)::bigint) or (x."rate" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid))))
      order by x."rate" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."time_rates" x
      where x."tenant_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_time_rates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_time_rates"(uuid, jsonb) to authenticated, service_role;

-- One rate card entry, or a not-found error. Needs billable_time.read.
create or replace function "better_supabase"."get_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rates" x where x."id" = get_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.read'), false)) then
    raise exception 'time rate not found' using errcode = 'P0002', hint = 'BILLABLE_TIME_RATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_time_rate"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rate"(uuid) to authenticated, service_role;

-- The rate card entry that applies to a member's time on a record on a day:
-- member and record first, then the record, the member, the organization.
create or replace function "better_supabase"."time_rate"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, on_day date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rate.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('id', c."id", 'organizationId', c."tenant_id", 'userId', c."user_id", 'subjectType', c."subject_type", 'subjectId', c."subject_id", 'rate', c."rate"::text, 'currency', c."currency", 'effectiveFrom', c."effective_from", 'cost', c."cost_amount"::text, 'createdBy', c."created_by", 'createdAt', c."created_at") from "better_supabase"."time_rates" c
    where c."tenant_id" = time_rate.tenant
      and (c."user_id" is null or c."user_id" = time_rate.user_id)
      and (c."subject_type" is null or (c."subject_type" = time_rate.subject_type and c."subject_id" = time_rate.subject_id))
      and c."effective_from" <= coalesce(time_rate.on_day, current_date)
    order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
    limit 1
  );
end;
$$;
revoke execute on function "better_supabase"."time_rate"(uuid, uuid, text, text, date) from public, anon;
grant execute on function "better_supabase"."time_rate"(uuid, uuid, text, text, date) to authenticated, service_role;

-- What invoice_from_time would bill: the lines per currency, their totals,
-- and the billable entries no rate covers. scope: subject ({ type, id }),
-- userId, starts, ends (on started_at) and entryIds.
create or replace function "better_supabase"."unbilled_time"(tenant uuid, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(unbilled_time.scope, '{}'::jsonb);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unbilled_time.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if unbilled_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return jsonb_build_object(
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text, 'currency', l.currency, 'amount', round(l.quantity * l.rate)::bigint::text, 'entryIds', l.entry_ids, 'subjectType', l.subject_type, 'subjectId', l.subject_id, 'userId', coalesce(l.member_text, l.user_text)) order by l.currency, l.first_at), '[]'::jsonb)
      from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('amount', t.amount::text, 'currency', t.currency) order by t.currency), '[]'::jsonb)
      from (select l.currency, sum(round(l.quantity * l.rate))::bigint as amount
        from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l group by l.currency) t),
    'unrated', (select coalesce(jsonb_agg(u.id order by u.started_at), '[]'::jsonb)
      from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u where u.rate is null)
  );
end;
$$;
revoke execute on function "better_supabase"."unbilled_time"(uuid, jsonb, text) from public, anon;
grant execute on function "better_supabase"."unbilled_time"(uuid, jsonb, text) to authenticated, service_role;

-- Bills the unbilled time a scope selects on a new draft invoice. attrs go to
-- create_invoice (title, default Time; company; contact; termsDays; note); its currency
-- picks the entries in that currency, and without one the entries must share
-- one. Fails while a selected billable entry has no rate.
create or replace function "better_supabase"."invoice_from_time"(tenant uuid, attrs jsonb, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_from_time.scope, '{}'::jsonb);
  v_currency text := upper(invoice_from_time.attrs ->> 'currency');
  v_currencies text[];
  v_unrated integer;
  v_lines jsonb;
  v_entries jsonb;
  v_total bigint;
  v_invoice jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_from_time.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if invoice_from_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_from_time.tenant::text, 0));
  select count(*) filter (where u.rate is null), array_agg(distinct u.currency) filter (where u.rate is not null)
    into v_unrated, v_currencies
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u;
  if v_unrated > 0 then
    raise exception 'some billable entries have no rate; set one on the entry or the rate card' using errcode = '22023', hint = 'TIME_RATE_MISSING';
  end if;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the entries are billed in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text) order by l.first_at), '[]'::jsonb),
    coalesce(jsonb_agg(l.entry_ids), '[]'::jsonb),
    coalesce(sum(round(l.quantity * l.rate)), 0)::bigint
    into v_lines, v_entries, v_total
  from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when invoice_from_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when invoice_from_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when invoice_from_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when invoice_from_time.group_by in ('member', 'entry') then u.user_id end,
      case when invoice_from_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l
  where l.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no unbilled billable time matches' using errcode = 'P0002', hint = 'BILLABLE_TIME_EMPTY';
  end if;
  select coalesce(jsonb_agg(x.value order by x.value), '[]'::jsonb) into v_entries
  from jsonb_array_elements(v_entries) g, jsonb_array_elements(g.value) x;
  v_invoice := "better_supabase"."create_invoice"(invoice_from_time.tenant,
    (coalesce(invoice_from_time.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_from_time.attrs ->> 'title'), ''), 'Time')), v_lines);
  insert into "better_supabase"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
  select u.id, invoice_from_time.tenant, (v_invoice ->> 'id')::uuid, u.rate, u.currency, round(u.seconds)::bigint
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
  where u.id::text in (select jsonb_array_elements_text(v_entries));
  null;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'entryIds', v_entries);
end;
$$;
revoke execute on function "better_supabase"."invoice_from_time"(uuid, jsonb, jsonb, text) from public, anon;
grant execute on function "better_supabase"."invoice_from_time"(uuid, jsonb, jsonb, text) to authenticated, service_role;

-- The lines of unbilled time for invoice_from_sources: one per record and rate (or per
-- member or entry), each with its entries. Entries without a rate are left out.
-- Internal: invoices calls it with the permission already checked.
create or replace function "better_supabase"."time_lines_for_invoice"(tenant uuid, scope jsonb, group_by text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(time_lines_for_invoice.scope, '{}'::jsonb);
  v_group text := coalesce(time_lines_for_invoice.group_by, 'subject');
begin
  if v_group not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity::text, 'unitAmount', l.rate::text,
      'currency', l.currency, 'entryIds', l.entry_ids) order by l.first_at)
    from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when v_group = 'entry' then min(u.user_id::text) end as user_text,
      case when v_group = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when v_group = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = time_lines_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when v_group in ('member', 'entry') then u.user_id end,
      case when v_group = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."time_lines_for_invoice"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."time_lines_for_invoice"(uuid, jsonb, text) to service_role;

-- Marks entries billed on an invoice and returns { entryId, seconds } for each. Only
-- entries that are still unbilled are claimed; a stale list fails.
create or replace function "better_supabase"."claim_time_for_invoice"(tenant uuid, invoice uuid, entry_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_claimed jsonb;
  v_expected integer := jsonb_array_length(claim_time_for_invoice.entry_ids);
begin
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || claim_time_for_invoice.tenant::text, 0));
  with claimed as (
    insert into "better_supabase"."time_invoice_entries" ("entry_id", "tenant_id", "invoice_id", "rate", "currency", "seconds")
    select u.id, claim_time_for_invoice.tenant, claim_time_for_invoice.invoice, u.rate, u.currency, round(u.seconds)::bigint
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."tenant_id" = x."tenant_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."tenant_id" = claim_time_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' is null or (x."subject_type" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'type' and x."subject_id" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'id'))
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId' is null or x."user_id" = (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId')::uuid)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts' is null or x."started_at" >= (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends' is null or x."started_at" < (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds')))) u
    where u.rate is not null
    returning "entry_id" as entry_id, "seconds" as seconds)
  select coalesce(jsonb_agg(jsonb_build_object('entryId', c.entry_id, 'seconds', c.seconds)), '[]'::jsonb) into v_claimed from claimed c;
  if jsonb_array_length(v_claimed) <> v_expected then
    raise exception 'some time entries were billed in the meantime' using errcode = '55000', hint = 'BILLABLE_TIME_STALE';
  end if;
  return v_claimed;
end;
$$;
revoke execute on function "better_supabase"."claim_time_for_invoice"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_time_for_invoice"(uuid, uuid, jsonb) to service_role;

-- The entries an invoice billed, with the rate and seconds it billed.
create or replace function "better_supabase"."list_invoiced_time"(invoice uuid, page_size integer default 500)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."tenant_id" into v_tenant from "better_supabase"."invoices" x where x."id" = list_invoiced_time.invoice;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'billable_time.read'), false)) then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('entryId', q."entry_id", 'invoiceId', q."invoice_id", 'userId', q.user_id,
      'subjectType', q.subject_type, 'subjectId', q.subject_id, 'startedAt', q.started_at, 'seconds', q."seconds",
      'rate', q."rate"::text, 'currency', q."currency", 'createdAt', q."created_at") order by q.started_at, q."entry_id"), '[]'::jsonb)
    from (
      select d."entry_id", d."invoice_id", d."rate", d."currency", d."seconds", d."created_at", x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id, x."started_at" as started_at
      from "better_supabase"."time_invoice_entries" d join "better_supabase"."time_entries" x on x."id" = d."entry_id"
      where d."invoice_id" = list_invoiced_time.invoice
      order by x."started_at"
      limit least(greatest(coalesce(list_invoiced_time.page_size, 500), 1), 2000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_invoiced_time"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_invoiced_time"(uuid, integer) to authenticated, service_role;

-- Creates the pending charges of every active rule a trigger matches. Safe to
-- call again: one charge per rule and trigger key. trigger is completion (a
-- record completed), percent (a record reached p_percent), date (the day
-- p_day) or source (a cost on a record, with kind expense or purchase).
-- Internal: the triggers and fire_charges call it after their own check.
create or replace function "better_supabase"."generate_charges"(tenant uuid, trigger text, ref_type text default null, ref_id text default null, percent numeric default null, day date default null, kind text default null, subject_type text default null, subject_id text default null, cost_amount bigint default null, cost_currency text default null, source_user uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ids uuid[] := '{}';
  v_got uuid[];
  v_row "better_supabase"."billing_charges"%rowtype;
begin
  if generate_charges.trigger = 'completion' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'completion:' || r."ref_type" || ':' || r."ref_id",
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'completion'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'percent' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'percent:' || r."ref_type" || ':' || r."ref_id" || ':' || r."percent"::text,
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'percent'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
        and r."percent" <= generate_charges.percent
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'date' then
    -- Every occurrence up to the day, so a missed tick catches up.
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'date:' || o.occurs::date::text,
        r."subject_type", r."subject_id", r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      cross join lateral generate_series(r."due_on"::timestamp,
        case when r."recurrence" is null then r."due_on"::timestamp else generate_charges.day::timestamp end,
        case r."recurrence" when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months' when 'yearly' then interval '1 year' else interval '1 day' end) o(occurs)
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'date'
        and o.occurs::date <= generate_charges.day
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'source' then
    with made as (
      insert into "better_supabase"."billing_charges" ("tenant_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "source_user", "amount", "cost_amount", "currency", "description")
      select r."tenant_id", r."id", r."kind", 'source:' || generate_charges.ref_type || ':' || generate_charges.ref_id,
        generate_charges.subject_type, generate_charges.subject_id, generate_charges.ref_type, generate_charges.ref_id, generate_charges.source_user,
        round(generate_charges.cost_amount * (10000 + r."markup_bps") / 10000.0)::bigint, generate_charges.cost_amount, generate_charges.cost_currency,
        coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."tenant_id" = generate_charges.tenant and r."active" and r."trigger" = 'source'
        and r."kind" = generate_charges.kind
        and (r."subject_type" is null or (r."subject_type" = generate_charges.subject_type and r."subject_id" = generate_charges.subject_id))
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_ids));
end;
$$;
revoke execute on function "better_supabase"."generate_charges"(uuid, text, text, text, numeric, date, text, text, text, bigint, text, uuid) from public, anon, authenticated;

-- Fires the rules a trigger matches by hand or from an event: attrs is
-- { trigger, refType, refId, percent, day, kind, subjectType, subjectId,
-- costAmount, costCurrency, userId }. Returns the charges it created, none when
-- every charge already exists. Needs billable_time.manage.
create or replace function "better_supabase"."fire_charges"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_trigger text := fire_charges.attrs ->> 'trigger';
  v_kind text := fire_charges.attrs ->> 'kind';
  v_cost bigint;
  v_percent numeric;
  v_day date;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', fire_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to fire charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_trigger is null or v_trigger not in ('completion', 'date', 'percent', 'source') then
    raise exception 'trigger is completion, date, percent or source' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger in ('completion', 'percent', 'source') and (fire_charges.attrs ->> 'refType' is null or fire_charges.attrs ->> 'refId' is null) then
    raise exception 'name refType and refId' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger = 'percent' then
    v_percent := (fire_charges.attrs ->> 'percent')::numeric;
    if v_percent is null or v_percent <= 0 or v_percent > 100 then
      raise exception 'percent is above 0 and at most 100' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'source' then
    v_cost := (fire_charges.attrs ->> 'costAmount')::bigint;
    if v_kind is null or v_kind not in ('expense', 'purchase') or v_cost is null or v_cost < 0
      or fire_charges.attrs ->> 'costCurrency' is null or fire_charges.attrs ->> 'costCurrency' !~ '^[A-Z]{3}$' then
      raise exception 'a source needs kind expense or purchase, costAmount and costCurrency' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'date' then
    v_day := coalesce((fire_charges.attrs ->> 'day')::date, current_date);
  end if;
  return "better_supabase"."generate_charges"(fire_charges.tenant, v_trigger, fire_charges.attrs ->> 'refType', fire_charges.attrs ->> 'refId', v_percent, v_day,
    v_kind, fire_charges.attrs ->> 'subjectType', fire_charges.attrs ->> 'subjectId', v_cost, fire_charges.attrs ->> 'costCurrency',
    coalesce((fire_charges.attrs ->> 'userId')::uuid, auth.uid()));
end;
$$;
revoke execute on function "better_supabase"."fire_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."fire_charges"(uuid, jsonb) to authenticated, service_role;

-- Creates a charge rule, or changes the one rule_id names. Needs
-- billable_time.manage.
create or replace function "better_supabase"."save_charge_rule"(tenant uuid, attrs jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_old "better_supabase"."billing_charge_rules"%rowtype;
  v_row "better_supabase"."billing_charge_rules"%rowtype;
  v_a jsonb := coalesce(save_charge_rule.attrs, '{}'::jsonb);
  v_kind text;
  v_trigger text;
  v_subject_type text;
  v_subject_id text;
  v_ref_type text;
  v_ref_id text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_charge_rule.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if save_charge_rule.rule_id is not null then
    select * into v_old from "better_supabase"."billing_charge_rules" x where x."id" = save_charge_rule.rule_id and x."tenant_id" = save_charge_rule.tenant;
    if not found then
      raise exception 'no such charge rule' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
    end if;
  end if;
  v_kind := coalesce(v_a ->> 'kind', v_old."kind");
  v_trigger := coalesce(v_a ->> 'trigger', v_old."trigger");
  v_subject_type := case when v_a ? 'subjectType' then v_a ->> 'subjectType' else v_old."subject_type" end;
  v_subject_id := case when v_a ? 'subjectId' then v_a ->> 'subjectId' else v_old."subject_id" end;
  v_ref_type := case when v_a ? 'refType' then v_a ->> 'refType' else v_old."ref_type" end;
  v_ref_id := case when v_a ? 'refId' then v_a ->> 'refId' else v_old."ref_id" end;
  if v_subject_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_subject_type, v_subject_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  if v_ref_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_ref_type, v_ref_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  begin
    if save_charge_rule.rule_id is null then
      insert into "better_supabase"."billing_charge_rules" ("tenant_id", "name", "kind", "trigger", "subject_type", "subject_id", "ref_type", "ref_id", "due_on", "recurrence", "percent", "amount", "currency", "markup_bps", "description", "active", "created_by")
      values (save_charge_rule.tenant, v_a ->> 'name', v_kind, v_trigger, v_subject_type, v_subject_id, v_ref_type, v_ref_id,
        (v_a ->> 'dueOn')::date, v_a ->> 'recurrence', (v_a ->> 'percent')::numeric, (v_a ->> 'amount')::bigint, upper(v_a ->> 'currency'),
        case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, 0) end,
        v_a ->> 'description', coalesce((v_a ->> 'active')::boolean, true), auth.uid())
      returning * into v_row;
    else
      update "better_supabase"."billing_charge_rules" x set "name" = coalesce(v_a ->> 'name', x."name"), "kind" = v_kind, "trigger" = v_trigger,
        "subject_type" = v_subject_type, "subject_id" = v_subject_id, "ref_type" = v_ref_type, "ref_id" = v_ref_id,
        "due_on" = coalesce((v_a ->> 'dueOn')::date, x."due_on"), "recurrence" = case when v_a ? 'recurrence' then v_a ->> 'recurrence' else x."recurrence" end,
        "percent" = coalesce((v_a ->> 'percent')::numeric, x."percent"), "amount" = coalesce((v_a ->> 'amount')::bigint, x."amount"),
        "currency" = coalesce(upper(v_a ->> 'currency'), x."currency"), "markup_bps" = case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, x."markup_bps", 0) end,
        "description" = case when v_a ? 'description' then v_a ->> 'description' else x."description" end, "active" = coalesce((v_a ->> 'active')::boolean, x."active")
      where x."id" = save_charge_rule.rule_id
      returning * into v_row;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format then
    raise exception 'the rule is incomplete: a fixed fee needs an amount and currency and a trigger other than source, a pass-through needs trigger source, completion and percent need a record, percent a percentage, date a due day' using errcode = '22023', hint = 'CHARGE_RULE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."save_charge_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."save_charge_rule"(uuid, jsonb, uuid) to authenticated, service_role;

-- Deletes a rule that has made no charge; turn a used rule off with
-- save_charge_rule instead. Needs billable_time.manage.
create or replace function "better_supabase"."delete_charge_rule"(rule_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."billing_charge_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."billing_charge_rules" x where x."id" = delete_charge_rule.rule_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'billable_time.manage'), false)) then
    raise exception 'no such charge rule you can change' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."billing_charges" y where y."rule_id" = v_row."id") then
    raise exception 'the rule has made charges; turn it off instead' using errcode = 'PT409', hint = 'CHARGE_RULE_IN_USE';
  end if;
  delete from "better_supabase"."billing_charge_rules" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_charge_rule"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_charge_rule"(uuid) to authenticated, service_role;

-- The charge rules, newest first. Needs billable_time.read.
create or replace function "better_supabase"."list_charge_rules"(tenant uuid, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charge_rules.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'name', q."name", 'kind', q."kind", 'trigger', q."trigger", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'refType', q."ref_type", 'refId', q."ref_id", 'dueOn', q."due_on", 'recurrence', q."recurrence", 'percent', q."percent"::text, 'amount', q."amount"::text, 'currency', q."currency", 'markupBps', q."markup_bps", 'description', q."description", 'active', q."active", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."created_at" desc, q."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."billing_charge_rules" x
      where x."tenant_id" = list_charge_rules.tenant
        and (list_charge_rules.subject_type is null or (x."subject_type" = list_charge_rules.subject_type and x."subject_id" = list_charge_rules.subject_id))
      order by x."created_at" desc, x."id"
      limit least(greatest(coalesce(list_charge_rules.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_charge_rules"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_charge_rules"(uuid, text, text, integer) to authenticated, service_role;

-- The charge queue, oldest first. status and a record narrow it. Needs
-- billable_time.read.
create or replace function "better_supabase"."list_charges"(tenant uuid, status text default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charges.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."tenant_id", 'ruleId', q."rule_id", 'kind', q."kind", 'triggerKey', q."trigger_key", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'sourceType', q."source_type", 'sourceId', q."source_id", 'amount', q."amount"::text, 'cost', q."cost_amount"::text, 'currency', q."currency", 'description', q."description", 'status', q."status", 'invoiceId', q."invoice_id", 'approvedBy', q."approved_by", 'approvedAt', q."approved_at", 'createdAt', q."created_at") order by q."created_at", q."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."billing_charges" x
      where x."tenant_id" = list_charges.tenant
        and (list_charges.status is null or x."status" = list_charges.status)
        and (list_charges.subject_type is null or (x."subject_type" = list_charges.subject_type and x."subject_id" = list_charges.subject_id))
      order by x."created_at", x."id"
      limit least(greatest(coalesce(list_charges.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_charges"(uuid, text, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_charges"(uuid, text, text, text, integer) to authenticated, service_role;

-- Approves pending charges for billing. Needs billable_time.approve, which
-- invoicing does not grant. A charge for a cost someone logged can't be
-- approved by that member. A charge that isn't pending fails the call.
create or replace function "better_supabase"."approve_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(approve_charges.charge_ids) x);
  v_row "better_supabase"."billing_charges"%rowtype;
  v_done uuid[] := '{}';
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', approve_charges.tenant, 'billable_time.approve'), false)) then
    raise exception 'not allowed to approve charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if coalesce(array_length(v_ids, 1), 0) = 0 then
    raise exception 'name the charges to approve' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
    select 1 from "better_supabase"."billing_charges" x where x."id" = any(v_ids) and x."tenant_id" = approve_charges.tenant and x."source_user" = auth.uid()
  ) then
    raise exception 'a member can''t approve the charge for a cost they logged' using errcode = '42501', hint = 'CHARGE_SELF_APPROVAL';
  end if;
  for v_row in
    update "better_supabase"."billing_charges" x set "status" = 'approved', "approved_by" = auth.uid(), "approved_at" = now()
    where x."id" = any(v_ids) and x."tenant_id" = approve_charges.tenant and x."status" = 'pending'
    returning *
  loop
    v_done := v_done || v_row."id";
    null;
  end loop;
  if coalesce(array_length(v_done, 1), 0) <> cardinality(v_ids) then
    raise exception 'some charges are unknown or not pending' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "better_supabase"."approve_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."approve_charges"(uuid, jsonb) to authenticated, service_role;

-- Voids pending or approved charges, which keeps them out of invoices. Needs
-- billable_time.manage.
create or replace function "better_supabase"."void_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(void_charges.charge_ids) x);
  v_done uuid[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', void_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to void charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  with changed as (
    update "better_supabase"."billing_charges" x set "status" = 'voided'
    where x."id" = any(v_ids) and x."tenant_id" = void_charges.tenant and x."status" in ('pending', 'approved')
    returning x."id")
  select coalesce(array_agg(y."id"), '{}') into v_done from changed y;
  if cardinality(v_done) <> cardinality(v_ids) then
    raise exception 'some charges are unknown, invoiced or already voided' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "better_supabase"."void_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."void_charges"(uuid, jsonb) to authenticated, service_role;

-- Bills the approved charges a scope selects on a new draft invoice, one line
-- per charge. scope: subject ({ type, id }) and chargeIds. attrs go to
-- create_invoice as for invoice_from_time. A deposit invoice made elsewhere
-- creates no charge. Needs billable_time.invoice.
create or replace function "better_supabase"."invoice_charges"(tenant uuid, attrs jsonb, scope jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_charges.scope, '{}'::jsonb);
  v_currency text := upper(invoice_charges.attrs ->> 'currency');
  v_currencies text[];
  v_lines jsonb;
  v_ids uuid[];
  v_total bigint;
  v_invoice jsonb;
  v_row "better_supabase"."billing_charges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_charges.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_charges.tenant::text, 0));
  select array_agg(distinct p.currency::text) into v_currencies from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "better_supabase"."billing_charges" x
    where x."tenant_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the charges are in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', p.description, 'quantity', 1, 'unitAmount', p.amount::text) order by p.at, p.id), '[]'::jsonb),
    coalesce(array_agg(p.id), '{}'::uuid[]), coalesce(sum(p.amount), 0)::bigint
    into v_lines, v_ids, v_total
  from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "better_supabase"."billing_charges" x
    where x."tenant_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p where p.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no approved charges match' using errcode = 'P0002', hint = 'CHARGE_EMPTY';
  end if;
  v_invoice := "better_supabase"."create_invoice"(invoice_charges.tenant,
    (coalesce(invoice_charges.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_charges.attrs ->> 'title'), ''), 'Charges')), v_lines);
  for v_row in
    update "better_supabase"."billing_charges" x set "status" = 'invoiced', "invoice_id" = (v_invoice ->> 'id')::uuid
    where x."id" = any(v_ids)
    returning *
  loop
    null;
  end loop;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'chargeIds', to_jsonb(v_ids));
end;
$$;
revoke execute on function "better_supabase"."invoice_charges"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."invoice_charges"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Voiding an invoice returns its charges to approved so they can be billed again.
create or replace function "better_supabase"."billing_charge_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update "better_supabase"."billing_charges" x set "status" = 'approved', "invoice_id" = null
  where x."invoice_id" = new."id" and x."status" = 'invoiced';
  return new;
end;
$$;
revoke execute on function "better_supabase"."billing_charge_release"() from public, anon, authenticated;
create trigger "bsb_billing_charge_release"
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "better_supabase"."billing_charge_release"();

-- The work in progress of unbilled time on as_of (today by default): the
-- finished, billable entries started on or before it that no invoice has
-- billed, per currency at the rate card's cost and at the billing rate (an
-- entry's own rate first). Entries without a cost or a rate are counted in
-- uncostedHours and unratedHours and left out of the amounts. Stock
-- consumed into production is not part of it (ADR 0144).
create or replace function "better_supabase"."wip_valuation"(tenant uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_as_of date := coalesce(wip_valuation.as_of, current_date);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', wip_valuation.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    with open as (
      select extract(epoch from x."ended_at" - x."started_at") as seconds,
        card.cost, card.currency as cost_currency,
        coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency
      from "better_supabase"."time_entries" x
      left join lateral (
        select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
        from "better_supabase"."time_rates" c
        where c."tenant_id" = x."tenant_id"
          and (c."user_id" is null or c."user_id" = x."user_id")
          and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
          and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
        order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
        limit 1
      ) card on true
      where x."tenant_id" = wip_valuation.tenant
        and x."billable" and x."ended_at" is not null and x."archived_at" is null
        and (x."started_at" at time zone 'UTC')::date <= v_as_of
        and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
    ),
    amounts as (
      select o.cost_currency as currency, round(o.seconds / 3600.0 * o.cost)::bigint as cost, 0::bigint as billable
      from open o where o.cost is not null
      union all
      select o.rate_currency, 0, round(o.seconds / 3600.0 * o.rate)::bigint
      from open o where o.rate is not null
    )
    select jsonb_build_object(
      'asOf', v_as_of,
      'hours', (select round(coalesce(sum(o.seconds), 0) / 3600.0, 2) from open o),
      'uncostedHours', (select round(coalesce(sum(o.seconds) filter (where o.cost is null), 0) / 3600.0, 2) from open o),
      'unratedHours', (select round(coalesce(sum(o.seconds) filter (where o.rate is null), 0) / 3600.0, 2) from open o),
      'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billable', t.billable::text) order by t.currency), '[]'::jsonb)
        from (select a.currency, sum(a.cost)::bigint as cost, sum(a.billable)::bigint as billable from amounts a group by a.currency) t)
    )
  );
end;
$$;
revoke execute on function "better_supabase"."wip_valuation"(uuid, date) from public, anon;
grant execute on function "better_supabase"."wip_valuation"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."time_rates" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rates" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rates" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rates" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_invoice_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_invoice_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_invoice_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_invoice_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."billing_charge_rules" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."billing_charge_rules" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."billing_charge_rules" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."billing_charge_rules" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."billing_charges" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."billing_charges" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."billing_charges" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."billing_charges" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block-data billable-time
-- @bsb-hash sha256:e03d1cc092ec5ad01389ac485d7354915fad1cc6732344906a9f3d41034c5eb8
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('billable-time', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block billable-time@1 managed
-- @bsb-hash sha256:8ca5247e02c1f436e2b356ae90efb7fb03117d7b9233e244d8c994ad4a23a486
-- A rate card for time entries, by member, record or organization with effective dates, and draft invoices from unbilled billable time with one line per record, member or entry, in bigint minor units. Billed entries lock until the invoice is voided.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Billable time: a rate card for time entries and invoices drafted from
-- unbilled time, in bigint minor units.

create table "better_supabase"."time_rates" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "user_id" uuid,
  "subject_type" text,
  "subject_id" text,
  -- Minor units of currency per hour (ADR 0037).
  "rate" bigint not null constraint bsb_time_rates_rate_check check ("rate" >= 0),
  "currency" char(3) not null constraint bsb_time_rates_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "effective_from" date not null default current_date,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_time_rates_check check (("subject_type" is null) = ("subject_id" is null)),
  unique nulls not distinct ("org_id", "user_id", "subject_type", "subject_id", "effective_from")
);
-- What an hour costs the organization, in the rate's currency (project costing).
alter table "better_supabase"."time_rates" add column "cost_amount" bigint constraint bsb_time_rates_cost_amount_check check ("cost_amount" >= 0);
create index "time_rates_lookup_idx" on "better_supabase"."time_rates" ("org_id", "subject_type", "subject_id", "user_id", "effective_from" desc);
alter table "better_supabase"."time_rates" enable row level security;
revoke all on "better_supabase"."time_rates" from public, anon, authenticated;
grant select on "better_supabase"."time_rates" to authenticated;
grant all on "better_supabase"."time_rates" to service_role;
create policy bsb_time_rates_read on "better_supabase"."time_rates"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- One row per billed time entry: the invoice and the rate it was billed at.
create table "better_supabase"."time_invoice_entries" (
  "entry_id" uuid primary key references "better_supabase"."time_entries" ("id") on delete restrict,
  "org_id" uuid not null,
  "invoice_id" uuid not null references "better_supabase"."invoices" ("id") on delete cascade,
  "rate" bigint not null,
  "currency" char(3) not null,
  "seconds" bigint not null,
  "created_at" timestamptz not null default now()
);
create index "time_invoice_entries_invoice_idx" on "better_supabase"."time_invoice_entries" ("invoice_id");
create index "time_invoice_entries_tenant_idx" on "better_supabase"."time_invoice_entries" ("org_id");
alter table "better_supabase"."time_invoice_entries" enable row level security;
revoke all on "better_supabase"."time_invoice_entries" from public, anon, authenticated;
grant select on "better_supabase"."time_invoice_entries" to authenticated;
grant all on "better_supabase"."time_invoice_entries" to service_role;
create policy bsb_time_invoice_entries_read on "better_supabase"."time_invoice_entries"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- What to bill and when: a fixed fee on a record's completion, a date or a
-- percent complete, or a cost passed through with a markup.
create table "better_supabase"."billing_charge_rules" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "name" text not null constraint bsb_billing_charge_rules_name_check check (length("name") >= 1 and length("name") <= 200),
  "kind" text not null constraint bsb_billing_charge_rules_kind_check check ("kind" in ('fixed_fee', 'expense', 'purchase')),
  "trigger" text not null constraint bsb_billing_charge_rules_trigger_check check ("trigger" in ('completion', 'date', 'percent', 'source')),
  "subject_type" text,
  "subject_id" text,
  "ref_type" text,
  "ref_id" text,
  "due_on" date,
  "recurrence" text constraint bsb_billing_charge_rules_recurrence_check check ("recurrence" in ('monthly', 'quarterly', 'yearly')),
  "percent" numeric(5, 2) constraint bsb_billing_charge_rules_percent_check check ("percent" > 0 and "percent" <= 100),
  -- Minor units of a fixed fee.
  "amount" bigint constraint bsb_billing_charge_rules_amount_check check ("amount" >= 0),
  "currency" char(3) constraint bsb_billing_charge_rules_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  -- Basis points added to a passed-through cost: 1500 is 15 percent.
  "markup_bps" integer constraint bsb_billing_charge_rules_markup_bps_check check ("markup_bps" >= 0),
  "description" text,
  "active" boolean not null default true,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  constraint bsb_billing_charge_rules_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_billing_charge_rules_check1 check (("ref_type" is null) = ("ref_id" is null)),
  constraint bsb_billing_charge_rules_check2 check ("recurrence" is null or "trigger" = 'date'),
  constraint bsb_billing_charge_rules_check3 check ("kind" <> 'fixed_fee' or ("amount" is not null and "currency" is not null and "trigger" <> 'source')),
  constraint bsb_billing_charge_rules_check4 check ("kind" = 'fixed_fee' or ("trigger" = 'source' and "markup_bps" is not null)),
  constraint bsb_billing_charge_rules_check5 check ("trigger" not in ('completion', 'percent') or "ref_type" is not null),
  constraint bsb_billing_charge_rules_check6 check ("trigger" <> 'percent' or "percent" is not null),
  constraint bsb_billing_charge_rules_check7 check ("trigger" <> 'date' or "due_on" is not null)
);
create index "billing_charge_rules_tenant_idx" on "better_supabase"."billing_charge_rules" ("org_id", "trigger") where "active";
alter table "better_supabase"."billing_charge_rules" enable row level security;
revoke all on "better_supabase"."billing_charge_rules" from public, anon, authenticated;
grant select on "better_supabase"."billing_charge_rules" to authenticated;
grant all on "better_supabase"."billing_charge_rules" to service_role;
create policy bsb_billing_charge_rules_read on "better_supabase"."billing_charge_rules"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- The pending-charge queue. One charge per rule and trigger key, so a trigger
-- that fires twice bills once.
create table "better_supabase"."billing_charges" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "rule_id" uuid not null references "better_supabase"."billing_charge_rules" ("id") on delete restrict,
  "kind" text not null,
  "trigger_key" text not null,
  "subject_type" text,
  "subject_id" text,
  "source_type" text,
  "source_id" text,
  -- The member who logged the cost; they can't approve its charge.
  "source_user" uuid,
  "amount" bigint not null constraint bsb_billing_charges_amount_check check ("amount" >= 0),
  "cost_amount" bigint constraint bsb_billing_charges_cost_amount_check check ("cost_amount" >= 0),
  "currency" char(3) not null constraint bsb_billing_charges_currency_check check ("currency" ~ '^[A-Z]{3}$'),
  "description" text not null,
  "status" text not null default 'pending' constraint bsb_billing_charges_status_check check ("status" in ('pending', 'approved', 'invoiced', 'voided')),
  "invoice_id" uuid references "better_supabase"."invoices" ("id") on delete set null,
  "approved_by" uuid,
  "approved_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("rule_id", "trigger_key"),
  constraint bsb_billing_charges_check check (("source_type" is null) = ("source_id" is null)),
  constraint bsb_billing_charges_check1 check ("status" <> 'invoiced' or "invoice_id" is not null)
);
create index "billing_charges_queue_idx" on "better_supabase"."billing_charges" ("org_id", "status", "subject_type", "subject_id");
create index "billing_charges_invoice_idx" on "better_supabase"."billing_charges" ("invoice_id") where "invoice_id" is not null;
alter table "better_supabase"."billing_charges" enable row level security;
revoke all on "better_supabase"."billing_charges" from public, anon, authenticated;
grant select on "better_supabase"."billing_charges" to authenticated;
grant all on "better_supabase"."billing_charges" to service_role;
create policy bsb_billing_charges_read on "better_supabase"."billing_charges"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))));

-- A billed entry keeps what it was billed for: it can't be deleted, and its
-- time, billable flag and rate can't change until the invoice is voided. Its
-- record can, so a merge can move it.
create or replace function "better_supabase"."billable_time_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = old."id") then
    if tg_op = 'DELETE' then
      return old;
    end if;
    return new;
  end if;
  -- restrict_violation, so an organization purge retries the table later.
  if tg_op = 'DELETE' then
    raise exception 'this entry is on an invoice; void the invoice to delete it' using errcode = '23001', hint = 'TIME_ENTRY_INVOICED';
  end if;
  if old."started_at" is distinct from new."started_at" or old."ended_at" is distinct from new."ended_at" or old."billable" is distinct from new."billable" or old."rate" is distinct from new."rate" or old."rate_currency" is distinct from new."rate_currency" or old."archived_at" is distinct from new."archived_at" then
    raise exception 'this entry is on an invoice; void the invoice to change it' using errcode = '55000', hint = 'TIME_ENTRY_INVOICED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."billable_time_guard"() from public, anon, authenticated;
create trigger bsb_billable_time_guard
  before update or delete on "better_supabase"."time_entries"
  for each row execute function "better_supabase"."billable_time_guard"();

-- Voiding an invoice releases its entries so they can be billed again.
create or replace function "better_supabase"."billable_time_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "better_supabase"."time_invoice_entries" d where d."invoice_id" = new."id";
  return new;
end;
$$;
revoke execute on function "better_supabase"."billable_time_release"() from public, anon, authenticated;
create trigger bsb_billable_time_release
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "better_supabase"."billable_time_release"();

-- Sets the hourly rate for a member, a record, both, or the organization
-- (neither), from effective_from (today by default), with what the hour costs
-- the organization (cost_amount, for project costing). The same key and day
-- replaces the rate.

create or replace function "better_supabase"."set_time_rate"(tenant uuid, rate bigint, currency text, user_id uuid default null, subject_type text default null, subject_id text default null, effective_from date default null, cost_amount bigint default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_time_rate.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if set_time_rate.rate is null or set_time_rate.rate < 0 then
    raise exception 'a rate is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.currency is null or set_time_rate.currency !~ '^[A-Z]{3}$' then
    raise exception 'currency must be a three-letter currency code' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.cost_amount < 0 then
    raise exception 'a cost is 0 or more minor units per hour' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if (set_time_rate.subject_type is null) <> (set_time_rate.subject_id is null) then
    raise exception 'name both subject_type and subject_id, or neither' using errcode = '22023', hint = 'TIME_RATE_INVALID';
  end if;
  if set_time_rate.subject_type is not null and not false then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'TIME_RATE_SUBJECT_INVALID';
  end if;
  if set_time_rate.user_id is not null and not exists (
    select 1 from "better_supabase"."memberships" m
    where m."org_id" = set_time_rate.tenant and m."user_id" = set_time_rate.user_id
  ) then
    raise exception 'the user is not a member of this organization' using errcode = '22023', hint = 'TIME_RATE_MEMBER_INVALID';
  end if;
  insert into "better_supabase"."time_rates" ("org_id", "user_id", "subject_type", "subject_id", "rate", "currency", "effective_from", "cost_amount", "created_by")
  values (set_time_rate.tenant, set_time_rate.user_id, set_time_rate.subject_type, set_time_rate.subject_id, set_time_rate.rate, set_time_rate.currency,
    coalesce(set_time_rate.effective_from, current_date), set_time_rate.cost_amount, auth.uid())
  on conflict ("org_id", "user_id", "subject_type", "subject_id", "effective_from")
  do update set "rate" = excluded."rate", "currency" = excluded."currency", "cost_amount" = excluded."cost_amount", "created_by" = excluded."created_by"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) from public, anon;
grant execute on function "better_supabase"."set_time_rate"(uuid, bigint, text, uuid, text, text, date, bigint) to authenticated, service_role;

create or replace function "better_supabase"."delete_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."time_rates" x where x."id" = delete_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'billable_time.manage'), false)) then
    raise exception 'no such rate you can change' using errcode = 'P0002', hint = 'TIME_RATE_NOT_FOUND';
  end if;
  delete from "better_supabase"."time_rates" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_time_rate"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_time_rate"(uuid) to authenticated, service_role;

-- The rate card, newest first per key. Filters narrow it to a member or a
-- record (organization-wide rates are those with neither).
create or replace function "better_supabase"."list_time_rates"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."org_id", 'userId', q."user_id", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'rate', q."rate"::text, 'currency', q."currency", 'effectiveFrom', q."effective_from", 'cost', q."cost_amount"::text, 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."subject_type" nulls first, q."subject_id" nulls first, q."user_id" nulls first, q."effective_from" desc), '[]'::jsonb)
    from (
      select * from "better_supabase"."time_rates" x
      where x."org_id" = list_time_rates.tenant
        and (list_time_rates.user_id is null or x."user_id" = list_time_rates.user_id)
        and (list_time_rates.subject_type is null or (x."subject_type" = list_time_rates.subject_type and x."subject_id" = list_time_rates.subject_id))
      order by x."effective_from" desc
      limit least(greatest(coalesce(list_time_rates.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_time_rates"(uuid, uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_time_rates"(uuid, uuid, text, text, integer) to authenticated, service_role;

-- The rate card as a keyset page, newest effective date first (ADR 1077). Needs
-- billable_time.read. filters is { userId, subjectType, subjectId, currency
-- (each a value or a list), search (record type and id), sort (effectiveFrom,
-- rate), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_time_rates"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_time_rates.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_time_rates.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('currency', 'subjectType') then
      raise exception 'facet is one of currency, subjectType' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
    end if;
    with s as (
      select (case v_facet when 'currency' then (x."currency")::text when 'subjectType' then (coalesce(x."subject_type", ''))::text end) as v
      from "better_supabase"."time_rates" x
      where x."org_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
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
      select 1 from "better_supabase"."time_rates" x
      where x."org_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('effectiveFrom', 'rate') then
    raise exception 'sort is one of effectiveFrom, rate' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."org_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."org_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."org_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from", x."id") > ((v_after ->> 0)::date, (v_after ->> 1)::uuid))
      order by x."effective_from" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'effectiveFrom' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."effective_from")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."org_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."effective_from" <= (v_after ->> 0)::date and ((x."effective_from" < (v_after ->> 0)::date) or (x."effective_from" = (v_after ->> 0)::date and x."id" > (v_after ->> 1)::uuid))))
      order by x."effective_from" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."org_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate", x."id") > ((v_after ->> 0)::bigint, (v_after ->> 1)::uuid))
      order by x."rate" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'rate' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'BILLABLE_TIME_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'userId', x."user_id", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'rate', x."rate"::text, 'currency', x."currency", 'effectiveFrom', x."effective_from", 'cost', x."cost_amount"::text, 'createdBy', x."created_by", 'createdAt', x."created_at") as j, jsonb_build_array((x."rate")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."time_rates" x
      where x."org_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
        and (v_after is null or (x."rate" <= (v_after ->> 0)::bigint and ((x."rate" < (v_after ->> 0)::bigint) or (x."rate" = (v_after ->> 0)::bigint and x."id" > (v_after ->> 1)::uuid))))
      order by x."rate" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."time_rates" x
      where x."org_id" = page_time_rates.tenant
        and (not (v_filters -> 'userId' is not null and jsonb_typeof(v_filters -> 'userId') <> 'null' and not (jsonb_typeof(v_filters -> 'userId') = 'array' and jsonb_array_length(v_filters -> 'userId') = 0)) or x."user_id"::text = any((case when jsonb_typeof(v_filters -> 'userId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'userId')) else array[v_filters ->> 'userId'] end)::text[]))
        and (not (v_filters -> 'subjectType' is not null and jsonb_typeof(v_filters -> 'subjectType') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectType') = 'array' and jsonb_array_length(v_filters -> 'subjectType') = 0)) or (x."subject_type")::text = any((case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectType')) else array[v_filters ->> 'subjectType'] end)::text[]))
        and (not (v_filters -> 'subjectId' is not null and jsonb_typeof(v_filters -> 'subjectId') <> 'null' and not (jsonb_typeof(v_filters -> 'subjectId') = 'array' and jsonb_array_length(v_filters -> 'subjectId') = 0)) or (x."subject_id")::text = any((case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'subjectId')) else array[v_filters ->> 'subjectId'] end)::text[]))
        and (not (v_filters -> 'currency' is not null and jsonb_typeof(v_filters -> 'currency') <> 'null' and not (jsonb_typeof(v_filters -> 'currency') = 'array' and jsonb_array_length(v_filters -> 'currency') = 0)) or (x."currency")::text = any((case when jsonb_typeof(v_filters -> 'currency') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'currency')) else array[v_filters ->> 'currency'] end)::text[]))
        and (v_search is null or x."subject_id" ilike v_search or x."subject_type" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_time_rates"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_time_rates"(uuid, jsonb) to authenticated, service_role;

-- One rate card entry, or a not-found error. Needs billable_time.read.
create or replace function "better_supabase"."get_time_rate"(rate_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."time_rates"%rowtype;
begin
  select * into v_row from "better_supabase"."time_rates" x where x."id" = get_time_rate.rate_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'billable_time.read'), false)) then
    raise exception 'time rate not found' using errcode = 'P0002', hint = 'BILLABLE_TIME_RATE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'userId', v_row."user_id", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'rate', v_row."rate"::text, 'currency', v_row."currency", 'effectiveFrom', v_row."effective_from", 'cost', v_row."cost_amount"::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."get_time_rate"(uuid) from public, anon;
grant execute on function "better_supabase"."get_time_rate"(uuid) to authenticated, service_role;

-- The rate card entry that applies to a member's time on a record on a day:
-- member and record first, then the record, the member, the organization.
create or replace function "better_supabase"."time_rate"(tenant uuid, user_id uuid default null, subject_type text default null, subject_id text default null, on_day date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', time_rate.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read the rate card' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('id', c."id", 'organizationId', c."org_id", 'userId', c."user_id", 'subjectType', c."subject_type", 'subjectId', c."subject_id", 'rate', c."rate"::text, 'currency', c."currency", 'effectiveFrom', c."effective_from", 'cost', c."cost_amount"::text, 'createdBy', c."created_by", 'createdAt', c."created_at") from "better_supabase"."time_rates" c
    where c."org_id" = time_rate.tenant
      and (c."user_id" is null or c."user_id" = time_rate.user_id)
      and (c."subject_type" is null or (c."subject_type" = time_rate.subject_type and c."subject_id" = time_rate.subject_id))
      and c."effective_from" <= coalesce(time_rate.on_day, current_date)
    order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
    limit 1
  );
end;
$$;
revoke execute on function "better_supabase"."time_rate"(uuid, uuid, text, text, date) from public, anon;
grant execute on function "better_supabase"."time_rate"(uuid, uuid, text, text, date) to authenticated, service_role;

-- What invoice_from_time would bill: the lines per currency, their totals,
-- and the billable entries no rate covers. scope: subject ({ type, id }),
-- userId, starts, ends (on started_at) and entryIds.
create or replace function "better_supabase"."unbilled_time"(tenant uuid, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(unbilled_time.scope, '{}'::jsonb);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', unbilled_time.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if unbilled_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return jsonb_build_object(
    'lines', (select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text, 'currency', l.currency, 'amount', round(l.quantity * l.rate)::bigint::text, 'entryIds', l.entry_ids, 'subjectType', l.subject_type, 'subjectId', l.subject_id, 'userId', coalesce(l.member_text, l.user_text)) order by l.currency, l.first_at), '[]'::jsonb)
      from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."org_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l),
    'totals', (select coalesce(jsonb_agg(jsonb_build_object('amount', t.amount::text, 'currency', t.currency) order by t.currency), '[]'::jsonb)
      from (select l.currency, sum(round(l.quantity * l.rate))::bigint as amount
        from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when unbilled_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when unbilled_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when unbilled_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."org_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when unbilled_time.group_by in ('member', 'entry') then u.user_id end,
      case when unbilled_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l group by l.currency) t),
    'unrated', (select coalesce(jsonb_agg(u.id order by u.started_at), '[]'::jsonb)
      from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."org_id" = unbilled_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u where u.rate is null)
  );
end;
$$;
revoke execute on function "better_supabase"."unbilled_time"(uuid, jsonb, text) from public, anon;
grant execute on function "better_supabase"."unbilled_time"(uuid, jsonb, text) to authenticated, service_role;

-- Bills the unbilled time a scope selects on a new draft invoice. attrs go to
-- create_invoice (title, default Time; company; contact; termsDays; note); its currency
-- picks the entries in that currency, and without one the entries must share
-- one. Fails while a selected billable entry has no rate.
create or replace function "better_supabase"."invoice_from_time"(tenant uuid, attrs jsonb, scope jsonb default null, group_by text default 'subject')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_from_time.scope, '{}'::jsonb);
  v_currency text := upper(invoice_from_time.attrs ->> 'currency');
  v_currencies text[];
  v_unrated integer;
  v_lines jsonb;
  v_entries jsonb;
  v_total bigint;
  v_invoice jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_from_time.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if invoice_from_time.group_by not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_from_time.tenant::text, 0));
  select count(*) filter (where u.rate is null), array_agg(distinct u.currency) filter (where u.rate is not null)
    into v_unrated, v_currencies
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."org_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u;
  if v_unrated > 0 then
    raise exception 'some billable entries have no rate; set one on the entry or the rate card' using errcode = '22023', hint = 'TIME_RATE_MISSING';
  end if;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the entries are billed in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity, 'unitAmount', l.rate::text) order by l.first_at), '[]'::jsonb),
    coalesce(jsonb_agg(l.entry_ids), '[]'::jsonb),
    coalesce(sum(round(l.quantity * l.rate)), 0)::bigint
    into v_lines, v_entries, v_total
  from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when invoice_from_time.group_by = 'entry' then min(u.user_id::text) end as user_text,
      case when invoice_from_time.group_by = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when invoice_from_time.group_by = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."org_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when invoice_from_time.group_by in ('member', 'entry') then u.user_id end,
      case when invoice_from_time.group_by = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l
  where l.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no unbilled billable time matches' using errcode = 'P0002', hint = 'BILLABLE_TIME_EMPTY';
  end if;
  select coalesce(jsonb_agg(x.value order by x.value), '[]'::jsonb) into v_entries
  from jsonb_array_elements(v_entries) g, jsonb_array_elements(g.value) x;
  v_invoice := "better_supabase"."create_invoice"(invoice_from_time.tenant,
    (coalesce(invoice_from_time.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_from_time.attrs ->> 'title'), ''), 'Time')), v_lines);
  insert into "better_supabase"."time_invoice_entries" ("entry_id", "org_id", "invoice_id", "rate", "currency", "seconds")
  select u.id, invoice_from_time.tenant, (v_invoice ->> 'id')::uuid, u.rate, u.currency, round(u.seconds)::bigint
  from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."org_id" = invoice_from_time.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
  where u.id::text in (select jsonb_array_elements_text(v_entries));
  null;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'entryIds', v_entries);
end;
$$;
revoke execute on function "better_supabase"."invoice_from_time"(uuid, jsonb, jsonb, text) from public, anon;
grant execute on function "better_supabase"."invoice_from_time"(uuid, jsonb, jsonb, text) to authenticated, service_role;

-- The lines of unbilled time for invoice_from_sources: one per record and rate (or per
-- member or entry), each with its entries. Entries without a rate are left out.
-- Internal: invoices calls it with the permission already checked.
create or replace function "better_supabase"."time_lines_for_invoice"(tenant uuid, scope jsonb, group_by text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(time_lines_for_invoice.scope, '{}'::jsonb);
  v_group text := coalesce(time_lines_for_invoice.group_by, 'subject');
begin
  if v_group not in ('subject', 'member', 'entry') then
    raise exception 'group_by is subject, member or entry' using errcode = '22023', hint = 'BILLABLE_TIME_GROUPING_INVALID';
  end if;
  return coalesce((select jsonb_agg(jsonb_build_object('description', l.description, 'quantity', l.quantity::text, 'unitAmount', l.rate::text,
      'currency', l.currency, 'entryIds', l.entry_ids) order by l.first_at)
    from (
    select min(u.started_at) as first_at, u.currency, u.rate,
      round(sum(u.seconds) / 3600.0, 4) as quantity,
      jsonb_agg(u.id order by u.started_at, u.id) as entry_ids,
      case when v_group = 'entry' then min(u.user_id::text) end as user_text,
      case when v_group = 'member' then min(u.user_id::text) end as member_text,
      min(u.subject_type) as subject_type, min(u.subject_id) as subject_id,
      case
        when v_group = 'entry' then coalesce(min(u.note), 'Time on ' || to_char(min(u.started_at) at time zone 'UTC', 'YYYY-MM-DD'))
        when min(u.subject_type) is null then 'Time'
        else 'Time on ' || min(u.subject_type) || ' ' || min(u.subject_id)
      end as description
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."org_id" = time_lines_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope ->> 'userId' is null or x."user_id" = (v_scope ->> 'userId')::uuid)
      and (v_scope ->> 'starts' is null or x."started_at" >= (v_scope ->> 'starts')::timestamptz)
      and (v_scope ->> 'ends' is null or x."started_at" < (v_scope ->> 'ends')::timestamptz)
      and (v_scope -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'entryIds')))) u
    where u.rate is not null
    group by u.currency, u.rate, u.subject_type, u.subject_id,
      case when v_group in ('member', 'entry') then u.user_id end,
      case when v_group = 'entry' then u.id end
    having round(sum(u.seconds) / 3600.0, 4) > 0) l), '[]'::jsonb);
end;
$$;
revoke execute on function "better_supabase"."time_lines_for_invoice"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."time_lines_for_invoice"(uuid, jsonb, text) to service_role;

-- Marks entries billed on an invoice and returns { entryId, seconds } for each. Only
-- entries that are still unbilled are claimed; a stale list fails.
create or replace function "better_supabase"."claim_time_for_invoice"(tenant uuid, invoice uuid, entry_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_claimed jsonb;
  v_expected integer := jsonb_array_length(claim_time_for_invoice.entry_ids);
begin
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || claim_time_for_invoice.tenant::text, 0));
  with claimed as (
    insert into "better_supabase"."time_invoice_entries" ("entry_id", "org_id", "invoice_id", "rate", "currency", "seconds")
    select u.id, claim_time_for_invoice.tenant, claim_time_for_invoice.invoice, u.rate, u.currency, round(u.seconds)::bigint
    from (
    select x."id" as id, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id,
      x."started_at" as started_at, x."note" as note, extract(epoch from x."ended_at" - x."started_at") as seconds,
      coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as currency
    from "better_supabase"."time_entries" x
    left join lateral (
      select c."rate" as rate, c."currency"::text as currency
      from "better_supabase"."time_rates" c
      where c."org_id" = x."org_id"
        and (c."user_id" is null or c."user_id" = x."user_id")
        and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
        and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
      order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
      limit 1
    ) card on x."rate" is null
    where x."org_id" = claim_time_for_invoice.tenant
      and x."billable" and x."ended_at" is not null and x."archived_at" is null
      and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' is null or (x."subject_type" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'type' and x."subject_id" = jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'subject' ->> 'id'))
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId' is null or x."user_id" = (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'userId')::uuid)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts' is null or x."started_at" >= (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'starts')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends' is null or x."started_at" < (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) ->> 'ends')::timestamptz)
      and (jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds' is null or x."id"::text in (select jsonb_array_elements_text(jsonb_build_object('entryIds', claim_time_for_invoice.entry_ids) -> 'entryIds')))) u
    where u.rate is not null
    returning "entry_id" as entry_id, "seconds" as seconds)
  select coalesce(jsonb_agg(jsonb_build_object('entryId', c.entry_id, 'seconds', c.seconds)), '[]'::jsonb) into v_claimed from claimed c;
  if jsonb_array_length(v_claimed) <> v_expected then
    raise exception 'some time entries were billed in the meantime' using errcode = '55000', hint = 'BILLABLE_TIME_STALE';
  end if;
  return v_claimed;
end;
$$;
revoke execute on function "better_supabase"."claim_time_for_invoice"(uuid, uuid, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."claim_time_for_invoice"(uuid, uuid, jsonb) to service_role;

-- The entries an invoice billed, with the rate and seconds it billed.
create or replace function "better_supabase"."list_invoiced_time"(invoice uuid, page_size integer default 500)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
begin
  select x."org_id" into v_tenant from "better_supabase"."invoices" x where x."id" = list_invoiced_time.invoice;
  if v_tenant is null or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'billable_time.read'), false)) then
    raise exception 'no such invoice you can read' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('entryId', q."entry_id", 'invoiceId', q."invoice_id", 'userId', q.user_id,
      'subjectType', q.subject_type, 'subjectId', q.subject_id, 'startedAt', q.started_at, 'seconds', q."seconds",
      'rate', q."rate"::text, 'currency', q."currency", 'createdAt', q."created_at") order by q.started_at, q."entry_id"), '[]'::jsonb)
    from (
      select d.*, x."user_id" as user_id, x."subject_type" as subject_type, x."subject_id" as subject_id, x."started_at" as started_at
      from "better_supabase"."time_invoice_entries" d join "better_supabase"."time_entries" x on x."id" = d."entry_id"
      where d."invoice_id" = list_invoiced_time.invoice
      order by x."started_at"
      limit least(greatest(coalesce(list_invoiced_time.page_size, 500), 1), 2000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_invoiced_time"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_invoiced_time"(uuid, integer) to authenticated, service_role;

-- Creates the pending charges of every active rule a trigger matches. Safe to
-- call again: one charge per rule and trigger key. trigger is completion (a
-- record completed), percent (a record reached p_percent), date (the day
-- p_day) or source (a cost on a record, with kind expense or purchase).
-- Internal: the triggers and fire_charges call it after their own check.
create or replace function "better_supabase"."generate_charges"(tenant uuid, trigger text, ref_type text default null, ref_id text default null, percent numeric default null, day date default null, kind text default null, subject_type text default null, subject_id text default null, cost_amount bigint default null, cost_currency text default null, source_user uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_ids uuid[] := '{}';
  v_got uuid[];
  v_row "better_supabase"."billing_charges"%rowtype;
begin
  if generate_charges.trigger = 'completion' then
    with made as (
      insert into "better_supabase"."billing_charges" ("org_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."org_id", r."id", r."kind", 'completion:' || r."ref_type" || ':' || r."ref_id",
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."org_id" = generate_charges.tenant and r."active" and r."trigger" = 'completion'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'percent' then
    with made as (
      insert into "better_supabase"."billing_charges" ("org_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "amount", "currency", "description")
      select r."org_id", r."id", r."kind", 'percent:' || r."ref_type" || ':' || r."ref_id" || ':' || r."percent"::text,
        coalesce(r."subject_type", r."ref_type"), coalesce(r."subject_id", r."ref_id"), r."ref_type", r."ref_id",
        r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."org_id" = generate_charges.tenant and r."active" and r."trigger" = 'percent'
        and r."ref_type" = generate_charges.ref_type and r."ref_id" = generate_charges.ref_id
        and r."percent" <= generate_charges.percent
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'date' then
    -- Every occurrence up to the day, so a missed tick catches up.
    with made as (
      insert into "better_supabase"."billing_charges" ("org_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "amount", "currency", "description")
      select r."org_id", r."id", r."kind", 'date:' || o.occurs::date::text,
        r."subject_type", r."subject_id", r."amount", r."currency", coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      cross join lateral generate_series(r."due_on"::timestamp,
        case when r."recurrence" is null then r."due_on"::timestamp else generate_charges.day::timestamp end,
        case r."recurrence" when 'monthly' then interval '1 month' when 'quarterly' then interval '3 months' when 'yearly' then interval '1 year' else interval '1 day' end) o(occurs)
      where r."org_id" = generate_charges.tenant and r."active" and r."trigger" = 'date'
        and o.occurs::date <= generate_charges.day
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  elsif generate_charges.trigger = 'source' then
    with made as (
      insert into "better_supabase"."billing_charges" ("org_id", "rule_id", "kind", "trigger_key", "subject_type", "subject_id", "source_type", "source_id", "source_user", "amount", "cost_amount", "currency", "description")
      select r."org_id", r."id", r."kind", 'source:' || generate_charges.ref_type || ':' || generate_charges.ref_id,
        generate_charges.subject_type, generate_charges.subject_id, generate_charges.ref_type, generate_charges.ref_id, generate_charges.source_user,
        round(generate_charges.cost_amount * (10000 + r."markup_bps") / 10000.0)::bigint, generate_charges.cost_amount, generate_charges.cost_currency,
        coalesce(r."description", r."name")
      from "better_supabase"."billing_charge_rules" r
      where r."org_id" = generate_charges.tenant and r."active" and r."trigger" = 'source'
        and r."kind" = generate_charges.kind
        and (r."subject_type" is null or (r."subject_type" = generate_charges.subject_type and r."subject_id" = generate_charges.subject_id))
      on conflict ("rule_id", "trigger_key") do nothing
      returning "id")
    select coalesce(array_agg(m."id"), '{}') into v_got from made m;
    v_ids := v_ids || v_got;
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_ids));
end;
$$;
revoke execute on function "better_supabase"."generate_charges"(uuid, text, text, text, numeric, date, text, text, text, bigint, text, uuid) from public, anon, authenticated;

-- Fires the rules a trigger matches by hand or from an event: attrs is
-- { trigger, refType, refId, percent, day, kind, subjectType, subjectId,
-- costAmount, costCurrency, userId }. Returns the charges it created, none when
-- every charge already exists. Needs billable_time.manage.
create or replace function "better_supabase"."fire_charges"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_trigger text := fire_charges.attrs ->> 'trigger';
  v_kind text := fire_charges.attrs ->> 'kind';
  v_cost bigint;
  v_percent numeric;
  v_day date;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', fire_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to fire charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if v_trigger is null or v_trigger not in ('completion', 'date', 'percent', 'source') then
    raise exception 'trigger is completion, date, percent or source' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger in ('completion', 'percent', 'source') and (fire_charges.attrs ->> 'refType' is null or fire_charges.attrs ->> 'refId' is null) then
    raise exception 'name refType and refId' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if v_trigger = 'percent' then
    v_percent := (fire_charges.attrs ->> 'percent')::numeric;
    if v_percent is null or v_percent <= 0 or v_percent > 100 then
      raise exception 'percent is above 0 and at most 100' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'source' then
    v_cost := (fire_charges.attrs ->> 'costAmount')::bigint;
    if v_kind is null or v_kind not in ('expense', 'purchase') or v_cost is null or v_cost < 0
      or fire_charges.attrs ->> 'costCurrency' is null or fire_charges.attrs ->> 'costCurrency' !~ '^[A-Z]{3}$' then
      raise exception 'a source needs kind expense or purchase, costAmount and costCurrency' using errcode = '22023', hint = 'CHARGE_INVALID';
    end if;
  end if;
  if v_trigger = 'date' then
    v_day := coalesce((fire_charges.attrs ->> 'day')::date, current_date);
  end if;
  return "better_supabase"."generate_charges"(fire_charges.tenant, v_trigger, fire_charges.attrs ->> 'refType', fire_charges.attrs ->> 'refId', v_percent, v_day,
    v_kind, fire_charges.attrs ->> 'subjectType', fire_charges.attrs ->> 'subjectId', v_cost, fire_charges.attrs ->> 'costCurrency',
    coalesce((fire_charges.attrs ->> 'userId')::uuid, auth.uid()));
end;
$$;
revoke execute on function "better_supabase"."fire_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."fire_charges"(uuid, jsonb) to authenticated, service_role;

-- Creates a charge rule, or changes the one rule_id names. Needs
-- billable_time.manage.
create or replace function "better_supabase"."save_charge_rule"(tenant uuid, attrs jsonb, rule_id uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_old "better_supabase"."billing_charge_rules"%rowtype;
  v_row "better_supabase"."billing_charge_rules"%rowtype;
  v_a jsonb := coalesce(save_charge_rule.attrs, '{}'::jsonb);
  v_kind text;
  v_trigger text;
  v_subject_type text;
  v_subject_id text;
  v_ref_type text;
  v_ref_id text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', save_charge_rule.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to change charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if save_charge_rule.rule_id is not null then
    select * into v_old from "better_supabase"."billing_charge_rules" x where x."id" = save_charge_rule.rule_id and x."org_id" = save_charge_rule.tenant;
    if not found then
      raise exception 'no such charge rule' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
    end if;
  end if;
  v_kind := coalesce(v_a ->> 'kind', v_old."kind");
  v_trigger := coalesce(v_a ->> 'trigger', v_old."trigger");
  v_subject_type := case when v_a ? 'subjectType' then v_a ->> 'subjectType' else v_old."subject_type" end;
  v_subject_id := case when v_a ? 'subjectId' then v_a ->> 'subjectId' else v_old."subject_id" end;
  v_ref_type := case when v_a ? 'refType' then v_a ->> 'refType' else v_old."ref_type" end;
  v_ref_id := case when v_a ? 'refId' then v_a ->> 'refId' else v_old."ref_id" end;
  if v_subject_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_subject_type, v_subject_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  if v_ref_type is not null and not coalesce(null::text = (save_charge_rule.tenant)::text and "better_supabase"."can_subject"(v_ref_type, v_ref_id, 'read'), false) then
    raise exception 'the record is unknown or not in this organization' using errcode = '22023', hint = 'CHARGE_SUBJECT_INVALID';
  end if;
  begin
    if save_charge_rule.rule_id is null then
      insert into "better_supabase"."billing_charge_rules" ("org_id", "name", "kind", "trigger", "subject_type", "subject_id", "ref_type", "ref_id", "due_on", "recurrence", "percent", "amount", "currency", "markup_bps", "description", "active", "created_by")
      values (save_charge_rule.tenant, v_a ->> 'name', v_kind, v_trigger, v_subject_type, v_subject_id, v_ref_type, v_ref_id,
        (v_a ->> 'dueOn')::date, v_a ->> 'recurrence', (v_a ->> 'percent')::numeric, (v_a ->> 'amount')::bigint, upper(v_a ->> 'currency'),
        case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, 0) end,
        v_a ->> 'description', coalesce((v_a ->> 'active')::boolean, true), auth.uid())
      returning * into v_row;
    else
      update "better_supabase"."billing_charge_rules" x set "name" = coalesce(v_a ->> 'name', x."name"), "kind" = v_kind, "trigger" = v_trigger,
        "subject_type" = v_subject_type, "subject_id" = v_subject_id, "ref_type" = v_ref_type, "ref_id" = v_ref_id,
        "due_on" = coalesce((v_a ->> 'dueOn')::date, x."due_on"), "recurrence" = case when v_a ? 'recurrence' then v_a ->> 'recurrence' else x."recurrence" end,
        "percent" = coalesce((v_a ->> 'percent')::numeric, x."percent"), "amount" = coalesce((v_a ->> 'amount')::bigint, x."amount"),
        "currency" = coalesce(upper(v_a ->> 'currency'), x."currency"), "markup_bps" = case when v_kind = 'fixed_fee' then null else coalesce((v_a ->> 'markupBps')::integer, x."markup_bps", 0) end,
        "description" = case when v_a ? 'description' then v_a ->> 'description' else x."description" end, "active" = coalesce((v_a ->> 'active')::boolean, x."active")
      where x."id" = save_charge_rule.rule_id
      returning * into v_row;
    end if;
  exception when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range or invalid_datetime_format then
    raise exception 'the rule is incomplete: a fixed fee needs an amount and currency and a trigger other than source, a pass-through needs trigger source, completion and percent need a record, percent a percentage, date a due day' using errcode = '22023', hint = 'CHARGE_RULE_INVALID';
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."save_charge_rule"(uuid, jsonb, uuid) from public, anon;
grant execute on function "better_supabase"."save_charge_rule"(uuid, jsonb, uuid) to authenticated, service_role;

-- Deletes a rule that has made no charge; turn a used rule off with
-- save_charge_rule instead. Needs billable_time.manage.
create or replace function "better_supabase"."delete_charge_rule"(rule_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."billing_charge_rules"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."billing_charge_rules" x where x."id" = delete_charge_rule.rule_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'billable_time.manage'), false)) then
    raise exception 'no such charge rule you can change' using errcode = 'P0002', hint = 'CHARGE_RULE_NOT_FOUND';
  end if;
  if exists (select 1 from "better_supabase"."billing_charges" y where y."rule_id" = v_row."id") then
    raise exception 'the rule has made charges; turn it off instead' using errcode = 'PT409', hint = 'CHARGE_RULE_IN_USE';
  end if;
  delete from "better_supabase"."billing_charge_rules" x where x."id" = v_row."id";
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'name', v_row."name", 'kind', v_row."kind", 'trigger', v_row."trigger", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'refType', v_row."ref_type", 'refId', v_row."ref_id", 'dueOn', v_row."due_on", 'recurrence', v_row."recurrence", 'percent', v_row."percent"::text, 'amount', v_row."amount"::text, 'currency', v_row."currency", 'markupBps', v_row."markup_bps", 'description', v_row."description", 'active', v_row."active", 'createdBy', v_row."created_by", 'createdAt', v_row."created_at");
end;
$$;
revoke execute on function "better_supabase"."delete_charge_rule"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_charge_rule"(uuid) to authenticated, service_role;

-- The charge rules, newest first. Needs billable_time.read.
create or replace function "better_supabase"."list_charge_rules"(tenant uuid, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charge_rules.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charge rules' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."org_id", 'name', q."name", 'kind', q."kind", 'trigger', q."trigger", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'refType', q."ref_type", 'refId', q."ref_id", 'dueOn', q."due_on", 'recurrence', q."recurrence", 'percent', q."percent"::text, 'amount', q."amount"::text, 'currency', q."currency", 'markupBps', q."markup_bps", 'description', q."description", 'active', q."active", 'createdBy', q."created_by", 'createdAt', q."created_at") order by q."created_at" desc, q."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."billing_charge_rules" x
      where x."org_id" = list_charge_rules.tenant
        and (list_charge_rules.subject_type is null or (x."subject_type" = list_charge_rules.subject_type and x."subject_id" = list_charge_rules.subject_id))
      order by x."created_at" desc, x."id"
      limit least(greatest(coalesce(list_charge_rules.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_charge_rules"(uuid, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_charge_rules"(uuid, text, text, integer) to authenticated, service_role;

-- The charge queue, oldest first. status and a record narrow it. Needs
-- billable_time.read.
create or replace function "better_supabase"."list_charges"(tenant uuid, status text default null, subject_type text default null, subject_id text default null, page_size integer default 200)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_charges.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', q."id", 'organizationId', q."org_id", 'ruleId', q."rule_id", 'kind', q."kind", 'triggerKey', q."trigger_key", 'subjectType', q."subject_type", 'subjectId', q."subject_id", 'sourceType', q."source_type", 'sourceId', q."source_id", 'amount', q."amount"::text, 'cost', q."cost_amount"::text, 'currency', q."currency", 'description', q."description", 'status', q."status", 'invoiceId', q."invoice_id", 'approvedBy', q."approved_by", 'approvedAt', q."approved_at", 'createdAt', q."created_at") order by q."created_at", q."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."billing_charges" x
      where x."org_id" = list_charges.tenant
        and (list_charges.status is null or x."status" = list_charges.status)
        and (list_charges.subject_type is null or (x."subject_type" = list_charges.subject_type and x."subject_id" = list_charges.subject_id))
      order by x."created_at", x."id"
      limit least(greatest(coalesce(list_charges.page_size, 200), 1), 1000)
    ) q
  );
end;
$$;
revoke execute on function "better_supabase"."list_charges"(uuid, text, text, text, integer) from public, anon;
grant execute on function "better_supabase"."list_charges"(uuid, text, text, text, integer) to authenticated, service_role;

-- Approves pending charges for billing. Needs billable_time.approve, which
-- invoicing does not grant. A charge for a cost someone logged can't be
-- approved by that member. A charge that isn't pending fails the call.
create or replace function "better_supabase"."approve_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(approve_charges.charge_ids) x);
  v_row "better_supabase"."billing_charges"%rowtype;
  v_done uuid[] := '{}';
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', approve_charges.tenant, 'billable_time.approve'), false)) then
    raise exception 'not allowed to approve charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  if coalesce(array_length(v_ids, 1), 0) = 0 then
    raise exception 'name the charges to approve' using errcode = '22023', hint = 'CHARGE_INVALID';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and exists (
    select 1 from "better_supabase"."billing_charges" x where x."id" = any(v_ids) and x."org_id" = approve_charges.tenant and x."source_user" = auth.uid()
  ) then
    raise exception 'a member can''t approve the charge for a cost they logged' using errcode = '42501', hint = 'CHARGE_SELF_APPROVAL';
  end if;
  for v_row in
    update "better_supabase"."billing_charges" x set "status" = 'approved', "approved_by" = auth.uid(), "approved_at" = now()
    where x."id" = any(v_ids) and x."org_id" = approve_charges.tenant and x."status" = 'pending'
    returning *
  loop
    v_done := v_done || v_row."id";
    null;
  end loop;
  if coalesce(array_length(v_done, 1), 0) <> cardinality(v_ids) then
    raise exception 'some charges are unknown or not pending' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "better_supabase"."approve_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."approve_charges"(uuid, jsonb) to authenticated, service_role;

-- Voids pending or approved charges, which keeps them out of invoices. Needs
-- billable_time.manage.
create or replace function "better_supabase"."void_charges"(tenant uuid, charge_ids jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids uuid[] := (select coalesce(array_agg(x::uuid), '{}'::uuid[]) from jsonb_array_elements_text(void_charges.charge_ids) x);
  v_done uuid[];
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', void_charges.tenant, 'billable_time.manage'), false)) then
    raise exception 'not allowed to void charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  with changed as (
    update "better_supabase"."billing_charges" x set "status" = 'voided'
    where x."id" = any(v_ids) and x."org_id" = void_charges.tenant and x."status" in ('pending', 'approved')
    returning x."id")
  select coalesce(array_agg(y."id"), '{}') into v_done from changed y;
  if cardinality(v_done) <> cardinality(v_ids) then
    raise exception 'some charges are unknown, invoiced or already voided' using errcode = 'PT409', hint = 'CHARGE_STATE';
  end if;
  return (select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'ruleId', x."rule_id", 'kind', x."kind", 'triggerKey', x."trigger_key", 'subjectType', x."subject_type", 'subjectId', x."subject_id", 'sourceType', x."source_type", 'sourceId', x."source_id", 'amount', x."amount"::text, 'cost', x."cost_amount"::text, 'currency', x."currency", 'description', x."description", 'status', x."status", 'invoiceId', x."invoice_id", 'approvedBy', x."approved_by", 'approvedAt', x."approved_at", 'createdAt', x."created_at") order by x."created_at", x."id"), '[]'::jsonb) from "better_supabase"."billing_charges" x where x."id" = any(v_done));
end;
$$;
revoke execute on function "better_supabase"."void_charges"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."void_charges"(uuid, jsonb) to authenticated, service_role;

-- Bills the approved charges a scope selects on a new draft invoice, one line
-- per charge. scope: subject ({ type, id }) and chargeIds. attrs go to
-- create_invoice as for invoice_from_time. A deposit invoice made elsewhere
-- creates no charge. Needs billable_time.invoice.
create or replace function "better_supabase"."invoice_charges"(tenant uuid, attrs jsonb, scope jsonb default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_scope jsonb := coalesce(invoice_charges.scope, '{}'::jsonb);
  v_currency text := upper(invoice_charges.attrs ->> 'currency');
  v_currencies text[];
  v_lines jsonb;
  v_ids uuid[];
  v_total bigint;
  v_invoice jsonb;
  v_row "better_supabase"."billing_charges"%rowtype;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', invoice_charges.tenant, 'billable_time.invoice'), false)) then
    raise exception 'not allowed to invoice charges' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('billable_time:' || invoice_charges.tenant::text, 0));
  select array_agg(distinct p.currency::text) into v_currencies from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "better_supabase"."billing_charges" x
    where x."org_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p;
  if v_currency is null then
    if coalesce(array_length(v_currencies, 1), 0) > 1 then
      raise exception 'the charges are in several currencies; name one' using errcode = '22023', hint = 'BILLABLE_TIME_CURRENCIES';
    end if;
    v_currency := v_currencies[1];
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('description', p.description, 'quantity', 1, 'unitAmount', p.amount::text) order by p.at, p.id), '[]'::jsonb),
    coalesce(array_agg(p.id), '{}'::uuid[]), coalesce(sum(p.amount), 0)::bigint
    into v_lines, v_ids, v_total
  from (select x."id" as id, x."currency" as currency, x."amount" as amount, x."description" as description, x."created_at" as at
    from "better_supabase"."billing_charges" x
    where x."org_id" = invoice_charges.tenant and x."status" = 'approved'
      and (v_scope -> 'subject' is null or (x."subject_type" = v_scope -> 'subject' ->> 'type' and x."subject_id" = v_scope -> 'subject' ->> 'id'))
      and (v_scope -> 'chargeIds' is null or x."id"::text in (select jsonb_array_elements_text(v_scope -> 'chargeIds')))) p where p.currency = v_currency;
  if jsonb_array_length(v_lines) = 0 then
    raise exception 'no approved charges match' using errcode = 'P0002', hint = 'CHARGE_EMPTY';
  end if;
  v_invoice := "better_supabase"."create_invoice"(invoice_charges.tenant,
    (coalesce(invoice_charges.attrs, '{}'::jsonb) - 'origin') || jsonb_build_object('currency', v_currency,
      'title', coalesce(nullif(trim(invoice_charges.attrs ->> 'title'), ''), 'Charges')), v_lines);
  for v_row in
    update "better_supabase"."billing_charges" x set "status" = 'invoiced', "invoice_id" = (v_invoice ->> 'id')::uuid
    where x."id" = any(v_ids)
    returning *
  loop
    null;
  end loop;
  return jsonb_build_object('invoiceId', v_invoice ->> 'id', 'currency', v_currency, 'total', v_total::text, 'chargeIds', to_jsonb(v_ids));
end;
$$;
revoke execute on function "better_supabase"."invoice_charges"(uuid, jsonb, jsonb) from public, anon;
grant execute on function "better_supabase"."invoice_charges"(uuid, jsonb, jsonb) to authenticated, service_role;

-- Voiding an invoice returns its charges to approved so they can be billed again.
create or replace function "better_supabase"."billing_charge_release"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update "better_supabase"."billing_charges" x set "status" = 'approved', "invoice_id" = null
  where x."invoice_id" = new."id" and x."status" = 'invoiced';
  return new;
end;
$$;
revoke execute on function "better_supabase"."billing_charge_release"() from public, anon, authenticated;
create trigger "bsb_billing_charge_release"
  after update of "status" on "better_supabase"."invoices"
  for each row when (new."status" = 'void' and old."status" <> 'void')
  execute function "better_supabase"."billing_charge_release"();

-- The work in progress of unbilled time on as_of (today by default): the
-- finished, billable entries started on or before it that no invoice has
-- billed, per currency at the rate card's cost and at the billing rate (an
-- entry's own rate first). Entries without a cost or a rate are counted in
-- uncostedHours and unratedHours and left out of the amounts. Stock
-- consumed into production is not part of it (ADR 0144).
create or replace function "better_supabase"."wip_valuation"(tenant uuid, as_of date default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_as_of date := coalesce(wip_valuation.as_of, current_date);
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', wip_valuation.tenant, 'billable_time.read'), false)) then
    raise exception 'not allowed to read billable time' using errcode = '42501', hint = 'BILLABLE_TIME_FORBIDDEN';
  end if;
  return (
    with open as (
      select extract(epoch from x."ended_at" - x."started_at") as seconds,
        card.cost, card.currency as cost_currency,
        coalesce(x."rate", card.rate) as rate, coalesce(x."rate_currency", card.currency) as rate_currency
      from "better_supabase"."time_entries" x
      left join lateral (
        select c."cost_amount" as cost, c."rate" as rate, c."currency"::text as currency
        from "better_supabase"."time_rates" c
        where c."org_id" = x."org_id"
          and (c."user_id" is null or c."user_id" = x."user_id")
          and (c."subject_type" is null or (c."subject_type" = x."subject_type" and c."subject_id" = x."subject_id"))
          and c."effective_from" <= (x."started_at" at time zone 'UTC')::date
        order by (c."subject_type" is not null) desc, (c."user_id" is not null) desc, c."effective_from" desc
        limit 1
      ) card on true
      where x."org_id" = wip_valuation.tenant
        and x."billable" and x."ended_at" is not null and x."archived_at" is null
        and (x."started_at" at time zone 'UTC')::date <= v_as_of
        and not exists (select 1 from "better_supabase"."time_invoice_entries" d where d."entry_id" = x."id")
    ),
    amounts as (
      select o.cost_currency as currency, round(o.seconds / 3600.0 * o.cost)::bigint as cost, 0::bigint as billable
      from open o where o.cost is not null
      union all
      select o.rate_currency, 0, round(o.seconds / 3600.0 * o.rate)::bigint
      from open o where o.rate is not null
    )
    select jsonb_build_object(
      'asOf', v_as_of,
      'hours', (select round(coalesce(sum(o.seconds), 0) / 3600.0, 2) from open o),
      'uncostedHours', (select round(coalesce(sum(o.seconds) filter (where o.cost is null), 0) / 3600.0, 2) from open o),
      'unratedHours', (select round(coalesce(sum(o.seconds) filter (where o.rate is null), 0) / 3600.0, 2) from open o),
      'totals', (select coalesce(jsonb_agg(jsonb_build_object('currency', t.currency, 'cost', t.cost::text, 'billable', t.billable::text) order by t.currency), '[]'::jsonb)
        from (select a.currency, sum(a.cost)::bigint as cost, sum(a.billable)::bigint as billable from amounts a group by a.currency) t)
    )
  );
end;
$$;
revoke execute on function "better_supabase"."wip_valuation"(uuid, date) from public, anon;
grant execute on function "better_supabase"."wip_valuation"(uuid, date) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."time_rates" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_rates" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_rates" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_rates" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."time_invoice_entries" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."time_invoice_entries" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."time_invoice_entries" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."time_invoice_entries" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."billing_charge_rules" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."billing_charge_rules" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."billing_charge_rules" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."billing_charge_rules" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."billing_charges" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('billable_time.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."billing_charges" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."billing_charges" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."billing_charges" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_119_billable_time.sql
-- better-supabase module: billable-time
-- @bsb-block-data billable-time
-- @bsb-hash sha256:e03d1cc092ec5ad01389ac485d7354915fad1cc6732344906a9f3d41034c5eb8
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('billable-time', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
