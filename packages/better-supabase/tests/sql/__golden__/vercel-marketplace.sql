-- ==== alone: schema supabase/schemas/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block vercel-marketplace@4 managed
-- @bsb-hash sha256:b9dbb0d63bfb46fafc7c41cdee48f2b2751fdcad8d98d97851055e2c09b64c52
-- Vercel Marketplace provider state: installations per configuration id, provisioned resources with their tenant and secret handles, access tokens sealed in Vault, plans, invoices kept by event time and meter reports sent to Vercel per period. Only the service role calls it; createVercelMarketplace() in better-supabase/blocks/vercel-marketplace serves the Partner API, verifies webhooks, exchanges SSO codes and reports usage.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Vercel Marketplace: the teams that installed the integration, the resources
-- they provisioned, the plans, Vercel's invoices and the meter reports sent to
-- Vercel. Only the service role writes; the app's own tables point at an
-- installation through its tenant.
create table "better_supabase"."marketplace_installations" (
  "id" uuid primary key default gen_random_uuid(),
  "configuration_id" text not null unique,
  "team_id" text,
  "user_id" text,
  "tenant" text,
  "status" text not null default 'active' constraint bsb_marketplace_installations_status_check check ("status" in ('active', 'suspended', 'removed')),
  "metadata" jsonb not null default '{}'::jsonb,
  "removed_at" timestamptz,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."marketplace_installations" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_installations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant_created: the installation created its tenant, so removing the
-- installation may delete it. access_token_secret_id: the Vault secret with
-- the access token Vercel handed out at installation.
alter table "better_supabase"."marketplace_installations" add column "tenant_created" boolean not null default false;
alter table "better_supabase"."marketplace_installations" add column "access_token_secret_id" uuid;
create index marketplace_installations_tenant_idx on "better_supabase"."marketplace_installations" ("tenant") where "tenant" is not null;
alter table "better_supabase"."marketplace_installations" enable row level security;
revoke all on "better_supabase"."marketplace_installations" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_installations" to service_role;

create table "better_supabase"."marketplace_plans" (
  "id" text primary key,
  "name" text not null,
  "kind" text not null default 'subscription' constraint bsb_marketplace_plans_kind_check check ("kind" in ('subscription', 'prepayment')),
  "details" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."marketplace_plans" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
alter table "better_supabase"."marketplace_plans" enable row level security;
revoke all on "better_supabase"."marketplace_plans" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_plans" to service_role;

create table "better_supabase"."marketplace_resources" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "external_id" text not null,
  "name" text not null,
  "plan_id" text references "better_supabase"."marketplace_plans" ("id") on delete set null,
  "status" text not null default 'ready' constraint bsb_marketplace_resources_status_check check ("status" in ('pending', 'ready', 'suspended', 'deleted')),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "external_id")
);
alter table "better_supabase"."marketplace_resources" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_resources"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant: the app's tenant the provision hook created or chose for the
-- resource. secret_refs: the app's handles for the secrets it handed out
-- (never the values), so a rotation can revoke the previous ones.
alter table "better_supabase"."marketplace_resources" add column "tenant" text;
alter table "better_supabase"."marketplace_resources" add column "tenant_created" boolean not null default false;
alter table "better_supabase"."marketplace_resources" add column "secret_refs" jsonb not null default '[]'::jsonb;
create index marketplace_resources_plan_idx on "better_supabase"."marketplace_resources" ("plan_id") where "plan_id" is not null;
alter table "better_supabase"."marketplace_resources" enable row level security;
revoke all on "better_supabase"."marketplace_resources" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_resources" to service_role;

create table "better_supabase"."marketplace_invoices" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "external_id" text not null,
  "state" text not null default 'pending',
  "period_starts_at" timestamptz,
  "period_ends_at" timestamptz,
  "total_minor" bigint not null default 0,
  "currency" text not null default 'USD',
  "items" jsonb not null default '[]'::jsonb,
  "event_at" timestamptz not null default now(),
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "external_id")
);
alter table "better_supabase"."marketplace_invoices" add constraint "bsb_vercel_marketplace_invoice_currency"
  check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."marketplace_invoices" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_invoices"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
alter table "better_supabase"."marketplace_invoices" enable row level security;
revoke all on "better_supabase"."marketplace_invoices" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_invoices" to service_role;

create table "better_supabase"."marketplace_meter_reports" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "resource_external_id" text not null default '',
  "meter_id" text not null,
  "period_starts_at" timestamptz not null,
  "period_ends_at" timestamptz not null,
  "quantity" numeric not null constraint bsb_marketplace_meter_reports_quantity_check check ("quantity" >= 0),
  "reported_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at")
);
-- reported_quantity: the total Vercel accepted for the period, so the next
-- report sends the rest as dayValue.
alter table "better_supabase"."marketplace_meter_reports" add column "reported_quantity" numeric not null default 0;
alter table "better_supabase"."marketplace_meter_reports" enable row level security;
revoke all on "better_supabase"."marketplace_meter_reports" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_meter_reports" to service_role;

-- Records an installation (or reactivates a removed one) for a configuration id.
create or replace function "better_supabase"."upsert_marketplace_installation"(configuration_id text, team_id text default null, user_id text default null, tenant text default null, metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."marketplace_installations";
  v_inserted boolean;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  v_inserted := not exists (select 1 from "better_supabase"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_installation.configuration_id);
  insert into "better_supabase"."marketplace_installations" ("configuration_id", "team_id", "user_id", "tenant", "metadata")
  values (upsert_marketplace_installation.configuration_id, upsert_marketplace_installation.team_id, upsert_marketplace_installation.user_id, upsert_marketplace_installation.tenant, coalesce(upsert_marketplace_installation.metadata, '{}'::jsonb))
  on conflict ("configuration_id") do update set
    "team_id" = coalesce(excluded."team_id", "better_supabase"."marketplace_installations"."team_id"),
    "user_id" = coalesce(excluded."user_id", "better_supabase"."marketplace_installations"."user_id"),
    "tenant" = coalesce(excluded."tenant", "better_supabase"."marketplace_installations"."tenant"),
    "metadata" = "better_supabase"."marketplace_installations"."metadata" || excluded."metadata",
    "status" = case when "better_supabase"."marketplace_installations"."status" = 'removed' then 'active' else "better_supabase"."marketplace_installations"."status" end,
    "removed_at" = case when "better_supabase"."marketplace_installations"."status" = 'removed' then null else "better_supabase"."marketplace_installations"."removed_at" end
  returning * into v_row;
  if v_inserted then
    null;
  else
    null;
  end if;
  return to_jsonb(v_row);
end;
$$;

-- The installation for a configuration id, or null.
create or replace function "better_supabase"."marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (select to_jsonb(x) from "better_supabase"."marketplace_installations" x where x."configuration_id" = marketplace_installation.configuration_id);
end;
$$;

-- Marks the installation removed and its resources deleted (Vercel
-- integration-configuration.removed); the rows stay for invoices and audit.
create or replace function "better_supabase"."delete_marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_installations" x set "status" = 'removed', "removed_at" = coalesce(x."removed_at", now())
  where x."configuration_id" = delete_marketplace_installation.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  if v_row."access_token_secret_id" is not null then
    delete from vault.secrets vs where vs.id = v_row."access_token_secret_id";
    update "better_supabase"."marketplace_installations" x set "access_token_secret_id" = null where x."id" = v_row."id"
    returning * into v_row;
  end if;
  update "better_supabase"."marketplace_resources" y set "status" = 'deleted' where y."installation_id" = v_row."id" and y."status" <> 'deleted';
  null;
  return to_jsonb(v_row);
end;
$$;

-- Creates or updates a plan Vercel bills against.
create or replace function "better_supabase"."upsert_marketplace_plan"(id text, name text, kind text default 'subscription', details jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."marketplace_plans";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  insert into "better_supabase"."marketplace_plans" ("id", "name", "kind", "details")
  values (upsert_marketplace_plan.id, upsert_marketplace_plan.name, coalesce(upsert_marketplace_plan.kind, 'subscription'), coalesce(upsert_marketplace_plan.details, '{}'::jsonb))
  on conflict ("id") do update set "name" = excluded."name", "kind" = excluded."kind", "details" = excluded."details"
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Provisions or updates a resource of an installation.
create or replace function "better_supabase"."upsert_marketplace_resource"(configuration_id text, external_id text, name text, plan_id text default null, status text default 'ready', metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_resource.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "better_supabase"."marketplace_resources" ("installation_id", "external_id", "name", "plan_id", "status", "metadata")
  values (v_installation, upsert_marketplace_resource.external_id, upsert_marketplace_resource.name, upsert_marketplace_resource.plan_id, coalesce(upsert_marketplace_resource.status, 'ready'), coalesce(upsert_marketplace_resource.metadata, '{}'::jsonb))
  on conflict ("installation_id", "external_id") do update set
    "name" = excluded."name",
    "plan_id" = coalesce(excluded."plan_id", "better_supabase"."marketplace_resources"."plan_id"),
    "status" = excluded."status",
    "metadata" = "better_supabase"."marketplace_resources"."metadata" || excluded."metadata"
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Stores an invoice Vercel sent, or its newer state. total_minor is the total
-- in the currency's minor units. An older event never overwrites a newer one
-- (event_at guard), so redelivery in any order is safe.

create or replace function "better_supabase"."record_marketplace_invoice"(configuration_id text, external_id text, state text, period_start timestamptz default null, period_end timestamptz default null, total_minor bigint default null, currency text default null, items jsonb default null, event_at timestamptz default now())
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_invoices";
  v_before text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = record_marketplace_invoice.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  select y."state" into v_before from "better_supabase"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  insert into "better_supabase"."marketplace_invoices" ("installation_id", "external_id", "state", "period_starts_at", "period_ends_at", "total_minor", "currency", "items", "event_at")
  values (v_installation, record_marketplace_invoice.external_id, record_marketplace_invoice.state, record_marketplace_invoice.period_start, record_marketplace_invoice.period_end, coalesce(record_marketplace_invoice.total_minor, 0), coalesce(upper(record_marketplace_invoice.currency), 'USD'), coalesce(record_marketplace_invoice.items, '[]'::jsonb), coalesce(record_marketplace_invoice.event_at, now()))
  on conflict ("installation_id", "external_id") do update set
    "state" = excluded."state",
    "period_starts_at" = coalesce(excluded."period_starts_at", "better_supabase"."marketplace_invoices"."period_starts_at"),
    "period_ends_at" = coalesce(excluded."period_ends_at", "better_supabase"."marketplace_invoices"."period_ends_at"),
    "total_minor" = case when record_marketplace_invoice.total_minor is null then "better_supabase"."marketplace_invoices"."total_minor" else excluded."total_minor" end,
    "currency" = case when record_marketplace_invoice.currency is null then "better_supabase"."marketplace_invoices"."currency" else excluded."currency" end,
    "items" = case when record_marketplace_invoice.items is null then "better_supabase"."marketplace_invoices"."items" else excluded."items" end,
    "event_at" = excluded."event_at"
  where "better_supabase"."marketplace_invoices"."event_at" <= excluded."event_at"
  returning * into v_row;
  if v_row."id" is null then
    select y.* into v_row from "better_supabase"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  elsif v_before is distinct from v_row."state" then
    null;
  end if;
  return to_jsonb(v_row) || jsonb_build_object('total_minor', v_row."total_minor"::text);
end;
$$;

-- Records a meter quantity for a period before it is sent to Vercel. The same
-- installation, resource, meter and period keep one row, so a retry updates it.
create or replace function "better_supabase"."record_marketplace_meter_report"(configuration_id text, meter_id text, period_start timestamptz, period_end timestamptz, quantity numeric, resource_external_id text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_meter_reports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = record_marketplace_meter_report.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "better_supabase"."marketplace_meter_reports" ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at", "quantity")
  values (v_installation, coalesce(record_marketplace_meter_report.resource_external_id, ''), record_marketplace_meter_report.meter_id, record_marketplace_meter_report.period_start, record_marketplace_meter_report.period_end, record_marketplace_meter_report.quantity)
  on conflict ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at") do update set
    "quantity" = excluded."quantity",
    "reported_at" = case when "better_supabase"."marketplace_meter_reports"."quantity" = excluded."quantity" then "better_supabase"."marketplace_meter_reports"."reported_at" end
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Marks reports as sent once Vercel accepted them, at their current quantity.
create or replace function "better_supabase"."mark_marketplace_meter_reported"(ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_meter_reports" x set "reported_at" = now(), "reported_quantity" = x."quantity" where x."id" = any (mark_marketplace_meter_reported.ids) and x."reported_at" is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Records what Vercel accepted: reports is [{ id, quantity }], the totals
-- sent. A report whose quantity grew since stays unreported, with the rest
-- left for the next call.
create or replace function "better_supabase"."mark_marketplace_meter_sent"(reports jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_meter_reports" x set
    "reported_quantity" = (y.value ->> 'quantity')::numeric,
    "reported_at" = case when x."quantity" = (y.value ->> 'quantity')::numeric then now() end
  from jsonb_array_elements(coalesce(mark_marketplace_meter_sent.reports, '[]'::jsonb)) y
  where x."id" = (y.value ->> 'id')::uuid;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Reports Vercel has not accepted yet, oldest period first.
create or replace function "better_supabase"."unreported_marketplace_meter_reports"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(x) order by x."period_starts_at", x."meter_id"), '[]'::jsonb)
    from "better_supabase"."marketplace_meter_reports" x join "better_supabase"."marketplace_installations" y on y."id" = x."installation_id"
    where y."configuration_id" = unreported_marketplace_meter_reports.configuration_id and x."reported_at" is null
  );
end;
$$;

-- Seals the access token Vercel handed out for an installation in Vault.
create or replace function "better_supabase"."seal_marketplace_access_token"(configuration_id text, access_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."marketplace_installations" x where x."configuration_id" = seal_marketplace_access_token.configuration_id;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  if v_row."access_token_secret_id" is null then
    update "better_supabase"."marketplace_installations" x set "access_token_secret_id" = vault.create_secret(
      seal_marketplace_access_token.access_token,
      'bs:marketplace:' || v_row."configuration_id" || ':' || gen_random_uuid()::text,
      'better-supabase Vercel Marketplace access token'
    ) where x."id" = v_row."id";
  else
    perform vault.update_secret(v_row."access_token_secret_id", seal_marketplace_access_token.access_token);
  end if;
end;
$$;

-- The sealed access token of an installation, or null.
create or replace function "better_supabase"."marketplace_access_token"(configuration_id text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select ds.decrypted_secret from "better_supabase"."marketplace_installations" x
    join vault.decrypted_secrets ds on ds.id = x."access_token_secret_id"
    where x."configuration_id" = marketplace_access_token.configuration_id
  );
end;
$$;

-- Links the app's tenant to an installation; created says the installation
-- made it, so removing the installation may delete it.
create or replace function "better_supabase"."link_marketplace_tenant"(configuration_id text, tenant text, created boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_installations" x set "tenant" = link_marketplace_tenant.tenant, "tenant_created" = coalesce(link_marketplace_tenant.created, false)
  where x."configuration_id" = link_marketplace_tenant.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- Stores the tenant and secret handles the provision hook returned; null
-- keeps the stored value.
create or replace function "better_supabase"."set_marketplace_resource_state"(configuration_id text, external_id text, tenant text default null, tenant_created boolean default null, secret_refs text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_resources" y set
    "tenant" = coalesce(set_marketplace_resource_state.tenant, y."tenant"),
    "tenant_created" = coalesce(set_marketplace_resource_state.tenant_created, y."tenant_created"),
    "secret_refs" = coalesce(to_jsonb(set_marketplace_resource_state.secret_refs), y."secret_refs")
  from "better_supabase"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = set_marketplace_resource_state.configuration_id
    and y."external_id" = set_marketplace_resource_state.external_id
  returning y.* into v_row;
  if v_row."id" is null then
    raise exception 'The installation has no resource with this id' using errcode = 'P0002', hint = 'MARKETPLACE_RESOURCE_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- A resource of an installation, or null.
create or replace function "better_supabase"."marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select to_jsonb(y) from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resource.configuration_id and y."external_id" = marketplace_resource.external_id
  );
end;
$$;

-- The resources of an installation that are not deleted.
create or replace function "better_supabase"."marketplace_resources"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(y) order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resources.configuration_id and y."status" <> 'deleted'
  );
end;
$$;

-- Tenant reads for a signed-in member of the tenant an installation or a
-- resource is linked to (link_marketplace_tenant, set_marketplace_resource_state).
-- They leave out the Vault handle of the access token and the app's secret
-- handles, so a settings page can show them without the service role.
create or replace function "better_supabase"."marketplace_installation_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_installation_for.tenant) then
    return null;
  end if;
  return (
    select to_jsonb(x) - 'access_token_secret_id'
    from "better_supabase"."marketplace_installations" x
    where x."tenant" = marketplace_installation_for.tenant and x."status"::text <> 'removed'
    order by x."created_at" desc
    limit 1
  );
end;
$$;

create or replace function "better_supabase"."marketplace_resources_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_resources_for.tenant) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(y) - 'secret_refs' order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where y."tenant" = marketplace_resources_for.tenant and y."status"::text <> 'deleted'
  );
end;
$$;

-- Marks a resource deleted; the row stays for invoices and audit.
create or replace function "better_supabase"."delete_marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_resources" y set "status" = 'deleted'
  from "better_supabase"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = delete_marketplace_resource.configuration_id
    and y."external_id" = delete_marketplace_resource.external_id
  returning y.* into v_row;
  return case when v_row."id" is null then null else to_jsonb(v_row) end;
end;
$$;

revoke execute on function "better_supabase"."upsert_marketplace_installation"(text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_installation"(text, text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_installation"(text) to service_role;
revoke execute on function "better_supabase"."delete_marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."delete_marketplace_installation"(text) to service_role;
revoke execute on function "better_supabase"."upsert_marketplace_plan"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_plan"(text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) to service_role;
revoke execute on function "better_supabase"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) to service_role;
revoke execute on function "better_supabase"."mark_marketplace_meter_reported"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_marketplace_meter_reported"(uuid[]) to service_role;
revoke execute on function "better_supabase"."unreported_marketplace_meter_reports"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."unreported_marketplace_meter_reports"(text) to service_role;
revoke execute on function "better_supabase"."mark_marketplace_meter_sent"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_marketplace_meter_sent"(jsonb) to service_role;
revoke execute on function "better_supabase"."seal_marketplace_access_token"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."seal_marketplace_access_token"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_access_token"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_access_token"(text) to service_role;
revoke execute on function "better_supabase"."link_marketplace_tenant"(text, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."link_marketplace_tenant"(text, text, boolean) to service_role;
revoke execute on function "better_supabase"."set_marketplace_resource_state"(text, text, text, boolean, text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."set_marketplace_resource_state"(text, text, text, boolean, text[]) to service_role;
revoke execute on function "better_supabase"."marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_resource"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_resources"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_resources"(text) to service_role;
revoke execute on function "better_supabase"."delete_marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."delete_marketplace_resource"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_installation_for"(text) from public, anon;
grant execute on function "better_supabase"."marketplace_installation_for"(text) to authenticated, service_role;
revoke execute on function "better_supabase"."marketplace_resources_for"(text) from public, anon;
grant execute on function "better_supabase"."marketplace_resources_for"(text) to authenticated, service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block-data vercel-marketplace
-- @bsb-hash sha256:4dc28b298b775c5d235d5ae2a04a41376fa759eb2299d9aed2da73741d1e4663
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('vercel-marketplace', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block vercel-marketplace@4 managed
-- @bsb-hash sha256:b44922248e31bf7743437c800f0398006c5e3cd7c1c10579d12f2194a0a70734
-- Vercel Marketplace provider state: installations per configuration id, provisioned resources with their tenant and secret handles, access tokens sealed in Vault, plans, invoices kept by event time and meter reports sent to Vercel per period. Only the service role calls it; createVercelMarketplace() in better-supabase/blocks/vercel-marketplace serves the Partner API, verifies webhooks, exchanges SSO codes and reports usage.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Vercel Marketplace: the teams that installed the integration, the resources
-- they provisioned, the plans, Vercel's invoices and the meter reports sent to
-- Vercel. Only the service role writes; the app's own tables point at an
-- installation through its tenant.
create table "better_supabase"."marketplace_installations" (
  "id" uuid primary key default gen_random_uuid(),
  "configuration_id" text not null unique,
  "team_id" text,
  "user_id" text,
  "tenant" text,
  "status" text not null default 'active' constraint bsb_marketplace_installations_status_check check ("status" in ('active', 'suspended', 'removed')),
  "metadata" jsonb not null default '{}'::jsonb,
  "removed_at" timestamptz,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."marketplace_installations" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_installations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant_created: the installation created its tenant, so removing the
-- installation may delete it. access_token_secret_id: the Vault secret with
-- the access token Vercel handed out at installation.
alter table "better_supabase"."marketplace_installations" add column "tenant_created" boolean not null default false;
alter table "better_supabase"."marketplace_installations" add column "access_token_secret_id" uuid;
create index marketplace_installations_tenant_idx on "better_supabase"."marketplace_installations" ("tenant") where "tenant" is not null;
alter table "better_supabase"."marketplace_installations" enable row level security;
revoke all on "better_supabase"."marketplace_installations" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_installations" to service_role;

create table "better_supabase"."marketplace_plans" (
  "id" text primary key,
  "name" text not null,
  "kind" text not null default 'subscription' constraint bsb_marketplace_plans_kind_check check ("kind" in ('subscription', 'prepayment')),
  "details" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."marketplace_plans" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
alter table "better_supabase"."marketplace_plans" enable row level security;
revoke all on "better_supabase"."marketplace_plans" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_plans" to service_role;

create table "better_supabase"."marketplace_resources" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "external_id" text not null,
  "name" text not null,
  "plan_id" text references "better_supabase"."marketplace_plans" ("id") on delete set null,
  "status" text not null default 'ready' constraint bsb_marketplace_resources_status_check check ("status" in ('pending', 'ready', 'suspended', 'deleted')),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "external_id")
);
alter table "better_supabase"."marketplace_resources" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_resources"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant: the app's tenant the provision hook created or chose for the
-- resource. secret_refs: the app's handles for the secrets it handed out
-- (never the values), so a rotation can revoke the previous ones.
alter table "better_supabase"."marketplace_resources" add column "tenant" text;
alter table "better_supabase"."marketplace_resources" add column "tenant_created" boolean not null default false;
alter table "better_supabase"."marketplace_resources" add column "secret_refs" jsonb not null default '[]'::jsonb;
create index marketplace_resources_plan_idx on "better_supabase"."marketplace_resources" ("plan_id") where "plan_id" is not null;
alter table "better_supabase"."marketplace_resources" enable row level security;
revoke all on "better_supabase"."marketplace_resources" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_resources" to service_role;

create table "better_supabase"."marketplace_invoices" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "external_id" text not null,
  "state" text not null default 'pending',
  "period_starts_at" timestamptz,
  "period_ends_at" timestamptz,
  "total_minor" bigint not null default 0,
  "currency" text not null default 'USD',
  "items" jsonb not null default '[]'::jsonb,
  "event_at" timestamptz not null default now(),
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "external_id")
);
alter table "better_supabase"."marketplace_invoices" add constraint "bsb_vercel_marketplace_invoice_currency"
  check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."marketplace_invoices" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_invoices"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
alter table "better_supabase"."marketplace_invoices" enable row level security;
revoke all on "better_supabase"."marketplace_invoices" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_invoices" to service_role;

create table "better_supabase"."marketplace_meter_reports" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "resource_external_id" text not null default '',
  "meter_id" text not null,
  "period_starts_at" timestamptz not null,
  "period_ends_at" timestamptz not null,
  "quantity" numeric not null constraint bsb_marketplace_meter_reports_quantity_check check ("quantity" >= 0),
  "reported_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at")
);
-- reported_quantity: the total Vercel accepted for the period, so the next
-- report sends the rest as dayValue.
alter table "better_supabase"."marketplace_meter_reports" add column "reported_quantity" numeric not null default 0;
alter table "better_supabase"."marketplace_meter_reports" enable row level security;
revoke all on "better_supabase"."marketplace_meter_reports" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_meter_reports" to service_role;

-- Records an installation (or reactivates a removed one) for a configuration id.
create or replace function "better_supabase"."upsert_marketplace_installation"(configuration_id text, team_id text default null, user_id text default null, tenant text default null, metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."marketplace_installations";
  v_inserted boolean;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  v_inserted := not exists (select 1 from "better_supabase"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_installation.configuration_id);
  insert into "better_supabase"."marketplace_installations" ("configuration_id", "team_id", "user_id", "tenant", "metadata")
  values (upsert_marketplace_installation.configuration_id, upsert_marketplace_installation.team_id, upsert_marketplace_installation.user_id, upsert_marketplace_installation.tenant, coalesce(upsert_marketplace_installation.metadata, '{}'::jsonb))
  on conflict ("configuration_id") do update set
    "team_id" = coalesce(excluded."team_id", "better_supabase"."marketplace_installations"."team_id"),
    "user_id" = coalesce(excluded."user_id", "better_supabase"."marketplace_installations"."user_id"),
    "tenant" = coalesce(excluded."tenant", "better_supabase"."marketplace_installations"."tenant"),
    "metadata" = "better_supabase"."marketplace_installations"."metadata" || excluded."metadata",
    "status" = case when "better_supabase"."marketplace_installations"."status" = 'removed' then 'active' else "better_supabase"."marketplace_installations"."status" end,
    "removed_at" = case when "better_supabase"."marketplace_installations"."status" = 'removed' then null else "better_supabase"."marketplace_installations"."removed_at" end
  returning * into v_row;
  if v_inserted then
    perform "better_supabase".emit_event(
    'marketplace_installation.created',
    jsonb_build_object('installationId', v_row."id", 'configurationId', v_row."configuration_id", 'teamId', v_row."team_id"),
    'marketplace-installations/' || v_row."id",
    null,
    null,
    'better-supabase/vercel-marketplace'
  );
  perform better_supabase.audit_event(
    event_type => 'marketplace_installation.created',
    category => 'configuration',
    target_type => 'marketplace_installation',
    record_id => v_row."id"::text,
    metadata => jsonb_build_object('installationId', v_row."id", 'configurationId', v_row."configuration_id", 'teamId', v_row."team_id")
  );
  else
    perform "better_supabase".emit_event(
    'marketplace_installation.updated',
    jsonb_build_object('installationId', v_row."id", 'configurationId', v_row."configuration_id", 'teamId', v_row."team_id"),
    'marketplace-installations/' || v_row."id",
    null,
    null,
    'better-supabase/vercel-marketplace'
  );
  perform better_supabase.audit_event(
    event_type => 'marketplace_installation.updated',
    category => 'configuration',
    target_type => 'marketplace_installation',
    record_id => v_row."id"::text,
    metadata => jsonb_build_object('installationId', v_row."id", 'configurationId', v_row."configuration_id", 'teamId', v_row."team_id")
  );
  end if;
  return to_jsonb(v_row);
end;
$$;

-- The installation for a configuration id, or null.
create or replace function "better_supabase"."marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (select to_jsonb(x) from "better_supabase"."marketplace_installations" x where x."configuration_id" = marketplace_installation.configuration_id);
end;
$$;

-- Marks the installation removed and its resources deleted (Vercel
-- integration-configuration.removed); the rows stay for invoices and audit.
create or replace function "better_supabase"."delete_marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_installations" x set "status" = 'removed', "removed_at" = coalesce(x."removed_at", now())
  where x."configuration_id" = delete_marketplace_installation.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  if v_row."access_token_secret_id" is not null then
    delete from vault.secrets vs where vs.id = v_row."access_token_secret_id";
    update "better_supabase"."marketplace_installations" x set "access_token_secret_id" = null where x."id" = v_row."id"
    returning * into v_row;
  end if;
  update "better_supabase"."marketplace_resources" y set "status" = 'deleted' where y."installation_id" = v_row."id" and y."status" <> 'deleted';
  perform "better_supabase".emit_event(
    'marketplace_installation.deleted',
    jsonb_build_object('installationId', v_row."id", 'configurationId', v_row."configuration_id", 'teamId', v_row."team_id"),
    'marketplace-installations/' || v_row."id",
    null,
    null,
    'better-supabase/vercel-marketplace'
  );
  perform better_supabase.audit_event(
    event_type => 'marketplace_installation.deleted',
    category => 'configuration',
    target_type => 'marketplace_installation',
    record_id => v_row."id"::text,
    metadata => jsonb_build_object('installationId', v_row."id", 'configurationId', v_row."configuration_id", 'teamId', v_row."team_id")
  );
  return to_jsonb(v_row);
end;
$$;

-- Creates or updates a plan Vercel bills against.
create or replace function "better_supabase"."upsert_marketplace_plan"(id text, name text, kind text default 'subscription', details jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."marketplace_plans";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  insert into "better_supabase"."marketplace_plans" ("id", "name", "kind", "details")
  values (upsert_marketplace_plan.id, upsert_marketplace_plan.name, coalesce(upsert_marketplace_plan.kind, 'subscription'), coalesce(upsert_marketplace_plan.details, '{}'::jsonb))
  on conflict ("id") do update set "name" = excluded."name", "kind" = excluded."kind", "details" = excluded."details"
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Provisions or updates a resource of an installation.
create or replace function "better_supabase"."upsert_marketplace_resource"(configuration_id text, external_id text, name text, plan_id text default null, status text default 'ready', metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_resource.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "better_supabase"."marketplace_resources" ("installation_id", "external_id", "name", "plan_id", "status", "metadata")
  values (v_installation, upsert_marketplace_resource.external_id, upsert_marketplace_resource.name, upsert_marketplace_resource.plan_id, coalesce(upsert_marketplace_resource.status, 'ready'), coalesce(upsert_marketplace_resource.metadata, '{}'::jsonb))
  on conflict ("installation_id", "external_id") do update set
    "name" = excluded."name",
    "plan_id" = coalesce(excluded."plan_id", "better_supabase"."marketplace_resources"."plan_id"),
    "status" = excluded."status",
    "metadata" = "better_supabase"."marketplace_resources"."metadata" || excluded."metadata"
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Stores an invoice Vercel sent, or its newer state. total_minor is the total
-- in the currency's minor units. An older event never overwrites a newer one
-- (event_at guard), so redelivery in any order is safe.

create or replace function "better_supabase"."record_marketplace_invoice"(configuration_id text, external_id text, state text, period_start timestamptz default null, period_end timestamptz default null, total_minor bigint default null, currency text default null, items jsonb default null, event_at timestamptz default now())
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_invoices";
  v_before text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = record_marketplace_invoice.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  select y."state" into v_before from "better_supabase"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  insert into "better_supabase"."marketplace_invoices" ("installation_id", "external_id", "state", "period_starts_at", "period_ends_at", "total_minor", "currency", "items", "event_at")
  values (v_installation, record_marketplace_invoice.external_id, record_marketplace_invoice.state, record_marketplace_invoice.period_start, record_marketplace_invoice.period_end, coalesce(record_marketplace_invoice.total_minor, 0), coalesce(upper(record_marketplace_invoice.currency), 'USD'), coalesce(record_marketplace_invoice.items, '[]'::jsonb), coalesce(record_marketplace_invoice.event_at, now()))
  on conflict ("installation_id", "external_id") do update set
    "state" = excluded."state",
    "period_starts_at" = coalesce(excluded."period_starts_at", "better_supabase"."marketplace_invoices"."period_starts_at"),
    "period_ends_at" = coalesce(excluded."period_ends_at", "better_supabase"."marketplace_invoices"."period_ends_at"),
    "total_minor" = case when record_marketplace_invoice.total_minor is null then "better_supabase"."marketplace_invoices"."total_minor" else excluded."total_minor" end,
    "currency" = case when record_marketplace_invoice.currency is null then "better_supabase"."marketplace_invoices"."currency" else excluded."currency" end,
    "items" = case when record_marketplace_invoice.items is null then "better_supabase"."marketplace_invoices"."items" else excluded."items" end,
    "event_at" = excluded."event_at"
  where "better_supabase"."marketplace_invoices"."event_at" <= excluded."event_at"
  returning * into v_row;
  if v_row."id" is null then
    select y.* into v_row from "better_supabase"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  elsif v_before is distinct from v_row."state" then
    perform "better_supabase".emit_event(
    'marketplace_invoice.status_changed',
    jsonb_build_object('installationId', v_installation, 'invoiceId', v_row."id", 'externalId', v_row."external_id", 'state', v_row."state"),
    'marketplace-invoices/' || v_row."id",
    null,
    null,
    'better-supabase/vercel-marketplace'
  );
  perform better_supabase.audit_event(
    event_type => 'marketplace_invoice.status_changed',
    category => 'billing',
    target_type => 'marketplace_invoice',
    record_id => v_row."id"::text,
    metadata => jsonb_build_object('installationId', v_installation, 'invoiceId', v_row."id", 'externalId', v_row."external_id", 'state', v_row."state")
  );
  end if;
  return to_jsonb(v_row) || jsonb_build_object('total_minor', v_row."total_minor"::text);
end;
$$;

-- Records a meter quantity for a period before it is sent to Vercel. The same
-- installation, resource, meter and period keep one row, so a retry updates it.
create or replace function "better_supabase"."record_marketplace_meter_report"(configuration_id text, meter_id text, period_start timestamptz, period_end timestamptz, quantity numeric, resource_external_id text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_meter_reports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = record_marketplace_meter_report.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "better_supabase"."marketplace_meter_reports" ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at", "quantity")
  values (v_installation, coalesce(record_marketplace_meter_report.resource_external_id, ''), record_marketplace_meter_report.meter_id, record_marketplace_meter_report.period_start, record_marketplace_meter_report.period_end, record_marketplace_meter_report.quantity)
  on conflict ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at") do update set
    "quantity" = excluded."quantity",
    "reported_at" = case when "better_supabase"."marketplace_meter_reports"."quantity" = excluded."quantity" then "better_supabase"."marketplace_meter_reports"."reported_at" end
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Marks reports as sent once Vercel accepted them, at their current quantity.
create or replace function "better_supabase"."mark_marketplace_meter_reported"(ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_meter_reports" x set "reported_at" = now(), "reported_quantity" = x."quantity" where x."id" = any (mark_marketplace_meter_reported.ids) and x."reported_at" is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Records what Vercel accepted: reports is [{ id, quantity }], the totals
-- sent. A report whose quantity grew since stays unreported, with the rest
-- left for the next call.
create or replace function "better_supabase"."mark_marketplace_meter_sent"(reports jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_meter_reports" x set
    "reported_quantity" = (y.value ->> 'quantity')::numeric,
    "reported_at" = case when x."quantity" = (y.value ->> 'quantity')::numeric then now() end
  from jsonb_array_elements(coalesce(mark_marketplace_meter_sent.reports, '[]'::jsonb)) y
  where x."id" = (y.value ->> 'id')::uuid;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Reports Vercel has not accepted yet, oldest period first.
create or replace function "better_supabase"."unreported_marketplace_meter_reports"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(x) order by x."period_starts_at", x."meter_id"), '[]'::jsonb)
    from "better_supabase"."marketplace_meter_reports" x join "better_supabase"."marketplace_installations" y on y."id" = x."installation_id"
    where y."configuration_id" = unreported_marketplace_meter_reports.configuration_id and x."reported_at" is null
  );
end;
$$;

-- Seals the access token Vercel handed out for an installation in Vault.
create or replace function "better_supabase"."seal_marketplace_access_token"(configuration_id text, access_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."marketplace_installations" x where x."configuration_id" = seal_marketplace_access_token.configuration_id;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  if v_row."access_token_secret_id" is null then
    update "better_supabase"."marketplace_installations" x set "access_token_secret_id" = vault.create_secret(
      seal_marketplace_access_token.access_token,
      'bs:marketplace:' || v_row."configuration_id" || ':' || gen_random_uuid()::text,
      'better-supabase Vercel Marketplace access token'
    ) where x."id" = v_row."id";
  else
    perform vault.update_secret(v_row."access_token_secret_id", seal_marketplace_access_token.access_token);
  end if;
end;
$$;

-- The sealed access token of an installation, or null.
create or replace function "better_supabase"."marketplace_access_token"(configuration_id text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select ds.decrypted_secret from "better_supabase"."marketplace_installations" x
    join vault.decrypted_secrets ds on ds.id = x."access_token_secret_id"
    where x."configuration_id" = marketplace_access_token.configuration_id
  );
end;
$$;

-- Links the app's tenant to an installation; created says the installation
-- made it, so removing the installation may delete it.
create or replace function "better_supabase"."link_marketplace_tenant"(configuration_id text, tenant text, created boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_installations" x set "tenant" = link_marketplace_tenant.tenant, "tenant_created" = coalesce(link_marketplace_tenant.created, false)
  where x."configuration_id" = link_marketplace_tenant.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- Stores the tenant and secret handles the provision hook returned; null
-- keeps the stored value.
create or replace function "better_supabase"."set_marketplace_resource_state"(configuration_id text, external_id text, tenant text default null, tenant_created boolean default null, secret_refs text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_resources" y set
    "tenant" = coalesce(set_marketplace_resource_state.tenant, y."tenant"),
    "tenant_created" = coalesce(set_marketplace_resource_state.tenant_created, y."tenant_created"),
    "secret_refs" = coalesce(to_jsonb(set_marketplace_resource_state.secret_refs), y."secret_refs")
  from "better_supabase"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = set_marketplace_resource_state.configuration_id
    and y."external_id" = set_marketplace_resource_state.external_id
  returning y.* into v_row;
  if v_row."id" is null then
    raise exception 'The installation has no resource with this id' using errcode = 'P0002', hint = 'MARKETPLACE_RESOURCE_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- A resource of an installation, or null.
create or replace function "better_supabase"."marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select to_jsonb(y) from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resource.configuration_id and y."external_id" = marketplace_resource.external_id
  );
end;
$$;

-- The resources of an installation that are not deleted.
create or replace function "better_supabase"."marketplace_resources"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(y) order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resources.configuration_id and y."status" <> 'deleted'
  );
end;
$$;

-- Tenant reads for a signed-in member of the tenant an installation or a
-- resource is linked to (link_marketplace_tenant, set_marketplace_resource_state).
-- They leave out the Vault handle of the access token and the app's secret
-- handles, so a settings page can show them without the service role.
create or replace function "better_supabase"."marketplace_installation_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_installation_for.tenant) then
    return null;
  end if;
  return (
    select to_jsonb(x) - 'access_token_secret_id'
    from "better_supabase"."marketplace_installations" x
    where x."tenant" = marketplace_installation_for.tenant and x."status"::text <> 'removed'
    order by x."created_at" desc
    limit 1
  );
end;
$$;

create or replace function "better_supabase"."marketplace_resources_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_resources_for.tenant) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(y) - 'secret_refs' order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where y."tenant" = marketplace_resources_for.tenant and y."status"::text <> 'deleted'
  );
end;
$$;

-- Marks a resource deleted; the row stays for invoices and audit.
create or replace function "better_supabase"."delete_marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_resources" y set "status" = 'deleted'
  from "better_supabase"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = delete_marketplace_resource.configuration_id
    and y."external_id" = delete_marketplace_resource.external_id
  returning y.* into v_row;
  return case when v_row."id" is null then null else to_jsonb(v_row) end;
end;
$$;

revoke execute on function "better_supabase"."upsert_marketplace_installation"(text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_installation"(text, text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_installation"(text) to service_role;
revoke execute on function "better_supabase"."delete_marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."delete_marketplace_installation"(text) to service_role;
revoke execute on function "better_supabase"."upsert_marketplace_plan"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_plan"(text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) to service_role;
revoke execute on function "better_supabase"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) to service_role;
revoke execute on function "better_supabase"."mark_marketplace_meter_reported"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_marketplace_meter_reported"(uuid[]) to service_role;
revoke execute on function "better_supabase"."unreported_marketplace_meter_reports"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."unreported_marketplace_meter_reports"(text) to service_role;
revoke execute on function "better_supabase"."mark_marketplace_meter_sent"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_marketplace_meter_sent"(jsonb) to service_role;
revoke execute on function "better_supabase"."seal_marketplace_access_token"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."seal_marketplace_access_token"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_access_token"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_access_token"(text) to service_role;
revoke execute on function "better_supabase"."link_marketplace_tenant"(text, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."link_marketplace_tenant"(text, text, boolean) to service_role;
revoke execute on function "better_supabase"."set_marketplace_resource_state"(text, text, text, boolean, text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."set_marketplace_resource_state"(text, text, text, boolean, text[]) to service_role;
revoke execute on function "better_supabase"."marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_resource"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_resources"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_resources"(text) to service_role;
revoke execute on function "better_supabase"."delete_marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."delete_marketplace_resource"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_installation_for"(text) from public, anon;
grant execute on function "better_supabase"."marketplace_installation_for"(text) to authenticated, service_role;
revoke execute on function "better_supabase"."marketplace_resources_for"(text) from public, anon;
grant execute on function "better_supabase"."marketplace_resources_for"(text) to authenticated, service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block-data vercel-marketplace
-- @bsb-hash sha256:4dc28b298b775c5d235d5ae2a04a41376fa759eb2299d9aed2da73741d1e4663
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('vercel-marketplace', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block vercel-marketplace@4 managed
-- @bsb-hash sha256:9f17e94cbd6ab88e61f244af9c60b47fe239a48f73e2456d0fcdb0e6cffef437
-- Vercel Marketplace provider state: installations per configuration id, provisioned resources with their tenant and secret handles, access tokens sealed in Vault, plans, invoices kept by event time and meter reports sent to Vercel per period. Only the service role calls it; createVercelMarketplace() in better-supabase/blocks/vercel-marketplace serves the Partner API, verifies webhooks, exchanges SSO codes and reports usage.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Vercel Marketplace: the teams that installed the integration, the resources
-- they provisioned, the plans, Vercel's invoices and the meter reports sent to
-- Vercel. Only the service role writes; the app's own tables point at an
-- installation through its tenant.
create table "app_private"."marketplace_installations" (
  "id" uuid primary key default gen_random_uuid(),
  "configuration_id" text not null unique,
  "team_id" text,
  "user_id" text,
  "tenant" text,
  "status" text not null default 'active' constraint bsb_marketplace_installations_status_check check ("status" in ('active', 'suspended', 'removed')),
  "metadata" jsonb not null default '{}'::jsonb,
  "removed_at" timestamptz,
  "created_at" timestamptz not null default now()
);
alter table "app_private"."marketplace_installations" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "app_private"."marketplace_installations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant_created: the installation created its tenant, so removing the
-- installation may delete it. access_token_secret_id: the Vault secret with
-- the access token Vercel handed out at installation.
alter table "app_private"."marketplace_installations" add column "tenant_created" boolean not null default false;
alter table "app_private"."marketplace_installations" add column "access_token_secret_id" uuid;
create index marketplace_installations_tenant_idx on "app_private"."marketplace_installations" ("tenant") where "tenant" is not null;
alter table "app_private"."marketplace_installations" enable row level security;
revoke all on "app_private"."marketplace_installations" from public, anon, authenticated;
grant all on "app_private"."marketplace_installations" to service_role;

create table "app_private"."marketplace_plans" (
  "id" text primary key,
  "name" text not null,
  "kind" text not null default 'subscription' constraint bsb_marketplace_plans_kind_check check ("kind" in ('subscription', 'prepayment')),
  "details" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now()
);
alter table "app_private"."marketplace_plans" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "app_private"."marketplace_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
alter table "app_private"."marketplace_plans" enable row level security;
revoke all on "app_private"."marketplace_plans" from public, anon, authenticated;
grant all on "app_private"."marketplace_plans" to service_role;

create table "app_private"."marketplace_resources" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "app_private"."marketplace_installations" ("id") on delete cascade,
  "external_id" text not null,
  "name" text not null,
  "plan_id" text references "app_private"."marketplace_plans" ("id") on delete set null,
  "status" text not null default 'ready' constraint bsb_marketplace_resources_status_check check ("status" in ('pending', 'ready', 'suspended', 'deleted')),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "external_id")
);
alter table "app_private"."marketplace_resources" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "app_private"."marketplace_resources"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant: the app's tenant the provision hook created or chose for the
-- resource. secret_refs: the app's handles for the secrets it handed out
-- (never the values), so a rotation can revoke the previous ones.
alter table "app_private"."marketplace_resources" add column "tenant" text;
alter table "app_private"."marketplace_resources" add column "tenant_created" boolean not null default false;
alter table "app_private"."marketplace_resources" add column "secret_refs" jsonb not null default '[]'::jsonb;
create index marketplace_resources_plan_idx on "app_private"."marketplace_resources" ("plan_id") where "plan_id" is not null;
alter table "app_private"."marketplace_resources" enable row level security;
revoke all on "app_private"."marketplace_resources" from public, anon, authenticated;
grant all on "app_private"."marketplace_resources" to service_role;

create table "app_private"."marketplace_invoices" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "app_private"."marketplace_installations" ("id") on delete cascade,
  "external_id" text not null,
  "state" text not null default 'pending',
  "period_starts_at" timestamptz,
  "period_ends_at" timestamptz,
  "total_minor" bigint not null default 0,
  "currency" text not null default 'USD',
  "items" jsonb not null default '[]'::jsonb,
  "event_at" timestamptz not null default now(),
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "external_id")
);
alter table "app_private"."marketplace_invoices" add constraint "bsb_vercel_marketplace_invoice_currency"
  check ("currency" ~ '^[A-Z]{3}$');
alter table "app_private"."marketplace_invoices" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "app_private"."marketplace_invoices"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
alter table "app_private"."marketplace_invoices" enable row level security;
revoke all on "app_private"."marketplace_invoices" from public, anon, authenticated;
grant all on "app_private"."marketplace_invoices" to service_role;

create table "app_private"."marketplace_meter_reports" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "app_private"."marketplace_installations" ("id") on delete cascade,
  "resource_external_id" text not null default '',
  "meter_id" text not null,
  "period_starts_at" timestamptz not null,
  "period_ends_at" timestamptz not null,
  "quantity" numeric not null constraint bsb_marketplace_meter_reports_quantity_check check ("quantity" >= 0),
  "reported_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at")
);
-- reported_quantity: the total Vercel accepted for the period, so the next
-- report sends the rest as dayValue.
alter table "app_private"."marketplace_meter_reports" add column "reported_quantity" numeric not null default 0;
alter table "app_private"."marketplace_meter_reports" enable row level security;
revoke all on "app_private"."marketplace_meter_reports" from public, anon, authenticated;
grant all on "app_private"."marketplace_meter_reports" to service_role;

-- Records an installation (or reactivates a removed one) for a configuration id.
create or replace function "app_private"."upsert_marketplace_installation"(configuration_id text, team_id text default null, user_id text default null, tenant text default null, metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."marketplace_installations";
  v_inserted boolean;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  v_inserted := not exists (select 1 from "app_private"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_installation.configuration_id);
  insert into "app_private"."marketplace_installations" ("configuration_id", "team_id", "user_id", "tenant", "metadata")
  values (upsert_marketplace_installation.configuration_id, upsert_marketplace_installation.team_id, upsert_marketplace_installation.user_id, upsert_marketplace_installation.tenant, coalesce(upsert_marketplace_installation.metadata, '{}'::jsonb))
  on conflict ("configuration_id") do update set
    "team_id" = coalesce(excluded."team_id", "app_private"."marketplace_installations"."team_id"),
    "user_id" = coalesce(excluded."user_id", "app_private"."marketplace_installations"."user_id"),
    "tenant" = coalesce(excluded."tenant", "app_private"."marketplace_installations"."tenant"),
    "metadata" = "app_private"."marketplace_installations"."metadata" || excluded."metadata",
    "status" = case when "app_private"."marketplace_installations"."status" = 'removed' then 'active' else "app_private"."marketplace_installations"."status" end,
    "removed_at" = case when "app_private"."marketplace_installations"."status" = 'removed' then null else "app_private"."marketplace_installations"."removed_at" end
  returning * into v_row;
  if v_inserted then
    null;
  else
    null;
  end if;
  return to_jsonb(v_row);
end;
$$;

-- The installation for a configuration id, or null.
create or replace function "app_private"."marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (select to_jsonb(x) from "app_private"."marketplace_installations" x where x."configuration_id" = marketplace_installation.configuration_id);
end;
$$;

-- Marks the installation removed and its resources deleted (Vercel
-- integration-configuration.removed); the rows stay for invoices and audit.
create or replace function "app_private"."delete_marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "app_private"."marketplace_installations" x set "status" = 'removed', "removed_at" = coalesce(x."removed_at", now())
  where x."configuration_id" = delete_marketplace_installation.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  if v_row."access_token_secret_id" is not null then
    delete from vault.secrets vs where vs.id = v_row."access_token_secret_id";
    update "app_private"."marketplace_installations" x set "access_token_secret_id" = null where x."id" = v_row."id"
    returning * into v_row;
  end if;
  update "app_private"."marketplace_resources" y set "status" = 'deleted' where y."installation_id" = v_row."id" and y."status" <> 'deleted';
  null;
  return to_jsonb(v_row);
end;
$$;

-- Creates or updates a plan Vercel bills against.
create or replace function "app_private"."upsert_marketplace_plan"(id text, name text, kind text default 'subscription', details jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."marketplace_plans";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  insert into "app_private"."marketplace_plans" ("id", "name", "kind", "details")
  values (upsert_marketplace_plan.id, upsert_marketplace_plan.name, coalesce(upsert_marketplace_plan.kind, 'subscription'), coalesce(upsert_marketplace_plan.details, '{}'::jsonb))
  on conflict ("id") do update set "name" = excluded."name", "kind" = excluded."kind", "details" = excluded."details"
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Provisions or updates a resource of an installation.
create or replace function "app_private"."upsert_marketplace_resource"(configuration_id text, external_id text, name text, plan_id text default null, status text default 'ready', metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "app_private"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "app_private"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_resource.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "app_private"."marketplace_resources" ("installation_id", "external_id", "name", "plan_id", "status", "metadata")
  values (v_installation, upsert_marketplace_resource.external_id, upsert_marketplace_resource.name, upsert_marketplace_resource.plan_id, coalesce(upsert_marketplace_resource.status, 'ready'), coalesce(upsert_marketplace_resource.metadata, '{}'::jsonb))
  on conflict ("installation_id", "external_id") do update set
    "name" = excluded."name",
    "plan_id" = coalesce(excluded."plan_id", "app_private"."marketplace_resources"."plan_id"),
    "status" = excluded."status",
    "metadata" = "app_private"."marketplace_resources"."metadata" || excluded."metadata"
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Stores an invoice Vercel sent, or its newer state. total_minor is the total
-- in the currency's minor units. An older event never overwrites a newer one
-- (event_at guard), so redelivery in any order is safe.

create or replace function "app_private"."record_marketplace_invoice"(configuration_id text, external_id text, state text, period_start timestamptz default null, period_end timestamptz default null, total_minor bigint default null, currency text default null, items jsonb default null, event_at timestamptz default now())
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "app_private"."marketplace_invoices";
  v_before text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "app_private"."marketplace_installations" x where x."configuration_id" = record_marketplace_invoice.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  select y."state" into v_before from "app_private"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  insert into "app_private"."marketplace_invoices" ("installation_id", "external_id", "state", "period_starts_at", "period_ends_at", "total_minor", "currency", "items", "event_at")
  values (v_installation, record_marketplace_invoice.external_id, record_marketplace_invoice.state, record_marketplace_invoice.period_start, record_marketplace_invoice.period_end, coalesce(record_marketplace_invoice.total_minor, 0), coalesce(upper(record_marketplace_invoice.currency), 'USD'), coalesce(record_marketplace_invoice.items, '[]'::jsonb), coalesce(record_marketplace_invoice.event_at, now()))
  on conflict ("installation_id", "external_id") do update set
    "state" = excluded."state",
    "period_starts_at" = coalesce(excluded."period_starts_at", "app_private"."marketplace_invoices"."period_starts_at"),
    "period_ends_at" = coalesce(excluded."period_ends_at", "app_private"."marketplace_invoices"."period_ends_at"),
    "total_minor" = case when record_marketplace_invoice.total_minor is null then "app_private"."marketplace_invoices"."total_minor" else excluded."total_minor" end,
    "currency" = case when record_marketplace_invoice.currency is null then "app_private"."marketplace_invoices"."currency" else excluded."currency" end,
    "items" = case when record_marketplace_invoice.items is null then "app_private"."marketplace_invoices"."items" else excluded."items" end,
    "event_at" = excluded."event_at"
  where "app_private"."marketplace_invoices"."event_at" <= excluded."event_at"
  returning * into v_row;
  if v_row."id" is null then
    select y.* into v_row from "app_private"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  elsif v_before is distinct from v_row."state" then
    null;
  end if;
  return to_jsonb(v_row) || jsonb_build_object('total_minor', v_row."total_minor"::text);
end;
$$;

-- Records a meter quantity for a period before it is sent to Vercel. The same
-- installation, resource, meter and period keep one row, so a retry updates it.
create or replace function "app_private"."record_marketplace_meter_report"(configuration_id text, meter_id text, period_start timestamptz, period_end timestamptz, quantity numeric, resource_external_id text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "app_private"."marketplace_meter_reports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "app_private"."marketplace_installations" x where x."configuration_id" = record_marketplace_meter_report.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "app_private"."marketplace_meter_reports" ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at", "quantity")
  values (v_installation, coalesce(record_marketplace_meter_report.resource_external_id, ''), record_marketplace_meter_report.meter_id, record_marketplace_meter_report.period_start, record_marketplace_meter_report.period_end, record_marketplace_meter_report.quantity)
  on conflict ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at") do update set
    "quantity" = excluded."quantity",
    "reported_at" = case when "app_private"."marketplace_meter_reports"."quantity" = excluded."quantity" then "app_private"."marketplace_meter_reports"."reported_at" end
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Marks reports as sent once Vercel accepted them, at their current quantity.
create or replace function "app_private"."mark_marketplace_meter_reported"(ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "app_private"."marketplace_meter_reports" x set "reported_at" = now(), "reported_quantity" = x."quantity" where x."id" = any (mark_marketplace_meter_reported.ids) and x."reported_at" is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Records what Vercel accepted: reports is [{ id, quantity }], the totals
-- sent. A report whose quantity grew since stays unreported, with the rest
-- left for the next call.
create or replace function "app_private"."mark_marketplace_meter_sent"(reports jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "app_private"."marketplace_meter_reports" x set
    "reported_quantity" = (y.value ->> 'quantity')::numeric,
    "reported_at" = case when x."quantity" = (y.value ->> 'quantity')::numeric then now() end
  from jsonb_array_elements(coalesce(mark_marketplace_meter_sent.reports, '[]'::jsonb)) y
  where x."id" = (y.value ->> 'id')::uuid;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Reports Vercel has not accepted yet, oldest period first.
create or replace function "app_private"."unreported_marketplace_meter_reports"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(x) order by x."period_starts_at", x."meter_id"), '[]'::jsonb)
    from "app_private"."marketplace_meter_reports" x join "app_private"."marketplace_installations" y on y."id" = x."installation_id"
    where y."configuration_id" = unreported_marketplace_meter_reports.configuration_id and x."reported_at" is null
  );
end;
$$;

-- Seals the access token Vercel handed out for an installation in Vault.
create or replace function "app_private"."seal_marketplace_access_token"(configuration_id text, access_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."marketplace_installations" x where x."configuration_id" = seal_marketplace_access_token.configuration_id;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  if v_row."access_token_secret_id" is null then
    update "app_private"."marketplace_installations" x set "access_token_secret_id" = vault.create_secret(
      seal_marketplace_access_token.access_token,
      'bs:marketplace:' || v_row."configuration_id" || ':' || gen_random_uuid()::text,
      'better-supabase Vercel Marketplace access token'
    ) where x."id" = v_row."id";
  else
    perform vault.update_secret(v_row."access_token_secret_id", seal_marketplace_access_token.access_token);
  end if;
end;
$$;

-- The sealed access token of an installation, or null.
create or replace function "app_private"."marketplace_access_token"(configuration_id text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select ds.decrypted_secret from "app_private"."marketplace_installations" x
    join vault.decrypted_secrets ds on ds.id = x."access_token_secret_id"
    where x."configuration_id" = marketplace_access_token.configuration_id
  );
end;
$$;

-- Links the app's tenant to an installation; created says the installation
-- made it, so removing the installation may delete it.
create or replace function "app_private"."link_marketplace_tenant"(configuration_id text, tenant text, created boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "app_private"."marketplace_installations" x set "tenant" = link_marketplace_tenant.tenant, "tenant_created" = coalesce(link_marketplace_tenant.created, false)
  where x."configuration_id" = link_marketplace_tenant.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- Stores the tenant and secret handles the provision hook returned; null
-- keeps the stored value.
create or replace function "app_private"."set_marketplace_resource_state"(configuration_id text, external_id text, tenant text default null, tenant_created boolean default null, secret_refs text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "app_private"."marketplace_resources" y set
    "tenant" = coalesce(set_marketplace_resource_state.tenant, y."tenant"),
    "tenant_created" = coalesce(set_marketplace_resource_state.tenant_created, y."tenant_created"),
    "secret_refs" = coalesce(to_jsonb(set_marketplace_resource_state.secret_refs), y."secret_refs")
  from "app_private"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = set_marketplace_resource_state.configuration_id
    and y."external_id" = set_marketplace_resource_state.external_id
  returning y.* into v_row;
  if v_row."id" is null then
    raise exception 'The installation has no resource with this id' using errcode = 'P0002', hint = 'MARKETPLACE_RESOURCE_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- A resource of an installation, or null.
create or replace function "app_private"."marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select to_jsonb(y) from "app_private"."marketplace_resources" y join "app_private"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resource.configuration_id and y."external_id" = marketplace_resource.external_id
  );
end;
$$;

-- The resources of an installation that are not deleted.
create or replace function "app_private"."marketplace_resources"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(y) order by y."created_at"), '[]'::jsonb)
    from "app_private"."marketplace_resources" y join "app_private"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resources.configuration_id and y."status" <> 'deleted'
  );
end;
$$;

-- Tenant reads for a signed-in member of the tenant an installation or a
-- resource is linked to (link_marketplace_tenant, set_marketplace_resource_state).
-- They leave out the Vault handle of the access token and the app's secret
-- handles, so a settings page can show them without the service role.
create or replace function "app_private"."marketplace_installation_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_installation_for.tenant) then
    return null;
  end if;
  return (
    select to_jsonb(x) - 'access_token_secret_id'
    from "app_private"."marketplace_installations" x
    where x."tenant" = marketplace_installation_for.tenant and x."status"::text <> 'removed'
    order by x."created_at" desc
    limit 1
  );
end;
$$;

create or replace function "app_private"."marketplace_resources_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_resources_for.tenant) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(y) - 'secret_refs' order by y."created_at"), '[]'::jsonb)
    from "app_private"."marketplace_resources" y join "app_private"."marketplace_installations" x on x."id" = y."installation_id"
    where y."tenant" = marketplace_resources_for.tenant and y."status"::text <> 'deleted'
  );
end;
$$;

-- Marks a resource deleted; the row stays for invoices and audit.
create or replace function "app_private"."delete_marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "app_private"."marketplace_resources" y set "status" = 'deleted'
  from "app_private"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = delete_marketplace_resource.configuration_id
    and y."external_id" = delete_marketplace_resource.external_id
  returning y.* into v_row;
  return case when v_row."id" is null then null else to_jsonb(v_row) end;
end;
$$;

revoke execute on function "app_private"."upsert_marketplace_installation"(text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."upsert_marketplace_installation"(text, text, text, text, jsonb) to service_role;
revoke execute on function "app_private"."marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "app_private"."marketplace_installation"(text) to service_role;
revoke execute on function "app_private"."delete_marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "app_private"."delete_marketplace_installation"(text) to service_role;
revoke execute on function "app_private"."upsert_marketplace_plan"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."upsert_marketplace_plan"(text, text, text, jsonb) to service_role;
revoke execute on function "app_private"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) to service_role;
revoke execute on function "app_private"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) from public, anon, authenticated;
grant execute on function "app_private"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) to service_role;
revoke execute on function "app_private"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) from public, anon, authenticated;
grant execute on function "app_private"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) to service_role;
revoke execute on function "app_private"."mark_marketplace_meter_reported"(uuid[]) from public, anon, authenticated;
grant execute on function "app_private"."mark_marketplace_meter_reported"(uuid[]) to service_role;
revoke execute on function "app_private"."unreported_marketplace_meter_reports"(text) from public, anon, authenticated;
grant execute on function "app_private"."unreported_marketplace_meter_reports"(text) to service_role;
revoke execute on function "app_private"."mark_marketplace_meter_sent"(jsonb) from public, anon, authenticated;
grant execute on function "app_private"."mark_marketplace_meter_sent"(jsonb) to service_role;
revoke execute on function "app_private"."seal_marketplace_access_token"(text, text) from public, anon, authenticated;
grant execute on function "app_private"."seal_marketplace_access_token"(text, text) to service_role;
revoke execute on function "app_private"."marketplace_access_token"(text) from public, anon, authenticated;
grant execute on function "app_private"."marketplace_access_token"(text) to service_role;
revoke execute on function "app_private"."link_marketplace_tenant"(text, text, boolean) from public, anon, authenticated;
grant execute on function "app_private"."link_marketplace_tenant"(text, text, boolean) to service_role;
revoke execute on function "app_private"."set_marketplace_resource_state"(text, text, text, boolean, text[]) from public, anon, authenticated;
grant execute on function "app_private"."set_marketplace_resource_state"(text, text, text, boolean, text[]) to service_role;
revoke execute on function "app_private"."marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "app_private"."marketplace_resource"(text, text) to service_role;
revoke execute on function "app_private"."marketplace_resources"(text) from public, anon, authenticated;
grant execute on function "app_private"."marketplace_resources"(text) to service_role;
revoke execute on function "app_private"."delete_marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "app_private"."delete_marketplace_resource"(text, text) to service_role;
revoke execute on function "app_private"."marketplace_installation_for"(text) from public, anon;
grant execute on function "app_private"."marketplace_installation_for"(text) to authenticated, service_role;
revoke execute on function "app_private"."marketplace_resources_for"(text) from public, anon;
grant execute on function "app_private"."marketplace_resources_for"(text) to authenticated, service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block-data vercel-marketplace
-- @bsb-hash sha256:4dc28b298b775c5d235d5ae2a04a41376fa759eb2299d9aed2da73741d1e4663
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('vercel-marketplace', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block vercel-marketplace@4 managed
-- @bsb-hash sha256:2d2bcf24cacc32cd87b18f9062d7482eb85ddb97d3d715bc5498033ce1e36129
-- Vercel Marketplace provider state: installations per configuration id, provisioned resources with their tenant and secret handles, access tokens sealed in Vault, plans, invoices kept by event time and meter reports sent to Vercel per period. Only the service role calls it; createVercelMarketplace() in better-supabase/blocks/vercel-marketplace serves the Partner API, verifies webhooks, exchanges SSO codes and reports usage.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Vercel Marketplace: the teams that installed the integration, the resources
-- they provisioned, the plans, Vercel's invoices and the meter reports sent to
-- Vercel. Only the service role writes; the app's own tables point at an
-- installation through its tenant.
create table "better_supabase"."marketplace_installations" (
  "id" uuid primary key default gen_random_uuid(),
  "configuration_id" text not null unique,
  "team_id" text,
  "user_id" text,
  "tenant" text,
  "status" text not null default 'active' constraint bsb_marketplace_installations_status_check check ("status" in ('active', 'suspended', 'removed')),
  "metadata" jsonb not null default '{}'::jsonb,
  "removed_at" timestamptz,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."marketplace_installations" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_installations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant_created: the installation created its tenant, so removing the
-- installation may delete it. access_token_secret_id: the Vault secret with
-- the access token Vercel handed out at installation.
alter table "better_supabase"."marketplace_installations" add column "tenant_created" boolean not null default false;
alter table "better_supabase"."marketplace_installations" add column "access_token_secret_id" uuid;
create index marketplace_installations_tenant_idx on "better_supabase"."marketplace_installations" ("tenant") where "tenant" is not null;
alter table "better_supabase"."marketplace_installations" enable row level security;
revoke all on "better_supabase"."marketplace_installations" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_installations" to service_role;

create table "better_supabase"."marketplace_plans" (
  "id" text primary key,
  "name" text not null,
  "kind" text not null default 'subscription' constraint bsb_marketplace_plans_kind_check check ("kind" in ('subscription', 'prepayment')),
  "details" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."marketplace_plans" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
alter table "better_supabase"."marketplace_plans" enable row level security;
revoke all on "better_supabase"."marketplace_plans" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_plans" to service_role;

create table "better_supabase"."marketplace_resources" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "external_id" text not null,
  "name" text not null,
  "plan_id" text references "better_supabase"."marketplace_plans" ("id") on delete set null,
  "status" text not null default 'ready' constraint bsb_marketplace_resources_status_check check ("status" in ('pending', 'ready', 'suspended', 'deleted')),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "external_id")
);
alter table "better_supabase"."marketplace_resources" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_resources"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant: the app's tenant the provision hook created or chose for the
-- resource. secret_refs: the app's handles for the secrets it handed out
-- (never the values), so a rotation can revoke the previous ones.
alter table "better_supabase"."marketplace_resources" add column "tenant" text;
alter table "better_supabase"."marketplace_resources" add column "tenant_created" boolean not null default false;
alter table "better_supabase"."marketplace_resources" add column "secret_refs" jsonb not null default '[]'::jsonb;
create index marketplace_resources_plan_idx on "better_supabase"."marketplace_resources" ("plan_id") where "plan_id" is not null;
alter table "better_supabase"."marketplace_resources" enable row level security;
revoke all on "better_supabase"."marketplace_resources" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_resources" to service_role;

create table "better_supabase"."marketplace_invoices" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "external_id" text not null,
  "state" text not null default 'pending',
  "period_starts_at" timestamptz,
  "period_ends_at" timestamptz,
  "total_minor" bigint not null default 0,
  "currency" text not null default 'USD',
  "items" jsonb not null default '[]'::jsonb,
  "event_at" timestamptz not null default now(),
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "external_id")
);
alter table "better_supabase"."marketplace_invoices" add constraint "bsb_vercel_marketplace_invoice_currency"
  check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."marketplace_invoices" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_invoices"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
alter table "better_supabase"."marketplace_invoices" enable row level security;
revoke all on "better_supabase"."marketplace_invoices" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_invoices" to service_role;

create table "better_supabase"."marketplace_meter_reports" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "resource_external_id" text not null default '',
  "meter_id" text not null,
  "period_starts_at" timestamptz not null,
  "period_ends_at" timestamptz not null,
  "quantity" numeric not null constraint bsb_marketplace_meter_reports_quantity_check check ("quantity" >= 0),
  "reported_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at")
);
-- reported_quantity: the total Vercel accepted for the period, so the next
-- report sends the rest as dayValue.
alter table "better_supabase"."marketplace_meter_reports" add column "reported_quantity" numeric not null default 0;
alter table "better_supabase"."marketplace_meter_reports" enable row level security;
revoke all on "better_supabase"."marketplace_meter_reports" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_meter_reports" to service_role;

-- Records an installation (or reactivates a removed one) for a configuration id.
create or replace function "better_supabase"."upsert_marketplace_installation"(configuration_id text, team_id text default null, user_id text default null, tenant text default null, metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."marketplace_installations";
  v_inserted boolean;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  v_inserted := not exists (select 1 from "better_supabase"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_installation.configuration_id);
  insert into "better_supabase"."marketplace_installations" ("configuration_id", "team_id", "user_id", "tenant", "metadata")
  values (upsert_marketplace_installation.configuration_id, upsert_marketplace_installation.team_id, upsert_marketplace_installation.user_id, upsert_marketplace_installation.tenant, coalesce(upsert_marketplace_installation.metadata, '{}'::jsonb))
  on conflict ("configuration_id") do update set
    "team_id" = coalesce(excluded."team_id", "better_supabase"."marketplace_installations"."team_id"),
    "user_id" = coalesce(excluded."user_id", "better_supabase"."marketplace_installations"."user_id"),
    "tenant" = coalesce(excluded."tenant", "better_supabase"."marketplace_installations"."tenant"),
    "metadata" = "better_supabase"."marketplace_installations"."metadata" || excluded."metadata",
    "status" = case when "better_supabase"."marketplace_installations"."status" = 'removed' then 'active' else "better_supabase"."marketplace_installations"."status" end,
    "removed_at" = case when "better_supabase"."marketplace_installations"."status" = 'removed' then null else "better_supabase"."marketplace_installations"."removed_at" end
  returning * into v_row;
  if v_inserted then
    null;
  else
    null;
  end if;
  return to_jsonb(v_row);
end;
$$;

-- The installation for a configuration id, or null.
create or replace function "better_supabase"."marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (select to_jsonb(x) from "better_supabase"."marketplace_installations" x where x."configuration_id" = marketplace_installation.configuration_id);
end;
$$;

-- Marks the installation removed and its resources deleted (Vercel
-- integration-configuration.removed); the rows stay for invoices and audit.
create or replace function "better_supabase"."delete_marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_installations" x set "status" = 'removed', "removed_at" = coalesce(x."removed_at", now())
  where x."configuration_id" = delete_marketplace_installation.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  if v_row."access_token_secret_id" is not null then
    delete from vault.secrets vs where vs.id = v_row."access_token_secret_id";
    update "better_supabase"."marketplace_installations" x set "access_token_secret_id" = null where x."id" = v_row."id"
    returning * into v_row;
  end if;
  update "better_supabase"."marketplace_resources" y set "status" = 'deleted' where y."installation_id" = v_row."id" and y."status" <> 'deleted';
  null;
  return to_jsonb(v_row);
end;
$$;

-- Creates or updates a plan Vercel bills against.
create or replace function "better_supabase"."upsert_marketplace_plan"(id text, name text, kind text default 'subscription', details jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."marketplace_plans";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  insert into "better_supabase"."marketplace_plans" ("id", "name", "kind", "details")
  values (upsert_marketplace_plan.id, upsert_marketplace_plan.name, coalesce(upsert_marketplace_plan.kind, 'subscription'), coalesce(upsert_marketplace_plan.details, '{}'::jsonb))
  on conflict ("id") do update set "name" = excluded."name", "kind" = excluded."kind", "details" = excluded."details"
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Provisions or updates a resource of an installation.
create or replace function "better_supabase"."upsert_marketplace_resource"(configuration_id text, external_id text, name text, plan_id text default null, status text default 'ready', metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_resource.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "better_supabase"."marketplace_resources" ("installation_id", "external_id", "name", "plan_id", "status", "metadata")
  values (v_installation, upsert_marketplace_resource.external_id, upsert_marketplace_resource.name, upsert_marketplace_resource.plan_id, coalesce(upsert_marketplace_resource.status, 'ready'), coalesce(upsert_marketplace_resource.metadata, '{}'::jsonb))
  on conflict ("installation_id", "external_id") do update set
    "name" = excluded."name",
    "plan_id" = coalesce(excluded."plan_id", "better_supabase"."marketplace_resources"."plan_id"),
    "status" = excluded."status",
    "metadata" = "better_supabase"."marketplace_resources"."metadata" || excluded."metadata"
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Stores an invoice Vercel sent, or its newer state. total_minor is the total
-- in the currency's minor units. An older event never overwrites a newer one
-- (event_at guard), so redelivery in any order is safe.

create or replace function "better_supabase"."record_marketplace_invoice"(configuration_id text, external_id text, state text, period_start timestamptz default null, period_end timestamptz default null, total_minor bigint default null, currency text default null, items jsonb default null, event_at timestamptz default now())
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_invoices";
  v_before text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = record_marketplace_invoice.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  select y."state" into v_before from "better_supabase"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  insert into "better_supabase"."marketplace_invoices" ("installation_id", "external_id", "state", "period_starts_at", "period_ends_at", "total_minor", "currency", "items", "event_at")
  values (v_installation, record_marketplace_invoice.external_id, record_marketplace_invoice.state, record_marketplace_invoice.period_start, record_marketplace_invoice.period_end, coalesce(record_marketplace_invoice.total_minor, 0), coalesce(upper(record_marketplace_invoice.currency), 'USD'), coalesce(record_marketplace_invoice.items, '[]'::jsonb), coalesce(record_marketplace_invoice.event_at, now()))
  on conflict ("installation_id", "external_id") do update set
    "state" = excluded."state",
    "period_starts_at" = coalesce(excluded."period_starts_at", "better_supabase"."marketplace_invoices"."period_starts_at"),
    "period_ends_at" = coalesce(excluded."period_ends_at", "better_supabase"."marketplace_invoices"."period_ends_at"),
    "total_minor" = case when record_marketplace_invoice.total_minor is null then "better_supabase"."marketplace_invoices"."total_minor" else excluded."total_minor" end,
    "currency" = case when record_marketplace_invoice.currency is null then "better_supabase"."marketplace_invoices"."currency" else excluded."currency" end,
    "items" = case when record_marketplace_invoice.items is null then "better_supabase"."marketplace_invoices"."items" else excluded."items" end,
    "event_at" = excluded."event_at"
  where "better_supabase"."marketplace_invoices"."event_at" <= excluded."event_at"
  returning * into v_row;
  if v_row."id" is null then
    select y.* into v_row from "better_supabase"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  elsif v_before is distinct from v_row."state" then
    null;
  end if;
  return to_jsonb(v_row) || jsonb_build_object('total_minor', v_row."total_minor"::text);
end;
$$;

-- Records a meter quantity for a period before it is sent to Vercel. The same
-- installation, resource, meter and period keep one row, so a retry updates it.
create or replace function "better_supabase"."record_marketplace_meter_report"(configuration_id text, meter_id text, period_start timestamptz, period_end timestamptz, quantity numeric, resource_external_id text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_meter_reports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = record_marketplace_meter_report.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "better_supabase"."marketplace_meter_reports" ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at", "quantity")
  values (v_installation, coalesce(record_marketplace_meter_report.resource_external_id, ''), record_marketplace_meter_report.meter_id, record_marketplace_meter_report.period_start, record_marketplace_meter_report.period_end, record_marketplace_meter_report.quantity)
  on conflict ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at") do update set
    "quantity" = excluded."quantity",
    "reported_at" = case when "better_supabase"."marketplace_meter_reports"."quantity" = excluded."quantity" then "better_supabase"."marketplace_meter_reports"."reported_at" end
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Marks reports as sent once Vercel accepted them, at their current quantity.
create or replace function "better_supabase"."mark_marketplace_meter_reported"(ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_meter_reports" x set "reported_at" = now(), "reported_quantity" = x."quantity" where x."id" = any (mark_marketplace_meter_reported.ids) and x."reported_at" is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Records what Vercel accepted: reports is [{ id, quantity }], the totals
-- sent. A report whose quantity grew since stays unreported, with the rest
-- left for the next call.
create or replace function "better_supabase"."mark_marketplace_meter_sent"(reports jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_meter_reports" x set
    "reported_quantity" = (y.value ->> 'quantity')::numeric,
    "reported_at" = case when x."quantity" = (y.value ->> 'quantity')::numeric then now() end
  from jsonb_array_elements(coalesce(mark_marketplace_meter_sent.reports, '[]'::jsonb)) y
  where x."id" = (y.value ->> 'id')::uuid;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Reports Vercel has not accepted yet, oldest period first.
create or replace function "better_supabase"."unreported_marketplace_meter_reports"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(x) order by x."period_starts_at", x."meter_id"), '[]'::jsonb)
    from "better_supabase"."marketplace_meter_reports" x join "better_supabase"."marketplace_installations" y on y."id" = x."installation_id"
    where y."configuration_id" = unreported_marketplace_meter_reports.configuration_id and x."reported_at" is null
  );
end;
$$;

-- Seals the access token Vercel handed out for an installation in Vault.
create or replace function "better_supabase"."seal_marketplace_access_token"(configuration_id text, access_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."marketplace_installations" x where x."configuration_id" = seal_marketplace_access_token.configuration_id;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  if v_row."access_token_secret_id" is null then
    update "better_supabase"."marketplace_installations" x set "access_token_secret_id" = vault.create_secret(
      seal_marketplace_access_token.access_token,
      'bs:marketplace:' || v_row."configuration_id" || ':' || gen_random_uuid()::text,
      'better-supabase Vercel Marketplace access token'
    ) where x."id" = v_row."id";
  else
    perform vault.update_secret(v_row."access_token_secret_id", seal_marketplace_access_token.access_token);
  end if;
end;
$$;

-- The sealed access token of an installation, or null.
create or replace function "better_supabase"."marketplace_access_token"(configuration_id text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select ds.decrypted_secret from "better_supabase"."marketplace_installations" x
    join vault.decrypted_secrets ds on ds.id = x."access_token_secret_id"
    where x."configuration_id" = marketplace_access_token.configuration_id
  );
end;
$$;

-- Links the app's tenant to an installation; created says the installation
-- made it, so removing the installation may delete it.
create or replace function "better_supabase"."link_marketplace_tenant"(configuration_id text, tenant text, created boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_installations" x set "tenant" = link_marketplace_tenant.tenant, "tenant_created" = coalesce(link_marketplace_tenant.created, false)
  where x."configuration_id" = link_marketplace_tenant.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- Stores the tenant and secret handles the provision hook returned; null
-- keeps the stored value.
create or replace function "better_supabase"."set_marketplace_resource_state"(configuration_id text, external_id text, tenant text default null, tenant_created boolean default null, secret_refs text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_resources" y set
    "tenant" = coalesce(set_marketplace_resource_state.tenant, y."tenant"),
    "tenant_created" = coalesce(set_marketplace_resource_state.tenant_created, y."tenant_created"),
    "secret_refs" = coalesce(to_jsonb(set_marketplace_resource_state.secret_refs), y."secret_refs")
  from "better_supabase"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = set_marketplace_resource_state.configuration_id
    and y."external_id" = set_marketplace_resource_state.external_id
  returning y.* into v_row;
  if v_row."id" is null then
    raise exception 'The installation has no resource with this id' using errcode = 'P0002', hint = 'MARKETPLACE_RESOURCE_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- A resource of an installation, or null.
create or replace function "better_supabase"."marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select to_jsonb(y) from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resource.configuration_id and y."external_id" = marketplace_resource.external_id
  );
end;
$$;

-- The resources of an installation that are not deleted.
create or replace function "better_supabase"."marketplace_resources"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(y) order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resources.configuration_id and y."status" <> 'deleted'
  );
end;
$$;

-- Tenant reads for a signed-in member of the tenant an installation or a
-- resource is linked to (link_marketplace_tenant, set_marketplace_resource_state).
-- They leave out the Vault handle of the access token and the app's secret
-- handles, so a settings page can show them without the service role.
create or replace function "better_supabase"."marketplace_installation_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_installation_for.tenant) then
    return null;
  end if;
  return (
    select to_jsonb(x) - 'access_token_secret_id'
    from "better_supabase"."marketplace_installations" x
    where x."tenant" = marketplace_installation_for.tenant and x."status"::text <> 'removed'
    order by x."created_at" desc
    limit 1
  );
end;
$$;

create or replace function "better_supabase"."marketplace_resources_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_resources_for.tenant) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(y) - 'secret_refs' order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where y."tenant" = marketplace_resources_for.tenant and y."status"::text <> 'deleted'
  );
end;
$$;

-- Marks a resource deleted; the row stays for invoices and audit.
create or replace function "better_supabase"."delete_marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_resources" y set "status" = 'deleted'
  from "better_supabase"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = delete_marketplace_resource.configuration_id
    and y."external_id" = delete_marketplace_resource.external_id
  returning y.* into v_row;
  return case when v_row."id" is null then null else to_jsonb(v_row) end;
end;
$$;

revoke execute on function "better_supabase"."upsert_marketplace_installation"(text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_installation"(text, text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_installation"(text) to service_role;
revoke execute on function "better_supabase"."delete_marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."delete_marketplace_installation"(text) to service_role;
revoke execute on function "better_supabase"."upsert_marketplace_plan"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_plan"(text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) to service_role;
revoke execute on function "better_supabase"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) to service_role;
revoke execute on function "better_supabase"."mark_marketplace_meter_reported"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_marketplace_meter_reported"(uuid[]) to service_role;
revoke execute on function "better_supabase"."unreported_marketplace_meter_reports"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."unreported_marketplace_meter_reports"(text) to service_role;
revoke execute on function "better_supabase"."mark_marketplace_meter_sent"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_marketplace_meter_sent"(jsonb) to service_role;
revoke execute on function "better_supabase"."seal_marketplace_access_token"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."seal_marketplace_access_token"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_access_token"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_access_token"(text) to service_role;
revoke execute on function "better_supabase"."link_marketplace_tenant"(text, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."link_marketplace_tenant"(text, text, boolean) to service_role;
revoke execute on function "better_supabase"."set_marketplace_resource_state"(text, text, text, boolean, text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."set_marketplace_resource_state"(text, text, text, boolean, text[]) to service_role;
revoke execute on function "better_supabase"."marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_resource"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_resources"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_resources"(text) to service_role;
revoke execute on function "better_supabase"."delete_marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."delete_marketplace_resource"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_installation_for"(text) from public, anon;
grant execute on function "better_supabase"."marketplace_installation_for"(text) to authenticated, service_role;
revoke execute on function "better_supabase"."marketplace_resources_for"(text) from public, anon;
grant execute on function "better_supabase"."marketplace_resources_for"(text) to authenticated, service_role;

-- blocks.vercel-marketplace.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."upsert_marketplace_installation"(configuration_id text, team_id text default null, user_id text default null, tenant text default null, metadata jsonb default '{}'::jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_marketplace_installation"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."upsert_marketplace_installation"(text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."upsert_marketplace_installation"(text, text, text, text, jsonb) to service_role;

create or replace function "api"."marketplace_installation"(configuration_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."marketplace_installation"($1) $$;
revoke execute on function "api"."marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "api"."marketplace_installation"(text) to service_role;

create or replace function "api"."delete_marketplace_installation"(configuration_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_marketplace_installation"($1) $$;
revoke execute on function "api"."delete_marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "api"."delete_marketplace_installation"(text) to service_role;

create or replace function "api"."upsert_marketplace_plan"(id text, name text, kind text default 'subscription', details jsonb default '{}'::jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_marketplace_plan"($1, $2, $3, $4) $$;
revoke execute on function "api"."upsert_marketplace_plan"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."upsert_marketplace_plan"(text, text, text, jsonb) to service_role;

create or replace function "api"."upsert_marketplace_resource"(configuration_id text, external_id text, name text, plan_id text default null, status text default 'ready', metadata jsonb default '{}'::jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_marketplace_resource"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) to service_role;

create or replace function "api"."record_marketplace_invoice"(configuration_id text, external_id text, state text, period_start timestamptz default null, period_end timestamptz default null, total_minor bigint default null, currency text default null, items jsonb default null, event_at timestamptz default now())
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_marketplace_invoice"($1, $2, $3, $4, $5, $6, $7, $8, $9) $$;
revoke execute on function "api"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) from public, anon, authenticated;
grant execute on function "api"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) to service_role;

create or replace function "api"."record_marketplace_meter_report"(configuration_id text, meter_id text, period_start timestamptz, period_end timestamptz, quantity numeric, resource_external_id text default '')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_marketplace_meter_report"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) from public, anon, authenticated;
grant execute on function "api"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) to service_role;

create or replace function "api"."mark_marketplace_meter_reported"(ids uuid[])
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."mark_marketplace_meter_reported"($1) $$;
revoke execute on function "api"."mark_marketplace_meter_reported"(uuid[]) from public, anon, authenticated;
grant execute on function "api"."mark_marketplace_meter_reported"(uuid[]) to service_role;

create or replace function "api"."unreported_marketplace_meter_reports"(configuration_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."unreported_marketplace_meter_reports"($1) $$;
revoke execute on function "api"."unreported_marketplace_meter_reports"(text) from public, anon, authenticated;
grant execute on function "api"."unreported_marketplace_meter_reports"(text) to service_role;

create or replace function "api"."mark_marketplace_meter_sent"(reports jsonb)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."mark_marketplace_meter_sent"($1) $$;
revoke execute on function "api"."mark_marketplace_meter_sent"(jsonb) from public, anon, authenticated;
grant execute on function "api"."mark_marketplace_meter_sent"(jsonb) to service_role;

create or replace function "api"."seal_marketplace_access_token"(configuration_id text, access_token text)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."seal_marketplace_access_token"($1, $2) $$;
revoke execute on function "api"."seal_marketplace_access_token"(text, text) from public, anon, authenticated;
grant execute on function "api"."seal_marketplace_access_token"(text, text) to service_role;

create or replace function "api"."marketplace_access_token"(configuration_id text)
returns text
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."marketplace_access_token"($1) $$;
revoke execute on function "api"."marketplace_access_token"(text) from public, anon, authenticated;
grant execute on function "api"."marketplace_access_token"(text) to service_role;

create or replace function "api"."link_marketplace_tenant"(configuration_id text, tenant text, created boolean default false)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."link_marketplace_tenant"($1, $2, $3) $$;
revoke execute on function "api"."link_marketplace_tenant"(text, text, boolean) from public, anon, authenticated;
grant execute on function "api"."link_marketplace_tenant"(text, text, boolean) to service_role;

create or replace function "api"."set_marketplace_resource_state"(configuration_id text, external_id text, tenant text default null, tenant_created boolean default null, secret_refs text[] default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_marketplace_resource_state"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."set_marketplace_resource_state"(text, text, text, boolean, text[]) from public, anon, authenticated;
grant execute on function "api"."set_marketplace_resource_state"(text, text, text, boolean, text[]) to service_role;

create or replace function "api"."marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."marketplace_resource"($1, $2) $$;
revoke execute on function "api"."marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "api"."marketplace_resource"(text, text) to service_role;

create or replace function "api"."marketplace_resources"(configuration_id text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."marketplace_resources"($1) $$;
revoke execute on function "api"."marketplace_resources"(text) from public, anon, authenticated;
grant execute on function "api"."marketplace_resources"(text) to service_role;

create or replace function "api"."delete_marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_marketplace_resource"($1, $2) $$;
revoke execute on function "api"."delete_marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "api"."delete_marketplace_resource"(text, text) to service_role;

create or replace function "api"."marketplace_installation_for"(tenant text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."marketplace_installation_for"($1) $$;
revoke execute on function "api"."marketplace_installation_for"(text) from public, anon;
grant execute on function "api"."marketplace_installation_for"(text) to authenticated, service_role;

create or replace function "api"."marketplace_resources_for"(tenant text)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."marketplace_resources_for"($1) $$;
revoke execute on function "api"."marketplace_resources_for"(text) from public, anon;
grant execute on function "api"."marketplace_resources_for"(text) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block-data vercel-marketplace
-- @bsb-hash sha256:4dc28b298b775c5d235d5ae2a04a41376fa759eb2299d9aed2da73741d1e4663
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('vercel-marketplace', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block vercel-marketplace@4 managed
-- @bsb-hash sha256:ac25d24429f90bad46b325ea7c4be3fce65f6735912bd5cc2c7f9e4329e97dc8
-- Vercel Marketplace provider state: installations per configuration id, provisioned resources with their tenant and secret handles, access tokens sealed in Vault, plans, invoices kept by event time and meter reports sent to Vercel per period. Only the service role calls it; createVercelMarketplace() in better-supabase/blocks/vercel-marketplace serves the Partner API, verifies webhooks, exchanges SSO codes and reports usage.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Vercel Marketplace: the teams that installed the integration, the resources
-- they provisioned, the plans, Vercel's invoices and the meter reports sent to
-- Vercel. Only the service role writes; the app's own tables point at an
-- installation through its tenant.
-- better_supabase.marketplace_installations is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."marketplace_installations" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."marketplace_installations" add column if not exists "configuration_id" text;
alter table "better_supabase"."marketplace_installations" add column if not exists "team_id" text;
alter table "better_supabase"."marketplace_installations" add column if not exists "user_id" text;
alter table "better_supabase"."marketplace_installations" add column if not exists "tenant" text;
alter table "better_supabase"."marketplace_installations" add column if not exists "status" text not null default 'active' constraint bsb_marketplace_installations_status_check check ("status" in ('active', 'suspended', 'removed'));
alter table "better_supabase"."marketplace_installations" add column if not exists "metadata" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."marketplace_installations" add column if not exists "removed_at" timestamptz;
alter table "better_supabase"."marketplace_installations" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "marketplace_installations_id_idx" on "better_supabase"."marketplace_installations" ("id");
alter table "better_supabase"."marketplace_installations" add column if not exists "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_installations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant_created: the installation created its tenant, so removing the
-- installation may delete it. access_token_secret_id: the Vault secret with
-- the access token Vercel handed out at installation.
alter table "better_supabase"."marketplace_installations" add column if not exists "tenant_created" boolean not null default false;
alter table "better_supabase"."marketplace_installations" add column if not exists "access_token_secret_id" uuid;
create index if not exists marketplace_installations_tenant_idx on "better_supabase"."marketplace_installations" ("tenant") where "tenant" is not null;
create unique index if not exists "bsb_marketplace_installations_configuration_key" on "better_supabase"."marketplace_installations" ("configuration_id");
alter table "better_supabase"."marketplace_installations" enable row level security;
grant all on "better_supabase"."marketplace_installations" to service_role;

-- better_supabase.marketplace_plans is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."marketplace_plans" add column if not exists "id" text;
alter table "better_supabase"."marketplace_plans" add column if not exists "name" text;
alter table "better_supabase"."marketplace_plans" add column if not exists "kind" text not null default 'subscription' constraint bsb_marketplace_plans_kind_check check ("kind" in ('subscription', 'prepayment'));
alter table "better_supabase"."marketplace_plans" add column if not exists "details" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."marketplace_plans" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."marketplace_plans" add column if not exists "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create unique index if not exists "bsb_marketplace_plans_id_key" on "better_supabase"."marketplace_plans" ("id");
alter table "better_supabase"."marketplace_plans" enable row level security;
grant all on "better_supabase"."marketplace_plans" to service_role;

-- better_supabase.marketplace_resources is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."marketplace_resources" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."marketplace_resources" add column if not exists "installation_id" uuid references "better_supabase"."marketplace_installations" ("id") on delete cascade;
alter table "better_supabase"."marketplace_resources" add column if not exists "external_id" text;
alter table "better_supabase"."marketplace_resources" add column if not exists "name" text;
alter table "better_supabase"."marketplace_resources" add column if not exists "plan_id" text references "better_supabase"."marketplace_plans" ("id") on delete set null;
alter table "better_supabase"."marketplace_resources" add column if not exists "status" text not null default 'ready' constraint bsb_marketplace_resources_status_check check ("status" in ('pending', 'ready', 'suspended', 'deleted'));
alter table "better_supabase"."marketplace_resources" add column if not exists "metadata" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."marketplace_resources" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "marketplace_resources_id_idx" on "better_supabase"."marketplace_resources" ("id");
alter table "better_supabase"."marketplace_resources" add column if not exists "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_resources"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant: the app's tenant the provision hook created or chose for the
-- resource. secret_refs: the app's handles for the secrets it handed out
-- (never the values), so a rotation can revoke the previous ones.
alter table "better_supabase"."marketplace_resources" add column if not exists "tenant" text;
alter table "better_supabase"."marketplace_resources" add column if not exists "tenant_created" boolean not null default false;
alter table "better_supabase"."marketplace_resources" add column if not exists "secret_refs" jsonb not null default '[]'::jsonb;
create index if not exists marketplace_resources_plan_idx on "better_supabase"."marketplace_resources" ("plan_id") where "plan_id" is not null;
create unique index if not exists "bsb_marketplace_resources_external_key" on "better_supabase"."marketplace_resources" ("installation_id", "external_id");
alter table "better_supabase"."marketplace_resources" enable row level security;
grant all on "better_supabase"."marketplace_resources" to service_role;

-- better_supabase.marketplace_invoices is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."marketplace_invoices" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."marketplace_invoices" add column if not exists "installation_id" uuid references "better_supabase"."marketplace_installations" ("id") on delete cascade;
alter table "better_supabase"."marketplace_invoices" add column if not exists "external_id" text;
alter table "better_supabase"."marketplace_invoices" add column if not exists "state" text not null default 'pending';
alter table "better_supabase"."marketplace_invoices" add column if not exists "period_starts_at" timestamptz;
alter table "better_supabase"."marketplace_invoices" add column if not exists "period_ends_at" timestamptz;
alter table "better_supabase"."marketplace_invoices" add column if not exists "total_minor" bigint not null default 0;
alter table "better_supabase"."marketplace_invoices" add column if not exists "currency" text not null default 'USD';
alter table "better_supabase"."marketplace_invoices" add column if not exists "items" jsonb not null default '[]'::jsonb;
alter table "better_supabase"."marketplace_invoices" add column if not exists "event_at" timestamptz not null default now();
alter table "better_supabase"."marketplace_invoices" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "marketplace_invoices_id_idx" on "better_supabase"."marketplace_invoices" ("id");
alter table "better_supabase"."marketplace_invoices" add column if not exists "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_invoices"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create unique index if not exists "bsb_marketplace_invoices_external_key" on "better_supabase"."marketplace_invoices" ("installation_id", "external_id");
alter table "better_supabase"."marketplace_invoices" enable row level security;
grant all on "better_supabase"."marketplace_invoices" to service_role;

-- better_supabase.marketplace_meter_reports is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."marketplace_meter_reports" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."marketplace_meter_reports" add column if not exists "installation_id" uuid references "better_supabase"."marketplace_installations" ("id") on delete cascade;
alter table "better_supabase"."marketplace_meter_reports" add column if not exists "resource_external_id" text not null default '';
alter table "better_supabase"."marketplace_meter_reports" add column if not exists "meter_id" text;
alter table "better_supabase"."marketplace_meter_reports" add column if not exists "period_starts_at" timestamptz;
alter table "better_supabase"."marketplace_meter_reports" add column if not exists "period_ends_at" timestamptz;
alter table "better_supabase"."marketplace_meter_reports" add column if not exists "quantity" numeric constraint bsb_marketplace_meter_reports_quantity_check check ("quantity" >= 0);
alter table "better_supabase"."marketplace_meter_reports" add column if not exists "reported_at" timestamptz;
alter table "better_supabase"."marketplace_meter_reports" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "marketplace_meter_reports_id_idx" on "better_supabase"."marketplace_meter_reports" ("id");
-- reported_quantity: the total Vercel accepted for the period, so the next
-- report sends the rest as dayValue.
alter table "better_supabase"."marketplace_meter_reports" add column if not exists "reported_quantity" numeric not null default 0;
create unique index if not exists "bsb_marketplace_meter_reports_period_key" on "better_supabase"."marketplace_meter_reports" ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at");
alter table "better_supabase"."marketplace_meter_reports" enable row level security;
grant all on "better_supabase"."marketplace_meter_reports" to service_role;

-- Records an installation (or reactivates a removed one) for a configuration id.
create or replace function "better_supabase"."upsert_marketplace_installation"(configuration_id text, team_id text default null, user_id text default null, tenant text default null, metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."marketplace_installations";
  v_inserted boolean;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  v_inserted := not exists (select 1 from "better_supabase"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_installation.configuration_id);
  insert into "better_supabase"."marketplace_installations" ("configuration_id", "team_id", "user_id", "tenant", "metadata")
  values (upsert_marketplace_installation.configuration_id, upsert_marketplace_installation.team_id, upsert_marketplace_installation.user_id, upsert_marketplace_installation.tenant, coalesce(upsert_marketplace_installation.metadata, '{}'::jsonb))
  on conflict ("configuration_id") do update set
    "team_id" = coalesce(excluded."team_id", "better_supabase"."marketplace_installations"."team_id"),
    "user_id" = coalesce(excluded."user_id", "better_supabase"."marketplace_installations"."user_id"),
    "tenant" = coalesce(excluded."tenant", "better_supabase"."marketplace_installations"."tenant"),
    "metadata" = "better_supabase"."marketplace_installations"."metadata" || excluded."metadata",
    "status" = case when "better_supabase"."marketplace_installations"."status" = 'removed' then better_supabase.as_column_type('active', (null::"better_supabase"."marketplace_installations")."status") else "better_supabase"."marketplace_installations"."status" end,
    "removed_at" = case when "better_supabase"."marketplace_installations"."status" = 'removed' then null else "better_supabase"."marketplace_installations"."removed_at" end
  returning * into v_row;
  if v_inserted then
    null;
  else
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'configuration_id', v_row."configuration_id", 'team_id', v_row."team_id", 'user_id', v_row."user_id", 'tenant', v_row."tenant", 'tenant_created', v_row."tenant_created", 'access_token_secret_id', v_row."access_token_secret_id", 'status', v_row."status", 'metadata', v_row."metadata", 'removed_at', v_row."removed_at", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

-- The installation for a configuration id, or null.
create or replace function "better_supabase"."marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (select jsonb_build_object('id', x."id", 'configuration_id', x."configuration_id", 'team_id', x."team_id", 'user_id', x."user_id", 'tenant', x."tenant", 'tenant_created', x."tenant_created", 'access_token_secret_id', x."access_token_secret_id", 'status', x."status", 'metadata', x."metadata", 'removed_at', x."removed_at", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."marketplace_installations" x where x."configuration_id" = marketplace_installation.configuration_id);
end;
$$;

-- Marks the installation removed and its resources deleted (Vercel
-- integration-configuration.removed); the rows stay for invoices and audit.
create or replace function "better_supabase"."delete_marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_installations" x set "status" = 'removed', "removed_at" = coalesce(x."removed_at", now())
  where x."configuration_id" = delete_marketplace_installation.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  if v_row."access_token_secret_id" is not null then
    delete from vault.secrets vs where vs.id = v_row."access_token_secret_id";
    update "better_supabase"."marketplace_installations" x set "access_token_secret_id" = null where x."id" = v_row."id"
    returning * into v_row;
  end if;
  update "better_supabase"."marketplace_resources" y set "status" = 'deleted' where y."installation_id" = v_row."id" and y."status" <> 'deleted';
  null;
  return jsonb_build_object('id', v_row."id", 'configuration_id', v_row."configuration_id", 'team_id', v_row."team_id", 'user_id', v_row."user_id", 'tenant', v_row."tenant", 'tenant_created', v_row."tenant_created", 'access_token_secret_id', v_row."access_token_secret_id", 'status', v_row."status", 'metadata', v_row."metadata", 'removed_at', v_row."removed_at", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

-- Creates or updates a plan Vercel bills against.
create or replace function "better_supabase"."upsert_marketplace_plan"(id text, name text, kind text default 'subscription', details jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."marketplace_plans";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  insert into "better_supabase"."marketplace_plans" ("id", "name", "kind", "details")
  values (upsert_marketplace_plan.id, upsert_marketplace_plan.name, better_supabase.as_column_type(coalesce(upsert_marketplace_plan.kind, 'subscription'), (null::"better_supabase"."marketplace_plans")."kind"), coalesce(upsert_marketplace_plan.details, '{}'::jsonb))
  on conflict ("id") do update set "name" = excluded."name", "kind" = excluded."kind", "details" = excluded."details"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'name', v_row."name", 'kind', v_row."kind", 'details', v_row."details", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

-- Provisions or updates a resource of an installation.
create or replace function "better_supabase"."upsert_marketplace_resource"(configuration_id text, external_id text, name text, plan_id text default null, status text default 'ready', metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_resource.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "better_supabase"."marketplace_resources" ("installation_id", "external_id", "name", "plan_id", "status", "metadata")
  values (v_installation, upsert_marketplace_resource.external_id, upsert_marketplace_resource.name, upsert_marketplace_resource.plan_id, better_supabase.as_column_type(coalesce(upsert_marketplace_resource.status, 'ready'), (null::"better_supabase"."marketplace_resources")."status"), coalesce(upsert_marketplace_resource.metadata, '{}'::jsonb))
  on conflict ("installation_id", "external_id") do update set
    "name" = excluded."name",
    "plan_id" = coalesce(excluded."plan_id", "better_supabase"."marketplace_resources"."plan_id"),
    "status" = excluded."status",
    "metadata" = "better_supabase"."marketplace_resources"."metadata" || excluded."metadata"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'installation_id', v_row."installation_id", 'external_id', v_row."external_id", 'name', v_row."name", 'plan_id', v_row."plan_id", 'status', v_row."status", 'metadata', v_row."metadata", 'tenant', v_row."tenant", 'tenant_created', v_row."tenant_created", 'secret_refs', v_row."secret_refs", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

-- Stores an invoice Vercel sent, or its newer state. total_minor is the total
-- in the currency's minor units. An older event never overwrites a newer one
-- (event_at guard), so redelivery in any order is safe.

create or replace function "better_supabase"."record_marketplace_invoice"(configuration_id text, external_id text, state text, period_start timestamptz default null, period_end timestamptz default null, total_minor bigint default null, currency text default null, items jsonb default null, event_at timestamptz default now())
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_invoices";
  v_before text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = record_marketplace_invoice.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  select y."state" into v_before from "better_supabase"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  insert into "better_supabase"."marketplace_invoices" ("installation_id", "external_id", "state", "period_starts_at", "period_ends_at", "total_minor", "currency", "items", "event_at")
  values (v_installation, record_marketplace_invoice.external_id, better_supabase.as_column_type(record_marketplace_invoice.state, (null::"better_supabase"."marketplace_invoices")."state"), record_marketplace_invoice.period_start, record_marketplace_invoice.period_end, coalesce(record_marketplace_invoice.total_minor, 0), coalesce(upper(record_marketplace_invoice.currency), 'USD'), coalesce(record_marketplace_invoice.items, '[]'::jsonb), coalesce(record_marketplace_invoice.event_at, now()))
  on conflict ("installation_id", "external_id") do update set
    "state" = excluded."state",
    "period_starts_at" = coalesce(excluded."period_starts_at", "better_supabase"."marketplace_invoices"."period_starts_at"),
    "period_ends_at" = coalesce(excluded."period_ends_at", "better_supabase"."marketplace_invoices"."period_ends_at"),
    "total_minor" = case when record_marketplace_invoice.total_minor is null then "better_supabase"."marketplace_invoices"."total_minor" else excluded."total_minor" end,
    "currency" = case when record_marketplace_invoice.currency is null then "better_supabase"."marketplace_invoices"."currency" else excluded."currency" end,
    "items" = case when record_marketplace_invoice.items is null then "better_supabase"."marketplace_invoices"."items" else excluded."items" end,
    "event_at" = excluded."event_at"
  where "better_supabase"."marketplace_invoices"."event_at" <= excluded."event_at"
  returning * into v_row;
  if v_row."id" is null then
    select y.* into v_row from "better_supabase"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  elsif v_before is distinct from v_row."state"::text then
    null;
  end if;
  return jsonb_build_object('id', v_row."id", 'installation_id', v_row."installation_id", 'external_id', v_row."external_id", 'state', v_row."state", 'period_starts_at', v_row."period_starts_at", 'period_ends_at', v_row."period_ends_at", 'total_minor', v_row."total_minor", 'currency', v_row."currency", 'items', v_row."items", 'event_at', v_row."event_at", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at") || jsonb_build_object('total_minor', v_row."total_minor"::text);
end;
$$;

-- Records a meter quantity for a period before it is sent to Vercel. The same
-- installation, resource, meter and period keep one row, so a retry updates it.
create or replace function "better_supabase"."record_marketplace_meter_report"(configuration_id text, meter_id text, period_start timestamptz, period_end timestamptz, quantity numeric, resource_external_id text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_meter_reports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = record_marketplace_meter_report.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "better_supabase"."marketplace_meter_reports" ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at", "quantity")
  values (v_installation, coalesce(record_marketplace_meter_report.resource_external_id, ''), record_marketplace_meter_report.meter_id, record_marketplace_meter_report.period_start, record_marketplace_meter_report.period_end, record_marketplace_meter_report.quantity)
  on conflict ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at") do update set
    "quantity" = excluded."quantity",
    "reported_at" = case when "better_supabase"."marketplace_meter_reports"."quantity" = excluded."quantity" then "better_supabase"."marketplace_meter_reports"."reported_at" end
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'installation_id', v_row."installation_id", 'resource_external_id', v_row."resource_external_id", 'meter_id', v_row."meter_id", 'period_starts_at', v_row."period_starts_at", 'period_ends_at', v_row."period_ends_at", 'quantity', v_row."quantity", 'reported_quantity', v_row."reported_quantity", 'reported_at', v_row."reported_at", 'created_at', v_row."created_at");
end;
$$;

-- Marks reports as sent once Vercel accepted them, at their current quantity.
create or replace function "better_supabase"."mark_marketplace_meter_reported"(ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_meter_reports" x set "reported_at" = now(), "reported_quantity" = x."quantity" where x."id" = any (mark_marketplace_meter_reported.ids) and x."reported_at" is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Records what Vercel accepted: reports is [{ id, quantity }], the totals
-- sent. A report whose quantity grew since stays unreported, with the rest
-- left for the next call.
create or replace function "better_supabase"."mark_marketplace_meter_sent"(reports jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_meter_reports" x set
    "reported_quantity" = (y.value ->> 'quantity')::numeric,
    "reported_at" = case when x."quantity" = (y.value ->> 'quantity')::numeric then now() end
  from jsonb_array_elements(coalesce(mark_marketplace_meter_sent.reports, '[]'::jsonb)) y
  where x."id" = (y.value ->> 'id')::uuid;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Reports Vercel has not accepted yet, oldest period first.
create or replace function "better_supabase"."unreported_marketplace_meter_reports"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'installation_id', x."installation_id", 'resource_external_id', x."resource_external_id", 'meter_id', x."meter_id", 'period_starts_at', x."period_starts_at", 'period_ends_at', x."period_ends_at", 'quantity', x."quantity", 'reported_quantity', x."reported_quantity", 'reported_at', x."reported_at", 'created_at', x."created_at") order by x."period_starts_at", x."meter_id"), '[]'::jsonb)
    from "better_supabase"."marketplace_meter_reports" x join "better_supabase"."marketplace_installations" y on y."id" = x."installation_id"
    where y."configuration_id" = unreported_marketplace_meter_reports.configuration_id and x."reported_at" is null
  );
end;
$$;

-- Seals the access token Vercel handed out for an installation in Vault.
create or replace function "better_supabase"."seal_marketplace_access_token"(configuration_id text, access_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."marketplace_installations" x where x."configuration_id" = seal_marketplace_access_token.configuration_id;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  if v_row."access_token_secret_id" is null then
    update "better_supabase"."marketplace_installations" x set "access_token_secret_id" = vault.create_secret(
      seal_marketplace_access_token.access_token,
      'bs:marketplace:' || v_row."configuration_id" || ':' || gen_random_uuid()::text,
      'better-supabase Vercel Marketplace access token'
    ) where x."id" = v_row."id";
  else
    perform vault.update_secret(v_row."access_token_secret_id", seal_marketplace_access_token.access_token);
  end if;
end;
$$;

-- The sealed access token of an installation, or null.
create or replace function "better_supabase"."marketplace_access_token"(configuration_id text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select ds.decrypted_secret from "better_supabase"."marketplace_installations" x
    join vault.decrypted_secrets ds on ds.id = x."access_token_secret_id"
    where x."configuration_id" = marketplace_access_token.configuration_id
  );
end;
$$;

-- Links the app's tenant to an installation; created says the installation
-- made it, so removing the installation may delete it.
create or replace function "better_supabase"."link_marketplace_tenant"(configuration_id text, tenant text, created boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_installations" x set "tenant" = link_marketplace_tenant.tenant, "tenant_created" = coalesce(link_marketplace_tenant.created, false)
  where x."configuration_id" = link_marketplace_tenant.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'configuration_id', v_row."configuration_id", 'team_id', v_row."team_id", 'user_id', v_row."user_id", 'tenant', v_row."tenant", 'tenant_created', v_row."tenant_created", 'access_token_secret_id', v_row."access_token_secret_id", 'status', v_row."status", 'metadata', v_row."metadata", 'removed_at', v_row."removed_at", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

-- Stores the tenant and secret handles the provision hook returned; null
-- keeps the stored value.
create or replace function "better_supabase"."set_marketplace_resource_state"(configuration_id text, external_id text, tenant text default null, tenant_created boolean default null, secret_refs text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_resources" y set
    "tenant" = coalesce(set_marketplace_resource_state.tenant, y."tenant"),
    "tenant_created" = coalesce(set_marketplace_resource_state.tenant_created, y."tenant_created"),
    "secret_refs" = coalesce(to_jsonb(set_marketplace_resource_state.secret_refs), y."secret_refs")
  from "better_supabase"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = set_marketplace_resource_state.configuration_id
    and y."external_id" = set_marketplace_resource_state.external_id
  returning y.* into v_row;
  if v_row."id" is null then
    raise exception 'The installation has no resource with this id' using errcode = 'P0002', hint = 'MARKETPLACE_RESOURCE_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'installation_id', v_row."installation_id", 'external_id', v_row."external_id", 'name', v_row."name", 'plan_id', v_row."plan_id", 'status', v_row."status", 'metadata', v_row."metadata", 'tenant', v_row."tenant", 'tenant_created', v_row."tenant_created", 'secret_refs', v_row."secret_refs", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

-- A resource of an installation, or null.
create or replace function "better_supabase"."marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('id', y."id", 'installation_id', y."installation_id", 'external_id', y."external_id", 'name', y."name", 'plan_id', y."plan_id", 'status', y."status", 'metadata', y."metadata", 'tenant', y."tenant", 'tenant_created', y."tenant_created", 'secret_refs', y."secret_refs", 'created_at', y."created_at", 'updated_at', y."updated_at") from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resource.configuration_id and y."external_id" = marketplace_resource.external_id
  );
end;
$$;

-- The resources of an installation that are not deleted.
create or replace function "better_supabase"."marketplace_resources"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'installation_id', y."installation_id", 'external_id', y."external_id", 'name', y."name", 'plan_id', y."plan_id", 'status', y."status", 'metadata', y."metadata", 'tenant', y."tenant", 'tenant_created', y."tenant_created", 'secret_refs', y."secret_refs", 'created_at', y."created_at", 'updated_at', y."updated_at") order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resources.configuration_id and y."status" <> 'deleted'
  );
end;
$$;

-- Tenant reads for a signed-in member of the tenant an installation or a
-- resource is linked to (link_marketplace_tenant, set_marketplace_resource_state).
-- They leave out the Vault handle of the access token and the app's secret
-- handles, so a settings page can show them without the service role.
create or replace function "better_supabase"."marketplace_installation_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_installation_for.tenant) then
    return null;
  end if;
  return (
    select jsonb_build_object('id', x."id", 'configuration_id', x."configuration_id", 'team_id', x."team_id", 'user_id', x."user_id", 'tenant', x."tenant", 'tenant_created', x."tenant_created", 'access_token_secret_id', x."access_token_secret_id", 'status', x."status", 'metadata', x."metadata", 'removed_at', x."removed_at", 'created_at', x."created_at", 'updated_at', x."updated_at") - 'access_token_secret_id'
    from "better_supabase"."marketplace_installations" x
    where x."tenant" = marketplace_installation_for.tenant and x."status"::text <> 'removed'
    order by x."created_at" desc
    limit 1
  );
end;
$$;

create or replace function "better_supabase"."marketplace_resources_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_resources_for.tenant) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'installation_id', y."installation_id", 'external_id', y."external_id", 'name', y."name", 'plan_id', y."plan_id", 'status', y."status", 'metadata', y."metadata", 'tenant', y."tenant", 'tenant_created', y."tenant_created", 'secret_refs', y."secret_refs", 'created_at', y."created_at", 'updated_at', y."updated_at") - 'secret_refs' order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where y."tenant" = marketplace_resources_for.tenant and y."status"::text <> 'deleted'
  );
end;
$$;

-- Marks a resource deleted; the row stays for invoices and audit.
create or replace function "better_supabase"."delete_marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_resources" y set "status" = 'deleted'
  from "better_supabase"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = delete_marketplace_resource.configuration_id
    and y."external_id" = delete_marketplace_resource.external_id
  returning y.* into v_row;
  return case when v_row."id" is null then null else jsonb_build_object('id', v_row."id", 'installation_id', v_row."installation_id", 'external_id', v_row."external_id", 'name', v_row."name", 'plan_id', v_row."plan_id", 'status', v_row."status", 'metadata', v_row."metadata", 'tenant', v_row."tenant", 'tenant_created', v_row."tenant_created", 'secret_refs', v_row."secret_refs", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at") end;
end;
$$;

revoke execute on function "better_supabase"."upsert_marketplace_installation"(text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_installation"(text, text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_installation"(text) to service_role;
revoke execute on function "better_supabase"."delete_marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."delete_marketplace_installation"(text) to service_role;
revoke execute on function "better_supabase"."upsert_marketplace_plan"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_plan"(text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) to service_role;
revoke execute on function "better_supabase"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) to service_role;
revoke execute on function "better_supabase"."mark_marketplace_meter_reported"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_marketplace_meter_reported"(uuid[]) to service_role;
revoke execute on function "better_supabase"."unreported_marketplace_meter_reports"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."unreported_marketplace_meter_reports"(text) to service_role;
revoke execute on function "better_supabase"."mark_marketplace_meter_sent"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_marketplace_meter_sent"(jsonb) to service_role;
revoke execute on function "better_supabase"."seal_marketplace_access_token"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."seal_marketplace_access_token"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_access_token"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_access_token"(text) to service_role;
revoke execute on function "better_supabase"."link_marketplace_tenant"(text, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."link_marketplace_tenant"(text, text, boolean) to service_role;
revoke execute on function "better_supabase"."set_marketplace_resource_state"(text, text, text, boolean, text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."set_marketplace_resource_state"(text, text, text, boolean, text[]) to service_role;
revoke execute on function "better_supabase"."marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_resource"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_resources"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_resources"(text) to service_role;
revoke execute on function "better_supabase"."delete_marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."delete_marketplace_resource"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_installation_for"(text) from public, anon;
grant execute on function "better_supabase"."marketplace_installation_for"(text) to authenticated, service_role;
revoke execute on function "better_supabase"."marketplace_resources_for"(text) from public, anon;
grant execute on function "better_supabase"."marketplace_resources_for"(text) to authenticated, service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block-data vercel-marketplace
-- @bsb-hash sha256:4dc28b298b775c5d235d5ae2a04a41376fa759eb2299d9aed2da73741d1e4663
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('vercel-marketplace', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block vercel-marketplace@4 managed
-- @bsb-hash sha256:e23e45e7e056b6c526befca9e4a19508aee38c935ae43b180531b51f5fd48fc2
-- Vercel Marketplace provider state: installations per configuration id, provisioned resources with their tenant and secret handles, access tokens sealed in Vault, plans, invoices kept by event time and meter reports sent to Vercel per period. Only the service role calls it; createVercelMarketplace() in better-supabase/blocks/vercel-marketplace serves the Partner API, verifies webhooks, exchanges SSO codes and reports usage.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Vercel Marketplace: the teams that installed the integration, the resources
-- they provisioned, the plans, Vercel's invoices and the meter reports sent to
-- Vercel. Only the service role writes; the app's own tables point at an
-- installation through its tenant.
create table "better_supabase"."marketplace_installations" (
  "id" uuid primary key default gen_random_uuid(),
  "configuration_id" text not null unique,
  "team_id" text,
  "user_id" text,
  "org_id" text,
  "status" text not null default 'active' constraint bsb_marketplace_installations_status_check check ("status" in ('active', 'suspended', 'removed')),
  "metadata" jsonb not null default '{}'::jsonb,
  "removed_at" timestamptz,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."marketplace_installations" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_installations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant_created: the installation created its tenant, so removing the
-- installation may delete it. access_token_secret_id: the Vault secret with
-- the access token Vercel handed out at installation.
alter table "better_supabase"."marketplace_installations" add column "tenant_created" boolean not null default false;
alter table "better_supabase"."marketplace_installations" add column "access_token_secret_id" uuid;
create index marketplace_installations_tenant_idx on "better_supabase"."marketplace_installations" ("org_id") where "org_id" is not null;
alter table "better_supabase"."marketplace_installations" enable row level security;
revoke all on "better_supabase"."marketplace_installations" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_installations" to service_role;

create table "better_supabase"."marketplace_plans" (
  "id" text primary key,
  "name" text not null,
  "kind" text not null default 'subscription' constraint bsb_marketplace_plans_kind_check check ("kind" in ('subscription', 'prepayment')),
  "details" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now()
);
alter table "better_supabase"."marketplace_plans" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_plans"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
alter table "better_supabase"."marketplace_plans" enable row level security;
revoke all on "better_supabase"."marketplace_plans" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_plans" to service_role;

create table "better_supabase"."marketplace_resources" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "external_id" text not null,
  "name" text not null,
  "plan_id" text references "better_supabase"."marketplace_plans" ("id") on delete set null,
  "status" text not null default 'ready' constraint bsb_marketplace_resources_status_check check ("status" in ('pending', 'ready', 'suspended', 'deleted')),
  "metadata" jsonb not null default '{}'::jsonb,
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "external_id")
);
alter table "better_supabase"."marketplace_resources" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_resources"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
-- tenant: the app's tenant the provision hook created or chose for the
-- resource. secret_refs: the app's handles for the secrets it handed out
-- (never the values), so a rotation can revoke the previous ones.
alter table "better_supabase"."marketplace_resources" add column "org_id" text;
alter table "better_supabase"."marketplace_resources" add column "tenant_created" boolean not null default false;
alter table "better_supabase"."marketplace_resources" add column "secret_refs" jsonb not null default '[]'::jsonb;
create index marketplace_resources_plan_idx on "better_supabase"."marketplace_resources" ("plan_id") where "plan_id" is not null;
alter table "better_supabase"."marketplace_resources" enable row level security;
revoke all on "better_supabase"."marketplace_resources" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_resources" to service_role;

create table "better_supabase"."marketplace_invoices" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "external_id" text not null,
  "state" text not null default 'pending',
  "period_starts_at" timestamptz,
  "period_ends_at" timestamptz,
  "total_minor" bigint not null default 0,
  "currency" text not null default 'USD',
  "items" jsonb not null default '[]'::jsonb,
  "event_at" timestamptz not null default now(),
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "external_id")
);
alter table "better_supabase"."marketplace_invoices" add constraint "bsb_vercel_marketplace_invoice_currency"
  check ("currency" ~ '^[A-Z]{3}$');
alter table "better_supabase"."marketplace_invoices" add column "updated_at" timestamptz not null default now();
create trigger bsb_updated_at before update on "better_supabase"."marketplace_invoices"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
alter table "better_supabase"."marketplace_invoices" enable row level security;
revoke all on "better_supabase"."marketplace_invoices" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_invoices" to service_role;

create table "better_supabase"."marketplace_meter_reports" (
  "id" uuid primary key default gen_random_uuid(),
  "installation_id" uuid not null references "better_supabase"."marketplace_installations" ("id") on delete cascade,
  "resource_external_id" text not null default '',
  "meter_id" text not null,
  "period_starts_at" timestamptz not null,
  "period_ends_at" timestamptz not null,
  "quantity" numeric not null constraint bsb_marketplace_meter_reports_quantity_check check ("quantity" >= 0),
  "reported_at" timestamptz,
  "created_at" timestamptz not null default now(),
  unique ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at")
);
-- reported_quantity: the total Vercel accepted for the period, so the next
-- report sends the rest as dayValue.
alter table "better_supabase"."marketplace_meter_reports" add column "reported_quantity" numeric not null default 0;
alter table "better_supabase"."marketplace_meter_reports" enable row level security;
revoke all on "better_supabase"."marketplace_meter_reports" from public, anon, authenticated;
grant all on "better_supabase"."marketplace_meter_reports" to service_role;

-- Records an installation (or reactivates a removed one) for a configuration id.
create or replace function "better_supabase"."upsert_marketplace_installation"(configuration_id text, team_id text default null, user_id text default null, tenant text default null, metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."marketplace_installations";
  v_inserted boolean;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  v_inserted := not exists (select 1 from "better_supabase"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_installation.configuration_id);
  insert into "better_supabase"."marketplace_installations" ("configuration_id", "team_id", "user_id", "org_id", "metadata")
  values (upsert_marketplace_installation.configuration_id, upsert_marketplace_installation.team_id, upsert_marketplace_installation.user_id, upsert_marketplace_installation.tenant, coalesce(upsert_marketplace_installation.metadata, '{}'::jsonb))
  on conflict ("configuration_id") do update set
    "team_id" = coalesce(excluded."team_id", "better_supabase"."marketplace_installations"."team_id"),
    "user_id" = coalesce(excluded."user_id", "better_supabase"."marketplace_installations"."user_id"),
    "org_id" = coalesce(excluded."org_id", "better_supabase"."marketplace_installations"."org_id"),
    "metadata" = "better_supabase"."marketplace_installations"."metadata" || excluded."metadata",
    "status" = case when "better_supabase"."marketplace_installations"."status" = 'removed' then 'active' else "better_supabase"."marketplace_installations"."status" end,
    "removed_at" = case when "better_supabase"."marketplace_installations"."status" = 'removed' then null else "better_supabase"."marketplace_installations"."removed_at" end
  returning * into v_row;
  if v_inserted then
    null;
  else
    null;
  end if;
  return to_jsonb(v_row);
end;
$$;

-- The installation for a configuration id, or null.
create or replace function "better_supabase"."marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (select to_jsonb(x) from "better_supabase"."marketplace_installations" x where x."configuration_id" = marketplace_installation.configuration_id);
end;
$$;

-- Marks the installation removed and its resources deleted (Vercel
-- integration-configuration.removed); the rows stay for invoices and audit.
create or replace function "better_supabase"."delete_marketplace_installation"(configuration_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_installations" x set "status" = 'removed', "removed_at" = coalesce(x."removed_at", now())
  where x."configuration_id" = delete_marketplace_installation.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  if v_row."access_token_secret_id" is not null then
    delete from vault.secrets vs where vs.id = v_row."access_token_secret_id";
    update "better_supabase"."marketplace_installations" x set "access_token_secret_id" = null where x."id" = v_row."id"
    returning * into v_row;
  end if;
  update "better_supabase"."marketplace_resources" y set "status" = 'deleted' where y."installation_id" = v_row."id" and y."status" <> 'deleted';
  null;
  return to_jsonb(v_row);
end;
$$;

-- Creates or updates a plan Vercel bills against.
create or replace function "better_supabase"."upsert_marketplace_plan"(id text, name text, kind text default 'subscription', details jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."marketplace_plans";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  insert into "better_supabase"."marketplace_plans" ("id", "name", "kind", "details")
  values (upsert_marketplace_plan.id, upsert_marketplace_plan.name, coalesce(upsert_marketplace_plan.kind, 'subscription'), coalesce(upsert_marketplace_plan.details, '{}'::jsonb))
  on conflict ("id") do update set "name" = excluded."name", "kind" = excluded."kind", "details" = excluded."details"
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Provisions or updates a resource of an installation.
create or replace function "better_supabase"."upsert_marketplace_resource"(configuration_id text, external_id text, name text, plan_id text default null, status text default 'ready', metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = upsert_marketplace_resource.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "better_supabase"."marketplace_resources" ("installation_id", "external_id", "name", "plan_id", "status", "metadata")
  values (v_installation, upsert_marketplace_resource.external_id, upsert_marketplace_resource.name, upsert_marketplace_resource.plan_id, coalesce(upsert_marketplace_resource.status, 'ready'), coalesce(upsert_marketplace_resource.metadata, '{}'::jsonb))
  on conflict ("installation_id", "external_id") do update set
    "name" = excluded."name",
    "plan_id" = coalesce(excluded."plan_id", "better_supabase"."marketplace_resources"."plan_id"),
    "status" = excluded."status",
    "metadata" = "better_supabase"."marketplace_resources"."metadata" || excluded."metadata"
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Stores an invoice Vercel sent, or its newer state. total_minor is the total
-- in the currency's minor units. An older event never overwrites a newer one
-- (event_at guard), so redelivery in any order is safe.

create or replace function "better_supabase"."record_marketplace_invoice"(configuration_id text, external_id text, state text, period_start timestamptz default null, period_end timestamptz default null, total_minor bigint default null, currency text default null, items jsonb default null, event_at timestamptz default now())
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_invoices";
  v_before text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = record_marketplace_invoice.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  select y."state" into v_before from "better_supabase"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  insert into "better_supabase"."marketplace_invoices" ("installation_id", "external_id", "state", "period_starts_at", "period_ends_at", "total_minor", "currency", "items", "event_at")
  values (v_installation, record_marketplace_invoice.external_id, record_marketplace_invoice.state, record_marketplace_invoice.period_start, record_marketplace_invoice.period_end, coalesce(record_marketplace_invoice.total_minor, 0), coalesce(upper(record_marketplace_invoice.currency), 'USD'), coalesce(record_marketplace_invoice.items, '[]'::jsonb), coalesce(record_marketplace_invoice.event_at, now()))
  on conflict ("installation_id", "external_id") do update set
    "state" = excluded."state",
    "period_starts_at" = coalesce(excluded."period_starts_at", "better_supabase"."marketplace_invoices"."period_starts_at"),
    "period_ends_at" = coalesce(excluded."period_ends_at", "better_supabase"."marketplace_invoices"."period_ends_at"),
    "total_minor" = case when record_marketplace_invoice.total_minor is null then "better_supabase"."marketplace_invoices"."total_minor" else excluded."total_minor" end,
    "currency" = case when record_marketplace_invoice.currency is null then "better_supabase"."marketplace_invoices"."currency" else excluded."currency" end,
    "items" = case when record_marketplace_invoice.items is null then "better_supabase"."marketplace_invoices"."items" else excluded."items" end,
    "event_at" = excluded."event_at"
  where "better_supabase"."marketplace_invoices"."event_at" <= excluded."event_at"
  returning * into v_row;
  if v_row."id" is null then
    select y.* into v_row from "better_supabase"."marketplace_invoices" y where y."installation_id" = v_installation and y."external_id" = record_marketplace_invoice.external_id;
  elsif v_before is distinct from v_row."state" then
    null;
  end if;
  return to_jsonb(v_row) || jsonb_build_object('total_minor', v_row."total_minor"::text);
end;
$$;

-- Records a meter quantity for a period before it is sent to Vercel. The same
-- installation, resource, meter and period keep one row, so a retry updates it.
create or replace function "better_supabase"."record_marketplace_meter_report"(configuration_id text, meter_id text, period_start timestamptz, period_end timestamptz, quantity numeric, resource_external_id text default '')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_installation uuid;
  v_row "better_supabase"."marketplace_meter_reports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select x."id" into v_installation from "better_supabase"."marketplace_installations" x where x."configuration_id" = record_marketplace_meter_report.configuration_id;
  if v_installation is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  insert into "better_supabase"."marketplace_meter_reports" ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at", "quantity")
  values (v_installation, coalesce(record_marketplace_meter_report.resource_external_id, ''), record_marketplace_meter_report.meter_id, record_marketplace_meter_report.period_start, record_marketplace_meter_report.period_end, record_marketplace_meter_report.quantity)
  on conflict ("installation_id", "resource_external_id", "meter_id", "period_starts_at", "period_ends_at") do update set
    "quantity" = excluded."quantity",
    "reported_at" = case when "better_supabase"."marketplace_meter_reports"."quantity" = excluded."quantity" then "better_supabase"."marketplace_meter_reports"."reported_at" end
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

-- Marks reports as sent once Vercel accepted them, at their current quantity.
create or replace function "better_supabase"."mark_marketplace_meter_reported"(ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_meter_reports" x set "reported_at" = now(), "reported_quantity" = x."quantity" where x."id" = any (mark_marketplace_meter_reported.ids) and x."reported_at" is null;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Records what Vercel accepted: reports is [{ id, quantity }], the totals
-- sent. A report whose quantity grew since stays unreported, with the rest
-- left for the next call.
create or replace function "better_supabase"."mark_marketplace_meter_sent"(reports jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_count integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_meter_reports" x set
    "reported_quantity" = (y.value ->> 'quantity')::numeric,
    "reported_at" = case when x."quantity" = (y.value ->> 'quantity')::numeric then now() end
  from jsonb_array_elements(coalesce(mark_marketplace_meter_sent.reports, '[]'::jsonb)) y
  where x."id" = (y.value ->> 'id')::uuid;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

-- Reports Vercel has not accepted yet, oldest period first.
create or replace function "better_supabase"."unreported_marketplace_meter_reports"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(x) order by x."period_starts_at", x."meter_id"), '[]'::jsonb)
    from "better_supabase"."marketplace_meter_reports" x join "better_supabase"."marketplace_installations" y on y."id" = x."installation_id"
    where y."configuration_id" = unreported_marketplace_meter_reports.configuration_id and x."reported_at" is null
  );
end;
$$;

-- Seals the access token Vercel handed out for an installation in Vault.
create or replace function "better_supabase"."seal_marketplace_access_token"(configuration_id text, access_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."marketplace_installations" x where x."configuration_id" = seal_marketplace_access_token.configuration_id;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  if v_row."access_token_secret_id" is null then
    update "better_supabase"."marketplace_installations" x set "access_token_secret_id" = vault.create_secret(
      seal_marketplace_access_token.access_token,
      'bs:marketplace:' || v_row."configuration_id" || ':' || gen_random_uuid()::text,
      'better-supabase Vercel Marketplace access token'
    ) where x."id" = v_row."id";
  else
    perform vault.update_secret(v_row."access_token_secret_id", seal_marketplace_access_token.access_token);
  end if;
end;
$$;

-- The sealed access token of an installation, or null.
create or replace function "better_supabase"."marketplace_access_token"(configuration_id text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select ds.decrypted_secret from "better_supabase"."marketplace_installations" x
    join vault.decrypted_secrets ds on ds.id = x."access_token_secret_id"
    where x."configuration_id" = marketplace_access_token.configuration_id
  );
end;
$$;

-- Links the app's tenant to an installation; created says the installation
-- made it, so removing the installation may delete it.
create or replace function "better_supabase"."link_marketplace_tenant"(configuration_id text, tenant text, created boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_installations";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_installations" x set "org_id" = link_marketplace_tenant.tenant, "tenant_created" = coalesce(link_marketplace_tenant.created, false)
  where x."configuration_id" = link_marketplace_tenant.configuration_id
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No installation has this configuration id' using errcode = 'P0002', hint = 'MARKETPLACE_INSTALLATION_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- Stores the tenant and secret handles the provision hook returned; null
-- keeps the stored value.
create or replace function "better_supabase"."set_marketplace_resource_state"(configuration_id text, external_id text, tenant text default null, tenant_created boolean default null, secret_refs text[] default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_resources" y set
    "org_id" = coalesce(set_marketplace_resource_state.tenant, y."org_id"),
    "tenant_created" = coalesce(set_marketplace_resource_state.tenant_created, y."tenant_created"),
    "secret_refs" = coalesce(to_jsonb(set_marketplace_resource_state.secret_refs), y."secret_refs")
  from "better_supabase"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = set_marketplace_resource_state.configuration_id
    and y."external_id" = set_marketplace_resource_state.external_id
  returning y.* into v_row;
  if v_row."id" is null then
    raise exception 'The installation has no resource with this id' using errcode = 'P0002', hint = 'MARKETPLACE_RESOURCE_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- A resource of an installation, or null.
create or replace function "better_supabase"."marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select to_jsonb(y) from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resource.configuration_id and y."external_id" = marketplace_resource.external_id
  );
end;
$$;

-- The resources of an installation that are not deleted.
create or replace function "better_supabase"."marketplace_resources"(configuration_id text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(y) order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where x."configuration_id" = marketplace_resources.configuration_id and y."status" <> 'deleted'
  );
end;
$$;

-- Tenant reads for a signed-in member of the tenant an installation or a
-- resource is linked to (link_marketplace_tenant, set_marketplace_resource_state).
-- They leave out the Vault handle of the access token and the app's secret
-- handles, so a settings page can show them without the service role.
create or replace function "better_supabase"."marketplace_installation_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_installation_for.tenant) then
    return null;
  end if;
  return (
    select to_jsonb(x) - 'access_token_secret_id'
    from "better_supabase"."marketplace_installations" x
    where x."org_id" = marketplace_installation_for.tenant and x."status"::text <> 'removed'
    order by x."created_at" desc
    limit 1
  );
end;
$$;

create or replace function "better_supabase"."marketplace_resources_for"(tenant text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not exists (select 1 from better_supabase.member_organization_ids() as m(id) where m.id::text = marketplace_resources_for.tenant) then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(y) - 'secret_refs' order by y."created_at"), '[]'::jsonb)
    from "better_supabase"."marketplace_resources" y join "better_supabase"."marketplace_installations" x on x."id" = y."installation_id"
    where y."org_id" = marketplace_resources_for.tenant and y."status"::text <> 'deleted'
  );
end;
$$;

-- Marks a resource deleted; the row stays for invoices and audit.
create or replace function "better_supabase"."delete_marketplace_resource"(configuration_id text, external_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."marketplace_resources";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role manages Marketplace installations' using errcode = '42501', hint = 'MARKETPLACE_FORBIDDEN';
  end if;
  update "better_supabase"."marketplace_resources" y set "status" = 'deleted'
  from "better_supabase"."marketplace_installations" x
  where x."id" = y."installation_id"
    and x."configuration_id" = delete_marketplace_resource.configuration_id
    and y."external_id" = delete_marketplace_resource.external_id
  returning y.* into v_row;
  return case when v_row."id" is null then null else to_jsonb(v_row) end;
end;
$$;

revoke execute on function "better_supabase"."upsert_marketplace_installation"(text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_installation"(text, text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_installation"(text) to service_role;
revoke execute on function "better_supabase"."delete_marketplace_installation"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."delete_marketplace_installation"(text) to service_role;
revoke execute on function "better_supabase"."upsert_marketplace_plan"(text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_plan"(text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_marketplace_resource"(text, text, text, text, text, jsonb) to service_role;
revoke execute on function "better_supabase"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."record_marketplace_invoice"(text, text, text, timestamptz, timestamptz, bigint, text, jsonb, timestamptz) to service_role;
revoke execute on function "better_supabase"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) from public, anon, authenticated;
grant execute on function "better_supabase"."record_marketplace_meter_report"(text, text, timestamptz, timestamptz, numeric, text) to service_role;
revoke execute on function "better_supabase"."mark_marketplace_meter_reported"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_marketplace_meter_reported"(uuid[]) to service_role;
revoke execute on function "better_supabase"."unreported_marketplace_meter_reports"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."unreported_marketplace_meter_reports"(text) to service_role;
revoke execute on function "better_supabase"."mark_marketplace_meter_sent"(jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."mark_marketplace_meter_sent"(jsonb) to service_role;
revoke execute on function "better_supabase"."seal_marketplace_access_token"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."seal_marketplace_access_token"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_access_token"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_access_token"(text) to service_role;
revoke execute on function "better_supabase"."link_marketplace_tenant"(text, text, boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."link_marketplace_tenant"(text, text, boolean) to service_role;
revoke execute on function "better_supabase"."set_marketplace_resource_state"(text, text, text, boolean, text[]) from public, anon, authenticated;
grant execute on function "better_supabase"."set_marketplace_resource_state"(text, text, text, boolean, text[]) to service_role;
revoke execute on function "better_supabase"."marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_resource"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_resources"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."marketplace_resources"(text) to service_role;
revoke execute on function "better_supabase"."delete_marketplace_resource"(text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."delete_marketplace_resource"(text, text) to service_role;
revoke execute on function "better_supabase"."marketplace_installation_for"(text) from public, anon;
grant execute on function "better_supabase"."marketplace_installation_for"(text) to authenticated, service_role;
revoke execute on function "better_supabase"."marketplace_resources_for"(text) from public, anon;
grant execute on function "better_supabase"."marketplace_resources_for"(text) to authenticated, service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_112_vercel_marketplace.sql
-- better-supabase module: vercel-marketplace
-- @bsb-block-data vercel-marketplace
-- @bsb-hash sha256:4dc28b298b775c5d235d5ae2a04a41376fa759eb2299d9aed2da73741d1e4663
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('vercel-marketplace', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
