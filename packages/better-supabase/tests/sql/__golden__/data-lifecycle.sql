-- ==== alone: schema supabase/schemas/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block data-lifecycle@11 managed
-- @bsb-hash sha256:77644c9a3fe56f98585c79da710fa25979c36afa5592a6379cbf9d513808c9b0
-- Data exports per user or organization from every installed module's tables and the app's, written to a private bucket by the app's export job, and organization deletion with a grace period that disables the tenant before a purge job deletes its rows.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Exports of a user's or an organization's data, written by the app's
-- export job as one NDJSON file per table under {id}/ in the data-exports bucket.
create table "better_supabase"."data_exports" (
  "id" uuid primary key default gen_random_uuid(),
  "subject" text not null,
  "user_id" uuid references auth.users (id) on delete cascade,
  "tenant_id" uuid,
  "status" text not null default 'pending' constraint bsb_data_exports_status_check check ("status" in ('pending', 'running', 'ready', 'failed')),
  "bucket" text not null default 'data-exports',
  "files" text[] not null default '{}',
  "error" text,
  "requested_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "requested_at" timestamptz not null default now(),
  "completed_at" timestamptz,
  "expires_at" timestamptz
);
alter table "better_supabase"."data_exports" add column "subject_type" text;
alter table "better_supabase"."data_exports" add column "subject_id" text;
alter table "better_supabase"."data_exports" add column "format" text;
alter table "better_supabase"."data_exports" add constraint "bsb_data_exports_subject" check (case "subject"
  when 'user' then "user_id" is not null and "tenant_id" is null and "subject_type" is null and "subject_id" is null
  when 'organization' then "tenant_id" is not null and "user_id" is null and "subject_type" is null and "subject_id" is null
  when 'record' then "subject_type" is not null and "subject_id" is not null and "user_id" is null
  else false
end);
alter table "better_supabase"."data_exports" add constraint "bsb_data_exports_format" check ("format" is null or "format" in ('ndjson', 'csv'));
create unique index "data_exports_open_record_idx" on "better_supabase"."data_exports" ("subject_type", "subject_id", "requested_by") where "status" in ('pending', 'running') and "subject" = 'record';
create unique index data_exports_open_user_idx on "better_supabase"."data_exports" ("user_id") where "status" in ('pending', 'running') and "subject" = 'user';
create unique index data_exports_open_tenant_idx on "better_supabase"."data_exports" ("tenant_id") where "status" in ('pending', 'running') and "subject" = 'organization';
create index data_exports_requested_by_idx on "better_supabase"."data_exports" ("requested_by");
create index data_exports_user_idx on "better_supabase"."data_exports" ("user_id") where "user_id" is not null;
alter table "better_supabase"."data_exports" enable row level security;
revoke all on "better_supabase"."data_exports" from public, anon, authenticated;
grant select on "better_supabase"."data_exports" to authenticated;
grant all on "better_supabase"."data_exports" to service_role;
create policy bsb_data_exports_read on "better_supabase"."data_exports"
  for select to authenticated
  using ("requested_by" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('data_lifecycle.export'))));

-- Organizations waiting for their purge. Requesting disables the tenant
-- through the access contract; cancelling enables it again unless it was
-- disabled before.
create table "better_supabase"."organization_deletions" (
  "tenant_id" uuid primary key,
  "requested_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "requested_at" timestamptz not null default now(),
  "purge_at" timestamptz not null,
  "cancelled_at" timestamptz,
  "purged_at" timestamptz,
  "previously_disabled" boolean not null default false,
  "disabled_at" timestamptz
);
create index organization_deletions_due_idx on "better_supabase"."organization_deletions" ("purge_at") where "cancelled_at" is null and "purged_at" is null;
create index organization_deletions_requested_by_idx on "better_supabase"."organization_deletions" ("requested_by") where "requested_by" is not null;
alter table "better_supabase"."organization_deletions" enable row level security;
revoke all on "better_supabase"."organization_deletions" from public, anon, authenticated;
grant all on "better_supabase"."organization_deletions" to service_role;

-- How long each kind of record is kept: for one tenant, for the tenants
-- on a plan, or for every tenant (both null). A purge keeps a row while
-- retention_for says so, whatever its own older_than argument.
create table "better_supabase"."retention_policies" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "plan" text,
  "kind" text not null constraint bsb_retention_policies_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "keep" interval not null constraint bsb_retention_policies_keep_check check ("keep" > interval '0'),
  "updated_at" timestamptz not null default now(),
  constraint bsb_retention_policies_check check ("tenant_id" is null or "plan" is null),
  unique nulls not distinct ("kind", "tenant_id", "plan")
);
create index retention_policies_tenant_idx on "better_supabase"."retention_policies" ("tenant_id");
alter table "better_supabase"."retention_policies" enable row level security;
revoke all on "better_supabase"."retention_policies" from public, anon, authenticated;
grant all on "better_supabase"."retention_policies" to service_role;

-- Legal holds: while one is active (released_at null), no purge deletes
-- the records it covers. A null tenant holds every tenant, a null kind
-- every kind.
create table "better_supabase"."legal_holds" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "kind" text constraint bsb_legal_holds_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "reason" text not null constraint bsb_legal_holds_reason_check check (length("reason") >= 1 and length("reason") <= 1000),
  "placed_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "placed_at" timestamptz not null default now(),
  "released_by" uuid references auth.users (id) on delete set null,
  "released_at" timestamptz
);
create index legal_holds_tenant_idx on "better_supabase"."legal_holds" ("tenant_id");
create index legal_holds_active_idx on "better_supabase"."legal_holds" ("tenant_id", "kind") where "released_at" is null;
create index legal_holds_placed_by_idx on "better_supabase"."legal_holds" ("placed_by") where "placed_by" is not null;
create index legal_holds_released_by_idx on "better_supabase"."legal_holds" ("released_by") where "released_by" is not null;
alter table "better_supabase"."legal_holds" enable row level security;
revoke all on "better_supabase"."legal_holds" from public, anon, authenticated;
grant all on "better_supabase"."legal_holds" to service_role;

-- The tenant's policy for a kind, else its plan's (the shortest when it has
-- several plans), else the policy for every tenant; null without one.
create or replace function "better_supabase"."retention_for"(kind text, tenant text default null)
returns interval
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_keep interval;
begin
  if retention_for.tenant is not null then
    select x."keep" into v_keep from "better_supabase"."retention_policies" x
    where x."kind" = retention_for.kind and x."tenant_id"::text = retention_for.tenant;
    if v_keep is not null then
      return v_keep;
    end if;
    
  end if;
  select x."keep" into v_keep from "better_supabase"."retention_policies" x
  where x."kind" = retention_for.kind and x."tenant_id" is null and x."plan" is null;
  return v_keep;
end;
$$;

-- The shortest time any policy keeps a kind, so a purge can bound its scan
-- on the timestamp index before it asks retention_for per row.
create or replace function "better_supabase"."retention_floor"(kind text)
returns interval
language sql
stable
security definer
set search_path = ''
as $$
  select min(x."keep") from "better_supabase"."retention_policies" x where x."kind" = retention_floor.kind
$$;

-- Whether an active hold covers the kind for the tenant. A null tenant (a
-- row that belongs to no tenant) is covered only by a hold on every tenant.
create or replace function "better_supabase"."is_held"(kind text, tenant text default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind" = is_held.kind)
      and (x."tenant_id" is null or x."tenant_id"::text = is_held.tenant)
  )
$$;

-- retention_for and is_held for a purge's where clause: answered once per
-- tenant and statement, kept in a transaction-local setting under the
-- statement's timestamp, so a purge of a million rows asks the policy tables once
-- per tenant instead of once per row. A later statement in the same transaction
-- reads the tables again.
create or replace function "better_supabase"."retention_for_memo"(kind text, tenant text default null)
returns interval
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'rf' || md5(statement_timestamp()::text || retention_for_memo.kind || coalesce(retention_for_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_keep interval;
begin
  if v_memo is not null then
    return nullif(v_memo, '-')::interval;
  end if;
  v_keep := "better_supabase"."retention_for"(retention_for_memo.kind, retention_for_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, coalesce(v_keep::text, '-'));
  return v_keep;
end;
$$;

create or replace function "better_supabase"."is_held_memo"(kind text, tenant text default null)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'ih' || md5(statement_timestamp()::text || is_held_memo.kind || coalesce(is_held_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_held boolean;
begin
  if v_memo is not null then
    return v_memo = 't';
  end if;
  v_held := "better_supabase"."is_held"(is_held_memo.kind, is_held_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, case when v_held then 't' else 'f' end);
  return v_held;
end;
$$;

-- Before when every tenant's rows of a kind may go, so a purge can drop a
-- whole partition: null while any hold covers the kind, else the longest
-- policy or the fallback, whichever keeps more.
create or replace function "better_supabase"."retention_cutoff"(kind text, fallback interval)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select case when exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind" = retention_cutoff.kind)
  ) then null else now() - greatest(
    fallback,
    (select max(x."keep") from "better_supabase"."retention_policies" x where x."kind" = retention_cutoff.kind)
  ) end
$$;

create or replace function "better_supabase"."set_retention_policy"(kind text, keep interval, tenant uuid default null, plan text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."retention_policies";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  insert into "better_supabase"."retention_policies" as x ("kind", "keep", "tenant_id", "plan")
  values (set_retention_policy.kind, set_retention_policy.keep, set_retention_policy.tenant, set_retention_policy.plan)
  on conflict ("kind", "tenant_id", "plan") do update set
    "keep" = excluded."keep",
    "updated_at" = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."delete_retention_policy"(kind text, tenant uuid default null, plan text default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role removes retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  delete from "better_supabase"."retention_policies" x
  where x."kind" = delete_retention_policy.kind
    and x."tenant_id" is not distinct from delete_retention_policy.tenant
    and x."plan" is not distinct from delete_retention_policy.plan;
  return found;
end;
$$;

create or replace function "better_supabase"."list_retention_policies"(kind text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."kind", x."tenant_id" nulls first, x."plan" nulls first), '[]'::jsonb)
  from "better_supabase"."retention_policies" x
  where list_retention_policies.kind is null or x."kind" = list_retention_policies.kind
$$;

create or replace function "better_supabase"."place_legal_hold"(reason text, tenant uuid default null, kind text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role places legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  insert into "better_supabase"."legal_holds" ("reason", "tenant_id", "kind", "placed_by")
  values (place_legal_hold.reason, place_legal_hold.tenant, place_legal_hold.kind, auth.uid())
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Releasing keeps the row, so the holds stay on record.
create or replace function "better_supabase"."release_legal_hold"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role releases legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  update "better_supabase"."legal_holds" x set "released_at" = now(), "released_by" = auth.uid()
  where x."id" = release_legal_hold.id and x."released_at" is null
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  null;
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."list_legal_holds"(include_released boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."placed_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."legal_holds" x
  where list_legal_holds.include_released or x."released_at" is null
$$;

revoke execute on function "better_supabase"."retention_for"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_floor"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."is_held"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_for_memo"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."is_held_memo"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_cutoff"(text, interval) from public, anon, authenticated;
revoke execute on function "better_supabase"."set_retention_policy"(text, interval, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."delete_retention_policy"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_retention_policies"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."place_legal_hold"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."release_legal_hold"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_legal_holds"(boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."retention_for"(text, text) to service_role;
grant execute on function "better_supabase"."retention_floor"(text) to service_role;
grant execute on function "better_supabase"."is_held"(text, text) to service_role;
grant execute on function "better_supabase"."retention_for_memo"(text, text) to service_role;
grant execute on function "better_supabase"."is_held_memo"(text, text) to service_role;
grant execute on function "better_supabase"."retention_cutoff"(text, interval) to service_role;
grant execute on function "better_supabase"."set_retention_policy"(text, interval, uuid, text) to service_role;
grant execute on function "better_supabase"."delete_retention_policy"(text, uuid, text) to service_role;
grant execute on function "better_supabase"."list_retention_policies"(text) to service_role;
grant execute on function "better_supabase"."place_legal_hold"(text, uuid, text) to service_role;
grant execute on function "better_supabase"."release_legal_hold"(uuid) to service_role;
grant execute on function "better_supabase"."list_legal_holds"(boolean) to service_role;

-- Deletes the rows of the storage limitation kinds whose retention policy has
-- run out (service role): rejected and withdrawn job applications, mail opens
-- and clicks, call recordings and enrichment data, each only when its module is
-- installed. At most batch rows per kind and call. A legal hold on the kind or a
-- restriction of processing on the row's record keeps it. Returns { kind: rows,
-- objects: [{ bucket, path }] }, the Storage objects of deleted recordings for
-- the caller to remove.
create or replace function "better_supabase"."purge_expired_records"(batch integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_objects jsonb := '[]'::jsonb;
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges expired records' using errcode = '42501', hint = 'DATA_PURGE_FORBIDDEN';
  end if;
  return v_done || jsonb_build_object('objects', v_objects);
end;
$$;
revoke execute on function "better_supabase"."purge_expired_records"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."purge_expired_records"(integer) to service_role;

-- Fiscal retention: how long each organization keeps its invoices, entries
-- and payments, counted from the end of their fiscal year. extended is the
-- 10-year flag (real estate, OSS supplies); the default is 7 years.
create table "better_supabase"."fiscal_retention_settings" (
  "tenant_id" uuid primary key,
  "extended" boolean not null default false,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."fiscal_retention_settings" enable row level security;
revoke all on "better_supabase"."fiscal_retention_settings" from public, anon, authenticated;
grant all on "better_supabase"."fiscal_retention_settings" to service_role;

-- The date until which each held row must stay, by table and row key. An
-- authorization layer compares retain_until with the clock before it lets a
-- caller delete the row. stamp_fiscal_retention keeps it current and only ever
-- extends it.
create table "better_supabase"."fiscal_retained" (
  "tenant_id" uuid not null,
  "table_name" text not null,
  "row_key" text not null,
  "retain_until" date not null,
  "stamped_at" timestamptz not null default now(),
  primary key ("table_name", "row_key")
);
create index fiscal_retained_tenant_idx on "better_supabase"."fiscal_retained" ("tenant_id");
alter table "better_supabase"."fiscal_retained" enable row level security;
revoke all on "better_supabase"."fiscal_retained" from public, anon, authenticated;
grant all on "better_supabase"."fiscal_retained" to service_role;

-- The held rows of a purged organization, kept as JSON until retain_until.
-- Only the service role and platform staff read it.
create table "better_supabase"."fiscal_archive" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "table_name" text not null,
  "row_key" text not null,
  "row_data" jsonb not null,
  "retain_until" date not null,
  "archived_at" timestamptz not null default now(),
  unique ("table_name", "row_key")
);
create index fiscal_archive_tenant_idx on "better_supabase"."fiscal_archive" ("tenant_id", "id");
create index fiscal_archive_retain_idx on "better_supabase"."fiscal_archive" ("retain_until");
alter table "better_supabase"."fiscal_archive" enable row level security;
revoke all on "better_supabase"."fiscal_archive" from public, anon, authenticated;
grant select on "better_supabase"."fiscal_archive" to authenticated;
grant all on "better_supabase"."fiscal_archive" to service_role;

-- The last day a row dated on_date must be kept: the end of its fiscal year
-- (the month fiscalYearEnd closes it) plus the organization's retention years.
create or replace function "better_supabase"."fiscal_retain_until"(tenant text, on_date date)
returns date
language sql
stable
security invoker
set search_path = ''
as $$
  select (
    make_date(
      extract(year from fiscal_retain_until.on_date)::integer
        + case when extract(month from fiscal_retain_until.on_date) > 12 then 1 else 0 end,
      12, 1
    ) + interval '1 month - 1 day'
    + make_interval(years => case when exists (
      select 1 from "better_supabase"."fiscal_retention_settings" x where x."tenant_id"::text = fiscal_retain_until.tenant and x."extended"
    ) then 10 else 7 end)
  )::date
$$;

-- Sets the 10-year flag for an organization (service role). Restamping extends
-- the rows already held; it never shortens a period.
create or replace function "better_supabase"."set_fiscal_retention"(tenant uuid, extended boolean)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."fiscal_retention_settings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  insert into "better_supabase"."fiscal_retention_settings" as x ("tenant_id", "extended")
  values (set_fiscal_retention.tenant, set_fiscal_retention.extended)
  on conflict ("tenant_id") do update set "extended" = excluded."extended", "updated_at" = now()
  returning * into v_row;
  perform "better_supabase"."fiscal_stamp"(set_fiscal_retention.tenant::text);
  return to_jsonb(v_row);
end;
$$;

-- An organization's fiscal retention: the flag, the years, the rows held and
-- archived, and the last day any of them must be kept.
create or replace function "better_supabase"."get_fiscal_retention"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'extended', coalesce((select x."extended" from "better_supabase"."fiscal_retention_settings" x where x."tenant_id" = get_fiscal_retention.tenant), false),
    'years', case when coalesce((select x."extended" from "better_supabase"."fiscal_retention_settings" x where x."tenant_id" = get_fiscal_retention.tenant), false) then 10 else 7 end,
    'held', (select count(*) from "better_supabase"."fiscal_retained" k where k."tenant_id" = get_fiscal_retention.tenant),
    'archived', (select count(*) from "better_supabase"."fiscal_archive" k where k."tenant_id" = get_fiscal_retention.tenant),
    'retainUntil', (select max(m) from (
      select max(k."retain_until") as m from "better_supabase"."fiscal_retained" k where k."tenant_id" = get_fiscal_retention.tenant
      union all
      select max(k."retain_until") from "better_supabase"."fiscal_archive" k where k."tenant_id" = get_fiscal_retention.tenant
    ) u)
  )
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare. No caller check: only erase_data_subject
-- and the service-role functions below run it.
create or replace function "better_supabase"."fiscal_stamp"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  return v_done;
end;
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare (service role). Run it after rows are
-- issued or posted; deleting an organization and erasing a person stamp first.
-- Returns { table: rows stamped }.
create or replace function "better_supabase"."stamp_fiscal_retention"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role stamps fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  return "better_supabase"."fiscal_stamp"(stamp_fiscal_retention.tenant);
end;
$$;

-- Copies the held rows of a tenant to the archive, stamping them first
-- (service role). purge_organization calls it before it deletes anything, and
-- the purger calls it before the archive export. Returns { table: rows copied }.
create or replace function "better_supabase"."archive_fiscal_rows"(tenant text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role archives fiscal rows' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  perform "better_supabase"."fiscal_stamp"(archive_fiscal_rows.tenant);
  return v_done;
end;
$$;

-- A page of the archived rows of a tenant, after the row id `after` (service
-- role): { rows: [{ id, table, key, data, retainUntil, archivedAt }], after }.
create or replace function "better_supabase"."list_fiscal_archive"(tenant text, table_name text default null, after uuid default null, page_size integer default 1000)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_size integer := greatest(1, least(coalesce(page_size, 1000), 10000));
  v_rows jsonb;
  v_last uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role reads the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'table', p."table_name", 'key', p."row_key", 'data', p."row_data", 'retainUntil', p."retain_until", 'archivedAt', p."archived_at") order by p."id"), '[]'::jsonb), (array_agg(p."id" order by p."id" desc))[1]
  into v_rows, v_last
  from (
    select * from "better_supabase"."fiscal_archive" x
    where x."tenant_id"::text = list_fiscal_archive.tenant
      and (list_fiscal_archive.table_name is null or x."table_name" = list_fiscal_archive.table_name)
      and (list_fiscal_archive.after is null or x."id" > list_fiscal_archive.after)
    order by x."id"
    limit v_size
  ) p;
  return jsonb_build_object('rows', v_rows, 'after', case when jsonb_array_length(v_rows) < v_size then null else v_last end);
end;
$$;

-- Deletes archived rows whose period is over (service role); returns how many.
create or replace function "better_supabase"."purge_fiscal_archive"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  with due as (
    select x."id" from "better_supabase"."fiscal_archive" x
    where x."retain_until" < current_date
    order by x."retain_until"
    limit greatest(1, least(coalesce(max_rows, 1000), 10000))
    for update skip locked
  ), gone as (
    delete from "better_supabase"."fiscal_archive" x using due where x."id" = due."id" returning 1
  )
  select count(*) into v_count from gone;
  return jsonb_build_object('deleted', v_count);
end;
$$;

revoke execute on function "better_supabase"."fiscal_retain_until"(text, date) from public, anon, authenticated;
revoke execute on function "better_supabase"."set_fiscal_retention"(uuid, boolean) from public, anon, authenticated;
revoke execute on function "better_supabase"."get_fiscal_retention"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."fiscal_stamp"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."stamp_fiscal_retention"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."archive_fiscal_rows"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_fiscal_archive"(text, text, uuid, integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."purge_fiscal_archive"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."fiscal_retain_until"(text, date) to service_role;
grant execute on function "better_supabase"."set_fiscal_retention"(uuid, boolean) to service_role;
grant execute on function "better_supabase"."get_fiscal_retention"(uuid) to service_role;
grant execute on function "better_supabase"."fiscal_stamp"(text) to service_role;
grant execute on function "better_supabase"."stamp_fiscal_retention"(text) to service_role;
grant execute on function "better_supabase"."archive_fiscal_rows"(text) to service_role;
grant execute on function "better_supabase"."list_fiscal_archive"(text, text, uuid, integer) to service_role;
grant execute on function "better_supabase"."purge_fiscal_archive"(integer) to service_role;


-- One row per data subject request (GDPR Arts. 15 to 18, 20 and 21). due_at
-- is one month after receipt; extended_at records the single extension of two
-- further months. restricted_at marks a fulfilled restriction request (Art.
-- 18): erasure and purges leave the record alone until lifted_at, which needs
-- subject_notified_at, the time the subject was told (Art. 18(3)).
create table "better_supabase"."data_subject_requests" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_data_subject_requests_kind_check check ("kind" in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection')),
  "requester" text not null constraint bsb_data_subject_requests_requester_check check (length("requester") >= 1 and length("requester") <= 320),
  "subject_type" text,
  "subject_id" text,
  "details" text constraint bsb_data_subject_requests_details_check check ("details" is null or length("details") <= 5000),
  "status" text not null default 'received' constraint bsb_data_subject_requests_status_check check ("status" in ('received', 'verified', 'fulfilled', 'refused')),
  "received_at" timestamptz not null default now(),
  "received_by" uuid,
  "due_at" timestamptz not null,
  "extended_at" timestamptz,
  "extension_reason" text,
  "verified_at" timestamptz,
  "verified_by" uuid,
  "verification_method" text,
  "export_id" uuid,
  "resolution" text,
  "closed_at" timestamptz,
  "closed_by" uuid,
  "restricted_at" timestamptz,
  "lifted_at" timestamptz,
  "lifted_by" uuid,
  "subject_notified_at" timestamptz,
  "lift_reason" text constraint bsb_data_subject_requests_lift_reason_check check ("lift_reason" is null or length("lift_reason") <= 2000),
  constraint bsb_data_subject_requests_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_data_subject_requests_check1 check ("restricted_at" is null or "kind" = 'restriction'),
  constraint bsb_data_subject_requests_check2 check ("lifted_at" is null or ("restricted_at" is not null and "subject_notified_at" is not null and "subject_notified_at" <= "lifted_at"))
);
create index data_subject_requests_tenant_idx on "better_supabase"."data_subject_requests" ("tenant_id");
create index data_subject_requests_open_idx on "better_supabase"."data_subject_requests" ("tenant_id", "due_at") where "closed_at" is null;
create index data_subject_requests_restricted_idx on "better_supabase"."data_subject_requests" ("tenant_id", "subject_type", "subject_id") where "restricted_at" is not null and "lifted_at" is null;
alter table "better_supabase"."data_subject_requests" enable row level security;
revoke all on "better_supabase"."data_subject_requests" from public, anon, authenticated;
grant all on "better_supabase"."data_subject_requests" to service_role;

-- Opens a request: kind is access, erasure, rectification, portability,
-- restriction or objection; requester says who asked (an email address or a
-- name). A request about a record names it with subject_type and subject_id,
-- which an access, portability or restriction request needs to be fulfilled.
-- The due date is one calendar month after receipt (Art. 12(3)).
create or replace function "better_supabase"."open_data_subject_request"(tenant uuid, kind text, requester text, subject_type text default null, subject_id text default null, details text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_data_subject_request.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if open_data_subject_request.kind is null or open_data_subject_request.kind not in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection') then
    raise exception 'kind must be access, erasure, rectification, portability, restriction or objection' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if open_data_subject_request.requester is null or length(trim(open_data_subject_request.requester)) = 0 then
    raise exception 'requester is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if (open_data_subject_request.subject_type is null) <> (open_data_subject_request.subject_id is null) then
    raise exception 'subject_type and subject_id go together' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  insert into "better_supabase"."data_subject_requests" ("tenant_id", "kind", "requester", "subject_type", "subject_id", "details", "received_by", "received_at", "due_at")
  values (open_data_subject_request.tenant, open_data_subject_request.kind, trim(open_data_subject_request.requester), open_data_subject_request.subject_type, open_data_subject_request.subject_id, open_data_subject_request.details, auth.uid(), now(), now() + interval '1 month')
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Records that the requester's identity was checked (Art. 12(6)); method says
-- how, for example "signed in" or "ID document".
-- @bsb-human-only
create or replace function "better_supabase"."verify_data_subject_request"(id uuid, method text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = verify_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if verify_data_subject_request.method is null or length(trim(verify_data_subject_request.method)) = 0 then
    raise exception 'method is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'verified', "verified_at" = now(), "verified_by" = auth.uid(), "verification_method" = trim(verify_data_subject_request.method)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Extends the due date by two further months, once, when the request is
-- complex or there are many of them (Art. 12(3)): three calendar months after
-- receipt. The reason is kept for the requester.
create or replace function "better_supabase"."extend_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = extend_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."extended_at" is not null then
    raise exception 'the due date was already extended once' using errcode = 'PT409', hint = 'DSAR_EXTENDED';
  end if;
  if extend_data_subject_request.reason is null or length(trim(extend_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "due_at" = x."received_at" + interval '3 months', "extended_at" = now(), "extension_reason" = trim(extend_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Fulfils a verified request. Access and portability start the NDJSON export
-- of the named record (request_subject_export) and keep its id; the export job
-- writes the files. Erasure refuses while a legal hold covers every kind of
-- record and otherwise records that the app deleted or anonymized the data;
-- rectification records what changed; restriction marks the named record
-- restricted until lift_data_subject_restriction; objection records whether
-- processing stopped or which compelling grounds override it (Art. 21(1)).
-- resolution is required for all four.
-- @bsb-human-only
create or replace function "better_supabase"."fulfil_data_subject_request"(id uuid, resolution text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
  v_export jsonb;
  v_export_id uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = fulfil_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."kind" in ('access', 'portability') then
    if v_row."subject_type" is null then
      raise exception 'an access or portability request names the record to export' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    v_export := "better_supabase"."request_subject_export"(v_row."subject_type", v_row."subject_id", 'ndjson');
    v_export_id := (v_export ->> 'id')::uuid;
  else
    if fulfil_data_subject_request.resolution is null or length(trim(fulfil_data_subject_request.resolution)) = 0 then
      raise exception 'resolution is required' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    if v_row."kind" = 'erasure' and "better_supabase"."is_held"('data_subject_request', v_row."tenant_id"::text) then
      raise exception 'a legal hold stops the erasure; refuse the request with its reason' using errcode = '55000', hint = 'DSAR_HELD';
    end if;
    if v_row."kind" = 'erasure' and v_row."subject_type" is not null and "better_supabase"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id") then
      raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
    end if;
    if v_row."kind" = 'restriction' and v_row."subject_type" is null then
      raise exception 'a restriction request names the record to restrict' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'fulfilled', "closed_at" = now(), "closed_by" = auth.uid(), "export_id" = v_export_id, "resolution" = nullif(trim(fulfil_data_subject_request.resolution), ''),
    "restricted_at" = case when x."kind" = 'restriction' then now() end
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Refuses a request with its reason (Art. 12(4)): the requester gets it with
-- the right to complain to the supervisory authority.
-- @bsb-human-only
create or replace function "better_supabase"."refuse_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = refuse_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if refuse_data_subject_request.reason is null or length(trim(refuse_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'refused', "closed_at" = now(), "closed_by" = auth.uid(), "resolution" = trim(refuse_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Lifts the restriction a fulfilled restriction request placed (Art. 18(3)).
-- notified_at is when the subject was told that the restriction ends; it must
-- not be in the future, so the subject always hears first. The reason says
-- which ground ended (the accuracy was verified, the objection was decided).
create or replace function "better_supabase"."lift_data_subject_restriction"(id uuid, notified_at timestamptz, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = lift_data_subject_restriction.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'restriction' or v_row."restricted_at" is null then
    raise exception 'only a fulfilled restriction request is lifted' using errcode = 'PT409', hint = 'DSAR_NOT_RESTRICTED';
  end if;
  if v_row."lifted_at" is not null then
    raise exception 'the restriction was already lifted' using errcode = 'PT409', hint = 'DSAR_LIFTED';
  end if;
  if lift_data_subject_restriction.notified_at is null or lift_data_subject_restriction.notified_at > now() then
    raise exception 'tell the subject before the restriction is lifted (Art. 18(3)) and pass when' using errcode = '22023', hint = 'DSAR_NOT_NOTIFIED';
  end if;
  if lift_data_subject_restriction.reason is null or length(trim(lift_data_subject_restriction.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "lifted_at" = now(), "lifted_by" = auth.uid(), "subject_notified_at" = lift_data_subject_restriction.notified_at, "lift_reason" = trim(lift_data_subject_restriction.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Whether the subject has an active restriction of processing in the tenant:
-- a fulfilled restriction request that was not lifted. Erasure and the purges
-- of the data-lifecycle module skip the subject's rows while it holds.
create or replace function "better_supabase"."is_subject_restricted"(tenant text, subject_type text, subject_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."data_subject_requests" x
    where x."tenant_id" = better_supabase.try_column_type(is_subject_restricted.tenant, (null::"better_supabase"."data_subject_requests")."tenant_id")
      and x."subject_type" = is_subject_restricted.subject_type
      and x."subject_id" = is_subject_restricted.subject_id
      and x."restricted_at" is not null
      and x."lifted_at" is null
  )
$$;

-- The organization's requests, the nearest due date first. status filters by
-- status; open_only leaves out fulfilled and refused ones. overdue is true for
-- an open request past its due date.
create or replace function "better_supabase"."list_data_subject_requests"(tenant uuid, status text default null, open_only boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) order by x."due_at", x."id")
    from "better_supabase"."data_subject_requests" x
    where x."tenant_id" = list_data_subject_requests.tenant
      and (list_data_subject_requests.status is null or x."status" = list_data_subject_requests.status)
      and (not list_data_subject_requests.open_only or x."closed_at" is null)
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) from public, anon;
revoke execute on function "better_supabase"."verify_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."extend_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."fulfil_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."refuse_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."lift_data_subject_restriction"(uuid, timestamptz, text) from public, anon;
revoke execute on function "better_supabase"."is_subject_restricted"(text, text, text) from public, anon, authenticated;
-- The organization's data subject requests as a keyset page, the nearest due date first (ADR 1077). filters is { status, kind (each a value or a list), open (true leaves out fulfilled and refused ones), overdue (true keeps the open ones past their due date), search (subject id and requester), sort (dueAt, receivedAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_data_subject_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_data_subject_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'kind' then (x."kind"::text)::text end) as v
      from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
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
      select 1 from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueAt', 'receivedAt') then
    raise exception 'sort is one of dueAt, receivedAt' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."received_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at" <= (v_after ->> 0)::timestamptz and ((x."received_at" < (v_after ->> 0)::timestamptz) or (x."received_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."received_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_data_subject_requests"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_data_subject_requests"(uuid, jsonb) to authenticated, service_role;

-- One data subject request, or a not-found error. Needs the export permission.
create or replace function "better_supabase"."get_data_subject_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."data_subject_requests"%rowtype;
begin
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = get_data_subject_request.request_id;
  if not found then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  return to_jsonb(v_row) || jsonb_build_object('overdue', v_row."closed_at" is null and v_row."due_at" < now());
end;
$$;
revoke execute on function "better_supabase"."get_data_subject_request"(uuid) from public, anon;
grant execute on function "better_supabase"."get_data_subject_request"(uuid) to authenticated, service_role;

revoke execute on function "better_supabase"."list_data_subject_requests"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) to authenticated, service_role;
grant execute on function "better_supabase"."verify_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."extend_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."fulfil_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."refuse_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."lift_data_subject_restriction"(uuid, timestamptz, text) to authenticated, service_role;
grant execute on function "better_supabase"."is_subject_restricted"(text, text, text) to service_role;
grant execute on function "better_supabase"."list_data_subject_requests"(uuid, text, boolean) to authenticated, service_role;

-- Erases the data of the request's person across the modules' tables that
-- declare a lifecycle erase mode (ADR 0903). delete removes the rows, anonymize
-- sets the personal columns to null and keeps the row, keep leaves it. A table
-- under an active legal hold is untouched and listed under held. The request
-- must be a verified, open erasure of a record whose processing is not
-- restricted (Art. 18); fulfil_data_subject_request closes it.
create or replace function "better_supabase"."erase_data_subject"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
  v_count bigint;
  v_removed jsonb := '{}'::jsonb;
  v_blanked jsonb := '{}'::jsonb;
  v_kept jsonb := '{}'::jsonb;
  v_held jsonb := '{}'::jsonb;
begin
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = erase_data_subject.request_id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'erasure' then
    raise exception 'only an erasure request is executed' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = 'PT409', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."subject_type" is null then
    raise exception 'an erasure request names the record to erase' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if "better_supabase"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id") then
    raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
  end if;

  if "better_supabase"."is_held"('audit', v_row."tenant_id"::text) then
    select count(*) into v_count from "better_supabase"."data_subject_requests" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('better_supabase.data_subject_requests', v_count);
  else
    select count(*) into v_count from "better_supabase"."data_subject_requests" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
      v_kept := v_kept || jsonb_build_object('better_supabase.data_subject_requests', v_count);
  end if;
  return jsonb_build_object('removed', v_removed, 'blanked', v_blanked, 'kept', v_kept, 'held', v_held);
end;
$$;

revoke execute on function "better_supabase"."erase_data_subject"(uuid) from public, anon;
grant execute on function "better_supabase"."erase_data_subject"(uuid) to authenticated, service_role;



-- The tables a restore may write, from the same list an export reads. Each
-- entry: name, tenantColumn, columns (writable and not omitted from exports),
-- keyColumns (the primary key without the tenant column) and references (the
-- listed tables its foreign keys point at).
create or replace function "better_supabase"."data_restore_tables"()
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  return (
  with listed as (
    select t.name, t.tbl, t.col, t.omit, to_regclass(t.tbl) as oid
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = 'organization' and t.exported and to_regclass(t.tbl) is not null
      and t.name not in (
        select b.value ->> 'name'
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') b
        where b.value ->> 'restore' = 'false'
      )
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', l.name,
    'tenantColumn', l.col,
    'columns', (
      select coalesce(jsonb_agg(a.attname order by a.attnum), '[]'::jsonb)
      from pg_catalog.pg_attribute a
      where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped
        and a.attgenerated = '' and a.attidentity <> 'a'
        and a.attname <> all (coalesce(l.omit, '{}'))
    ),
    'keyColumns', (
      select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
      join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
      where c.conrelid = l.oid and c.contype = 'p' and a.attname <> l.col
    ),
    'references', (
      select coalesce(jsonb_agg(distinct o.name), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      join listed o on o.oid = c.confrelid
      where c.conrelid = l.oid and c.contype = 'f' and c.confrelid <> c.conrelid
    )
  ) order by l.name), '[]'::jsonb)
  from listed l
  );
end
$$;
revoke execute on function "better_supabase"."data_restore_tables"() from public, anon, authenticated;
grant execute on function "better_supabase"."data_restore_tables"() to service_role;

-- The write function of the data_lifecycle_row import target: item.data is
-- { table, row }. The row goes into the importing organization (its tenant
-- column is replaced) and updates the row with the same primary key, unless
-- that row belongs to another organization.
create or replace function "better_supabase"."restore_data_row"(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text := item #>> '{data,table}';
  v_row jsonb := item #> '{data,row}';
  v_tenant text := item ->> 'tenant';
  v_table jsonb;
  v_tbl text;
  v_tenant_col text;
  v_columns text[];
  v_keys text[];
  v_given text[];
  v_cols text[];
  v_pk text[];
  v_sets text[];
  v_sql text;
  v_count bigint;
  v_creator uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role restores data' using errcode = '42501', hint = 'DATA_RESTORE_FORBIDDEN';
  end if;
  if v_name is null or jsonb_typeof(v_row) is distinct from 'object' then
    raise exception 'an item needs data.table and a data.row object' using errcode = '22023', hint = 'DATA_RESTORE_ROW_INVALID';
  end if;
  select x.value into v_table
  from jsonb_array_elements("better_supabase"."data_restore_tables"()) x
  where x.value ->> 'name' = v_name;
  if v_table is null then
    raise exception 'The restore has no table %', v_name using errcode = '22023', hint = 'DATA_RESTORE_TABLE';
  end if;
  select t.tbl into v_tbl from "better_supabase"."data_lifecycle_tables"() t
  where t.subject = 'organization' and t.name = v_name and t.exported;
  v_tenant_col := v_table ->> 'tenantColumn';
  select coalesce(array_agg(c.value), '{}') into v_columns from jsonb_array_elements_text(v_table -> 'columns') c;
  select coalesce(array_agg(c.value), '{}') into v_keys from jsonb_array_elements_text(v_table -> 'keyColumns') c;
  select coalesce(array_agg(k.key), '{}') into v_given from jsonb_object_keys(v_row) k(key);
  if exists (select 1 from unnest(v_given) g where g <> all (v_columns)) then
    raise exception 'The table % has no column %', v_name, (select g from unnest(v_given) g where g <> all (v_columns) limit 1) using errcode = '22023', hint = 'DATA_RESTORE_COLUMN';
  end if;

  select array_agg(distinct c) into v_cols from unnest(v_given || array[v_tenant_col]) c;
  v_row := v_row || pg_catalog.jsonb_build_object(v_tenant_col, v_tenant);
  v_pk := v_keys || case when v_tenant_col = any (
    select a.attname from pg_catalog.pg_constraint c
    cross join lateral unnest(c.conkey) k(attnum)
    join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
    where c.conrelid = to_regclass(v_tbl) and c.contype = 'p'
  ) then array[v_tenant_col] else '{}'::text[] end;

  v_sql := pg_catalog.format(
    'insert into %s as t (%s) select %s from jsonb_populate_record(null::%s, $1) r',
    v_tbl,
    (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_cols) c),
    (select string_agg(pg_catalog.format('r.%I', c), ', ') from unnest(v_cols) c),
    v_tbl
  );
  if cardinality(v_pk) > 0 then
    select array_agg(pg_catalog.format('%I = excluded.%I', c, c)) into v_sets
    from unnest(v_cols) c where c <> all (v_pk);
    v_sql := v_sql || pg_catalog.format(
      ' on conflict ' || '(%s) do update set %s where t.%I::text = excluded.%I::text',
      (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_pk) c),
      coalesce(array_to_string(v_sets, ', '), pg_catalog.format('%I = excluded.%I', v_pk[1], v_pk[1])),
      v_tenant_col, v_tenant_col
    );
  end if;
  execute v_sql using v_row;
  get diagnostics v_count = row_count;
  if v_count = 0 then
    raise exception 'The row of % belongs to another organization', v_name using errcode = '23505', hint = 'DATA_RESTORE_ROW_CONFLICT';
  end if;
  return pg_catalog.jsonb_build_object('subjectId', item ->> 'key', 'subjectType', 'data_lifecycle_row');
end;
$$;
revoke execute on function "better_supabase"."restore_data_row"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."restore_data_row"(uuid, jsonb, text) to service_role;



-- Every installed block's manifest (block_manifest_<block>), the blocks others
-- reference first. A block adds or drops its own function, so this one never
-- changes with the installed blocks.
create or replace function better_supabase.block_manifests()
returns table (block text, manifest jsonb)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_fn record;
  v_manifest jsonb;
  v_manifests jsonb[] := '{}';
begin
  for v_fn in
    select p.proname as name, p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure('better_supabase.block_manifests()')) as own
    from pg_catalog.pg_proc p
    where p.pronamespace = 'better_supabase'::regnamespace
      and p.proname like 'block\_manifest\_%'
      and p.pronargs = 0
  loop
    -- Leaving one out would leave its tables out of an export or the purge.
    if not v_fn.own then
      raise exception 'better_supabase.% has another owner than block_manifests', v_fn.name
        using errcode = '42501', hint = 'LIFECYCLE_MANIFEST_OWNER';
    end if;
    execute pg_catalog.format('select better_supabase.%I()', v_fn.name) into v_manifest;
    -- An array grows in place; one jsonb document is copied on every append.
    v_manifests := v_manifests || v_manifest;
  end loop;
  return query
    select s.value ->> 'block', s.value
    from unnest(v_manifests) as s(value)
    order by (s.value ->> 'level')::integer, s.value ->> 'block';
end;
$$;
revoke execute on function better_supabase.block_manifests() from public, anon, authenticated;
grant execute on function better_supabase.block_manifests() to service_role;

-- What an export reads and the purge clears: subject, display name,
-- quoted table, column and whether the purge deletes it.

create or replace function "better_supabase"."data_lifecycle_tables"()
returns table (subject text, name text, tbl text, col text, purge boolean, omit text[], exported boolean)
language sql
stable
set search_path = ''
as $$
  select m.* from (
    select k.subject, t.value ->> 'name', t.value ->> 'table', t.value ->> k.key,
      coalesce((t.value ->> 'purge')::boolean, true),
      array(select jsonb_array_elements_text(t.value -> 'omit')),
      coalesce((t.value ->> 'export')::boolean, true)
    from (values (1, 'user', 'user'), (2, 'organization', 'tenant')) as k(n, subject, key)
    cross join better_supabase.block_manifests() with ordinality as s(block, manifest, n)
    cross join lateral jsonb_array_elements(s.manifest -> 'tables') with ordinality as t(value, n)
    where t.value ? k.key
    order by k.n, s.n, t.n
  ) as m(subject, name, tbl, col, purge, omit, exported)
$$;

-- The credential_ref columns of module tables: display name, quoted table,
-- column and the user column a ref is revoked for (null for the app).

create or replace function "better_supabase"."data_lifecycle_credentials"()
returns table (name text, tbl text, col text, user_col text)
language sql
stable
set search_path = ''
as $$
  select t.value ->> 'name', t.value ->> 'table', c.value ->> 'column', c.value ->> 'user'
  from better_supabase.block_manifests() s,
    jsonb_array_elements(s.manifest -> 'tables') t,
    jsonb_array_elements(t.value -> 'credentials') c
$$;

-- The credential_refs in the rows a due purge deletes (service role), for
-- the purger to revoke through its CredentialProvider first. in_tenant is
-- false for a ref that doesn't carry the organization; those stay unrevoked.
create or replace function "better_supabase"."organization_credential_refs"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_entry record;
  v_type text;
  v_refs jsonb;
  v_all jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."organization_deletions" x
    where x."tenant_id" = organization_credential_refs.tenant and x."cancelled_at" is null
      and x."purged_at" is null and x."purge_at" <= now()
  ) then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = organization_credential_refs.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  for v_entry in
    select c.name, c.tbl, c.col, c.user_col, t.col as tenant_col
    from "better_supabase"."data_lifecycle_credentials"() c
    join "better_supabase"."data_lifecycle_tables"() t on t.subject = 'organization' and t.name = c.name and t.purge
    -- A text column (payment_accounts) holds the name of a credential, not a ref.
    join pg_catalog.pg_attribute r on r.attrelid = to_regclass(c.tbl) and r.attname = c.col
      and r.atttypid = 'pg_catalog.jsonb'::regtype and not r.attisdropped
    order by c.name, c.col
  loop
    select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
    from pg_catalog.pg_attribute a
    where a.attrelid = to_regclass(v_entry.tbl) and a.attname = v_entry.tenant_col and not a.attisdropped;
    execute format(
      'select coalesce(jsonb_agg(jsonb_build_object(''table'', $2, ''column'', $3, ''ref'', r.ref, ''user_id'', r.user_id, ''in_tenant'', not (jsonb_typeof(r.ref -> ''tenant'') is distinct from ''string'' or (r.ref ->> ''tenant'') is distinct from ($1)::text))), ''[]''::jsonb)
       from (select t.%I as ref, %s as user_id from %s t where t.%I = $1::%s) r
       where jsonb_typeof(r.ref) = ''object''',
      v_entry.col,
      case when v_entry.user_col is null then 'null::text' else format('t.%I::text', v_entry.user_col) end,
      v_entry.tbl, v_entry.tenant_col, v_type
    ) into v_refs
    using organization_credential_refs.tenant::text, v_entry.name, v_entry.col;
    v_all := v_all || v_refs;
  end loop;
  return v_all;
end;
$$;
revoke execute on function "better_supabase"."data_lifecycle_credentials"() from public, anon, authenticated;
revoke execute on function "better_supabase"."organization_credential_refs"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_lifecycle_credentials"() to service_role;
grant execute on function "better_supabase"."organization_credential_refs"(uuid) to service_role;

create or replace function "better_supabase"."data_export_object_allowed"(path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  -- Files sit under <export id>/, so the primary key finds the one export.
  select exists (
    select 1 from "better_supabase"."data_exports" x
    where x."id" = case when split_part(path, '/', 1) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then split_part(path, '/', 1)::uuid end
      and x."bucket" = 'data-exports'
      and x."status" = 'ready'
      and (x."expires_at" is null or x."expires_at" > now())
      and path = any (x."files")
      and (x."requested_by" = auth.uid() or (x."tenant_id" is not null and coalesce(better_supabase.can('tenant', x."tenant_id", 'data_lifecycle.export'), false)))
  )
$$;
revoke execute on function "better_supabase"."data_export_object_allowed"(text) from public, anon;
grant execute on function "better_supabase"."data_export_object_allowed"(text) to authenticated, service_role;

create policy bsb_data_exports_select on storage.objects
  for select to authenticated
  using (bucket_id = 'data-exports' and "better_supabase"."data_export_object_allowed"(name));

-- The caller's own data (subject 'user') or a tenant's (needs the export
-- permission). An open export for the same subject is returned instead
-- of a second one.
create or replace function "better_supabase"."request_data_export"(subject text default 'user', tenant uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_data_export.subject = 'organization' then
    if request_data_export.tenant is null or not coalesce(better_supabase.can('tenant', request_data_export.tenant, 'data_lifecycle.export'), false) then
      raise exception 'You may not export this organization''s data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
    end if;
    select * into v_row from "better_supabase"."data_exports" x where x."tenant_id" = request_data_export.tenant and x."subject" = 'organization' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "better_supabase"."data_exports" ("subject", "tenant_id") values ('organization', request_data_export.tenant) returning * into v_row;
      null;
    end if;
  elsif request_data_export.subject = 'user' then
    select * into v_row from "better_supabase"."data_exports" x where x."user_id" = auth.uid() and x."subject" = 'user' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "better_supabase"."data_exports" ("subject", "user_id") values ('user', auth.uid()) returning * into v_row;
      null;
    end if;
  else
    raise exception 'subject must be user or organization' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- A record export's rows, from request_subject_export until the export job
-- writes them: parts maps each file name to its rows.
create table "better_supabase"."data_export_contents" (
  "export_id" uuid primary key references "better_supabase"."data_exports" ("id") on delete cascade,
  "parts" jsonb not null default '{}'::jsonb
);
alter table "better_supabase"."data_export_contents" enable row level security;
revoke all on "better_supabase"."data_export_contents" from public, anon, authenticated;
grant all on "better_supabase"."data_export_contents" to service_role;

-- One record's data (subject 'record'): its own row, decrypted through its
-- table's reveal function as the caller, and every installed module's rows
-- attached to it. A record type with an export action needs it; any other
-- needs the export permission in the record's tenant or the record's manage
-- action, and the record's read action when the type has one. Columns the
-- exports leave out and credential columns stay out of the record's row. An
-- open export of the record by the caller is returned instead of a second one.
create or replace function "better_supabase"."request_subject_export"(subject_type text, subject_id text, format text default 'ndjson')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
  v_tenant uuid;
  v_record jsonb;
  v_name text;
  v_reveal text;
  v_reveal_schema text;
  v_proc text;
  v_arg text;
  v_sealed text[];
  v_plain jsonb;
  v_entry record;
  v_rows jsonb;
  v_parts jsonb := '{}'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_subject_export.format is null or request_subject_export.format not in ('ndjson', 'csv') then
    raise exception 'format must be ndjson or csv' using errcode = '22023', hint = 'DATA_EXPORT_FORMAT';
  end if;
  raise exception 'No record type can be exported' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  if v_record is null or not ((v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'data_lifecycle.export'), false))) then
    raise exception 'You may not export this record' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x
  where x."subject" = 'record' and x."subject_type" = request_subject_export.subject_type
    and x."subject_id" = request_subject_export.subject_id and x."requested_by" = auth.uid()
    and x."status" in ('pending', 'running');
  if v_row."id" is not null then
    return to_jsonb(v_row);
  end if;
  -- Only the owner's reveal function, so one another role created never runs
  -- with this function's rights.
  select pg_catalog.format('%I.%I', n.nspname, p.proname), pg_catalog.format_type(p.proargtypes[0], null),
    array(select a.name from unnest(p.proargnames, p.proargmodes::text[]) with ordinality a(name, mode, n)
      where a.mode = 't' order by a.n offset 1)
  into v_proc, v_arg, v_sealed
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = v_reveal_schema and p.proname = v_reveal and p.pronargs = 1
    and p.proowner = (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user)
  limit 1;
  -- The stored ciphertext never leaves: a caller the reveal returns no row
  -- for gets the record without its encrypted columns.
  if v_proc is not null then
    execute format('select to_jsonb(r.*) from %s(array[$1]::%s) r', v_proc, v_arg) into v_plain
    using request_subject_export.subject_id;
    v_record := (v_record - coalesce(v_sealed, '{}'::text[])) || coalesce(v_plain, '{}'::jsonb);
  end if;
  v_record := v_record
    - array(select o from "better_supabase"."data_lifecycle_tables"() t, unnest(t.omit) o where t.name = v_name)
    - array(select jsonb_array_elements_text(t.value -> 'omit')
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
        where t.value ->> 'name' = v_name)
    - array(select k from jsonb_object_keys(v_record) k where k ~* 'token|secret|_hash|password|api_key|license_key');
  v_parts := jsonb_build_object(v_name, jsonb_build_array(v_record));
  for v_entry in
    select t.value ->> 'name' as name, t.value ->> 'table' as tbl, t.value -> 'record' as rec,
      array(select jsonb_array_elements_text(t.value -> 'omit')) as omit
    from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
    where t.value ? 'record' and to_regclass(t.value ->> 'table') is not null
  loop
    execute pg_catalog.format(
      'select coalesce(jsonb_agg((to_jsonb(t.*) - $1) order by t.ctid), ''[]''::jsonb) from %s t where t.%I::text = $2 and t.%I::text = $3%s',
      v_entry.tbl, v_entry.rec ->> 'type', v_entry.rec ->> 'id',
      case when v_entry.rec ? 'tenant' then pg_catalog.format(' and ($4 is null or t.%I::text = $4)', v_entry.rec ->> 'tenant') else '' end
    ) into v_rows
    using v_entry.omit, request_subject_export.subject_type, request_subject_export.subject_id, v_tenant::text;
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object(v_entry.name, v_rows);
    end if;
  end loop;
  insert into "better_supabase"."data_exports" ("subject", "tenant_id", "subject_type", "subject_id", "format")
  values ('record', v_tenant, request_subject_export.subject_type, request_subject_export.subject_id, request_subject_export.format)
  returning * into v_row;
  insert into "better_supabase"."data_export_contents" ("export_id", "parts") values (v_row."id", v_parts);
  null;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."request_subject_export"(text, text, text) from public, anon;
grant execute on function "better_supabase"."request_subject_export"(text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_data_exports"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."requested_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."data_exports" x
  where case when list_data_exports.tenant is null
    then (x."subject" = 'user' and x."user_id" = auth.uid()) or (x."subject" = 'record' and x."tenant_id" is null and x."requested_by" = auth.uid())
    else x."tenant_id" = list_data_exports.tenant
  end
$$;

create or replace function "better_supabase"."get_data_export"(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x.*) from "better_supabase"."data_exports" x where x."id" = get_data_export.id
$$;

-- Starts a pending (or failed) export and returns it with the tables to
-- read (service role).
create or replace function "better_supabase"."claim_data_export"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'running', "error" = null
  where x."id" = claim_data_export.id and x."status" in ('pending', 'failed')
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  return to_jsonb(v_row) || jsonb_build_object('tables', case when v_row."subject"::text = 'record' then (select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb)
      from "better_supabase"."data_export_contents" c, jsonb_object_keys(c."parts") k(key)
      where c."export_id" = v_row."id") else (
    select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb)
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
  ) end);
end;
$$;

-- A page of the subject's rows in one table, after the ctid `after`
-- (service role): { rows, after }, with after null on the last page.
create or replace function "better_supabase"."data_export_rows"(id uuid, table_name text, after text default null, page_size integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
  v_table record;
  v_type text;
  v_rows jsonb;
  v_after text;
  v_offset integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_rows.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  if v_row."subject"::text = 'record' then
    select c."parts" -> data_export_rows.table_name into v_rows
    from "better_supabase"."data_export_contents" c where c."export_id" = v_row."id";
    if v_rows is null or jsonb_typeof(v_rows) <> 'array' then
      raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
    end if;
    v_offset := coalesce(nullif(data_export_rows.after, '')::integer, 0);
    return jsonb_build_object(
      'rows', (select coalesce(jsonb_agg(r.value order by r.n), '[]'::jsonb)
        from jsonb_array_elements(v_rows) with ordinality r(value, n)
        where r.n > v_offset and r.n <= v_offset + greatest(1, least(data_export_rows.page_size, 10000))),
      'after', case when v_offset + greatest(1, least(data_export_rows.page_size, 10000)) < jsonb_array_length(v_rows) then (v_offset + greatest(1, least(data_export_rows.page_size, 10000)))::text end
    );
  end if;
  select * into v_table from "better_supabase"."data_lifecycle_tables"() t
  where t.subject = v_row."subject" and t.name = data_export_rows.table_name and t.exported;
  if v_table.tbl is null or to_regclass(v_table.tbl) is null then
    raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
  end if;
  select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
  from pg_catalog.pg_attribute a
  where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
  execute format(
    'select coalesce(jsonb_agg((to_jsonb(p.*) - ''_ctid'') - $4::text[] order by p._ctid), ''[]''::jsonb), max(p._ctid)::text, count(*)
     from (select t.ctid as _ctid, t.* from %s t where t.%I = $1::%s and ($2::tid is null or t.ctid > $2::tid) order by t.ctid limit $3) p',
    v_table.tbl, v_table.col, v_type
  ) into v_rows, v_after
  using case when v_row."subject" = 'user' then v_row."user_id"::text else v_row."tenant_id"::text end,
    data_export_rows.after, greatest(1, least(data_export_rows.page_size, 10000)), coalesce(v_table.omit, '{}');
  return jsonb_build_object(
    'rows', v_rows,
    'after', case when jsonb_array_length(v_rows) < greatest(1, least(data_export_rows.page_size, 10000)) then null else v_after end
  );
end;
$$;


-- The columns of a running export's tables (service role). Each entry: name,
-- columns (name, type, nullable and the labels of an enum, without the omitted
-- ones), keyColumns (the primary key) and references (its foreign keys to other
-- exported tables). A record export has no tables of its own, so its list is
-- empty.
create or replace function "better_supabase"."data_export_columns"(id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_columns.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  return (
    with listed as (
      select t.name, coalesce(t.omit, '{}') as omit, to_regclass(t.tbl) as oid
      from "better_supabase"."data_lifecycle_tables"() t
      where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'name', l.name,
      'columns', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'name', a.attname,
          'type', pg_catalog.format_type(b.oid, null),
          'nullable', not (a.attnotnull or t.typnotnull),
          'values', (
            select jsonb_agg(v.enumlabel order by v.enumsortorder)
            from pg_catalog.pg_enum v where v.enumtypid in (b.oid, b.typelem)
          )
        ) order by a.attnum), '[]'::jsonb)
        from pg_catalog.pg_attribute a
        join pg_catalog.pg_type t on t.oid = a.atttypid
        join pg_catalog.pg_type b on b.oid = case when t.typtype = 'd' then t.typbasetype else t.oid end
        where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped and a.attname <> all (l.omit)
      ),
      'keyColumns', (
        select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
        join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
        where c.conrelid = l.oid and c.contype = 'p'
      ),
      'references', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'table', o.name,
          'columns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.conkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
          ),
          'targetColumns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.confkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.confrelid and a.attnum = k.attnum
          )
        ) order by c.conname), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        join listed o on o.oid = c.confrelid
        where c.conrelid = l.oid and c.contype = 'f' and c.conparentid = 0
      )
    ) order by l.name), '[]'::jsonb)
    from listed l
  );
end;
$$;
revoke execute on function "better_supabase"."data_export_columns"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_export_columns"(uuid) to service_role;

create or replace function "better_supabase"."complete_data_export"(id uuid, files text[])
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'ready', "files" = complete_data_export.files,
    "completed_at" = now(), "expires_at" = now() + '7 days'::interval
  where x."id" = complete_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  delete from "better_supabase"."data_export_contents" c where c."export_id" = v_row."id";
  null;
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."fail_data_export"(id uuid, error text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'failed', "error" = fail_data_export.error, "completed_at" = now()
  where x."id" = fail_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Schedules the purge after the grace period and disables the tenant.
-- Needs the delete permission; requesting again moves the purge date.
create or replace function "better_supabase"."request_organization_deletion"(tenant uuid, grace interval default '30 days'::interval)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
  v_disabled boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', request_organization_deletion.tenant, 'organization.delete'), false) then
    raise exception 'You may not delete this organization' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if request_organization_deletion.grace < interval '0' then
    raise exception 'grace must not be negative' using errcode = '22023', hint = 'ORGANIZATION_DELETION_GRACE';
  end if;
  if exists (select 1 from "better_supabase"."organization_deletions" x where x."tenant_id" = request_organization_deletion.tenant and x."purged_at" is not null) then
    raise exception 'The organization was already purged' using errcode = 'P0002', hint = 'ORGANIZATION_PURGED';
  end if;
  v_disabled := false;
  insert into "better_supabase"."organization_deletions" as x ("tenant_id", "requested_by", "purge_at", "previously_disabled")
  values (request_organization_deletion.tenant, auth.uid(), now() + request_organization_deletion.grace, coalesce(v_disabled, false))
  on conflict ("tenant_id") do update set
    "requested_by" = excluded."requested_by",
    "requested_at" = now(),
    "purge_at" = excluded."purge_at",
    "previously_disabled" = case when x."cancelled_at" is null then x."previously_disabled" else excluded."previously_disabled" end,
    "cancelled_at" = null
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- The requester, a member holding the cancelDelete permission or the service
-- role cancels a pending purge. The tenant is disabled meanwhile, so this
-- asks member_can_while_deleting, which skips the disabled-tenant check.
create or replace function "better_supabase"."cancel_organization_deletion"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."tenant_id" = cancel_organization_deletion.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."requested_by" = auth.uid(), false) or coalesce(better_supabase.member_can_while_deleting(auth.uid(), cancel_organization_deletion.tenant, 'organization.delete'), false)) then
    raise exception 'You may not cancel this deletion' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  update "better_supabase"."organization_deletions" x set "cancelled_at" = now()
  where x."tenant_id" = v_row."tenant_id"
  returning * into v_row;
  
  null;
  return to_jsonb(v_row);
end;
$$;

-- The pending deletion, for the organization's members.
create or replace function "better_supabase"."organization_deletion"(tenant uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select to_jsonb(x.*) from "better_supabase"."organization_deletions" x
  where x."tenant_id" = organization_deletion.tenant
    and x."cancelled_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = organization_deletion.tenant and mm."user_id" = auth.uid()))
$$;

-- The pending deletions of several organizations in one call, for their
-- members. A list page reads every organization the caller belongs to without
-- one round trip per organization. At most 1000 organizations per call. It runs
-- as the caller and asks organization_deletion for each one, which keeps that
-- function's membership check.
create or replace function "better_supabase"."organization_deletions_of"(tenants uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.deletion), '[]'::jsonb)
  from unnest(organization_deletions_of.tenants[1:1000]) as t(tenant)
  cross join lateral (select "better_supabase"."organization_deletion"(t.tenant) as deletion) x
  where x.deletion is not null
$$;

create or replace function "better_supabase"."due_organization_deletions"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."purge_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."organization_deletions" y
    where y."purge_at" <= now() and y."cancelled_at" is null and y."purged_at" is null
    order by y."purge_at"
    limit greatest(1, least(due_organization_deletions.max_rows, 1000))
  ) x
$$;

-- Deletes a due organization's rows (service role): the app's
-- on_organization_purge(tenant) hook first, then each purged table, then
-- the organization. Returns { organizationId, deleted: { table: rows } }.
create or replace function "better_supabase"."purge_organization"(tenant uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
  v_table record;
  v_type text;
  v_count bigint;
  v_deleted jsonb := '{}'::jsonb;
  v_pending text[];
  v_tables jsonb;
  v_left text[];
  v_name text;
  v_pass integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."tenant_id" = purge_organization.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null or v_row."purge_at" > now() then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = purge_organization.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  -- Held fiscal rows move to the archive before anything is deleted.
  perform "better_supabase"."archive_fiscal_rows"(purge_organization.tenant::text);
  declare
    v_hook regprocedure := to_regprocedure('"public"."on_organization_purge"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using purge_organization.tenant;
    end if;
  end;
  -- Tables go in reverse order; a table whose rows another table still
  -- references (a restricting foreign key) waits for a later pass.
  select coalesce(array_agg(t.name order by t.n desc), '{}'),
    coalesce(jsonb_object_agg(t.name, jsonb_build_object('tbl', t.tbl, 'col', t.col) order by t.n desc), '{}'::jsonb)
  into v_pending, v_tables
  from "better_supabase"."data_lifecycle_tables"() with ordinality as t(subject, name, tbl, col, purge, omit, exported, n)
  where t.subject = 'organization' and t.purge and to_regclass(t.tbl) is not null
      and to_regclass(t.tbl) <> to_regclass('"better_supabase"."organization_deletions"');
  perform set_config('better_supabase.purge_tenant', purge_organization.tenant::text, true);
  for v_pass in 1..10 loop
    exit when cardinality(v_pending) = 0;
    v_left := '{}';
    foreach v_name in array v_pending loop
      select x.tbl, x.col into v_table from jsonb_to_record(v_tables -> v_name) as x(tbl text, col text);
      select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
      begin
        execute format('delete from %s t where t.%I = $1::%s', v_table.tbl, v_table.col, v_type)
          using purge_organization.tenant::text;
        get diagnostics v_count = row_count;
        v_deleted := v_deleted || jsonb_build_object(v_name, coalesce((v_deleted ->> v_name)::bigint, 0) + v_count);
      exception when foreign_key_violation or restrict_violation or check_violation then
        -- Another table's rows still point here (or a set null action breaks
        -- a check on them): try again after the other tables.
        v_left := v_left || v_name;
      end;
    end loop;
    if v_left = v_pending then
      raise exception 'Rows in % still have references the purge does not delete', array_to_string(v_left, ', ')
        using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
    end if;
    v_pending := v_left;
  end loop;
  perform set_config('better_supabase.purge_tenant', '', true);
  update "better_supabase"."organization_deletions" x set "purged_at" = now() where x."tenant_id" = v_row."tenant_id" returning * into v_row;
  
  null;
  return jsonb_build_object('organizationId', v_row."tenant_id"::text, 'deleted', v_deleted);
end;
$$;

-- Exports past expires_at, oldest first, with their files, for the purger to
-- remove from Storage before forget_data_exports drops the rows.
create or replace function "better_supabase"."expired_data_exports"(max_rows integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'bucket', x."bucket", 'files', to_jsonb(x."files")) order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."data_exports" y
    where y."expires_at" < now()
    order by y."expires_at"
    limit greatest(1, least(coalesce(max_rows, 100), 1000))
  ) x
$$;

-- Deletes the export rows (their files are already gone); returns how many.
create or replace function "better_supabase"."forget_data_exports"(ids uuid[])
returns integer
language sql
security definer
set search_path = ''
as $$
  with removed as (
    delete from "better_supabase"."data_exports" x where x."id" = any (forget_data_exports.ids) and x."expires_at" < now() returning 1
  )
  select count(*)::integer from removed
$$;

revoke execute on function "better_supabase"."expired_data_exports"(integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."forget_data_exports"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."expired_data_exports"(integer) to service_role;

-- Anonymizes the rows blocks.data-lifecycle.options.anonymize names once
-- their time is up (service role): at most max_rows per rule, each row once,
-- marked with the time. Returns { table: rows }.
create or replace function "better_supabase"."anonymize_due"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role anonymizes rows' using errcode = '42501', hint = 'DATA_ANONYMIZE_FORBIDDEN';
  end if;
  return v_done;
end;
$$;
revoke execute on function "better_supabase"."anonymize_due"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."anonymize_due"(integer) to service_role;

grant execute on function "better_supabase"."forget_data_exports"(uuid[]) to service_role;
revoke execute on function "better_supabase"."data_lifecycle_tables"() from public, anon, authenticated;
revoke execute on function "better_supabase"."request_data_export"(text, uuid) from public, anon;
revoke execute on function "better_supabase"."list_data_exports"(uuid) from public, anon;
revoke execute on function "better_supabase"."get_data_export"(uuid) from public, anon;
revoke execute on function "better_supabase"."claim_data_export"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."data_export_rows"(uuid, text, text, integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."complete_data_export"(uuid, text[]) from public, anon, authenticated;
revoke execute on function "better_supabase"."fail_data_export"(uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."request_organization_deletion"(uuid, interval) from public, anon;
revoke execute on function "better_supabase"."cancel_organization_deletion"(uuid) from public, anon;
revoke execute on function "better_supabase"."organization_deletion"(uuid) from public, anon;
revoke execute on function "better_supabase"."organization_deletions_of"(uuid[]) from public, anon;
revoke execute on function "better_supabase"."due_organization_deletions"(integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."purge_organization"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_lifecycle_tables"() to service_role;
grant execute on function "better_supabase"."request_data_export"(text, uuid) to authenticated, service_role;
grant execute on function "better_supabase"."list_data_exports"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."get_data_export"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."claim_data_export"(uuid) to service_role;
grant execute on function "better_supabase"."data_export_rows"(uuid, text, text, integer) to service_role;
grant execute on function "better_supabase"."complete_data_export"(uuid, text[]) to service_role;
grant execute on function "better_supabase"."fail_data_export"(uuid, text) to service_role;
grant execute on function "better_supabase"."request_organization_deletion"(uuid, interval) to authenticated, service_role;
grant execute on function "better_supabase"."cancel_organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."organization_deletions_of"(uuid[]) to authenticated, service_role;
grant execute on function "better_supabase"."due_organization_deletions"(integer) to service_role;
grant execute on function "better_supabase"."purge_organization"(uuid) to service_role;

-- Evidence of retention bound to a record type: one row per record a rule of
-- blocks.data-lifecycle.options.recordRetention anonymized or deleted, with
-- the reference date, the period it kept the record for and what changed.
-- A record with a row here is never processed again for the same kind.
create table "better_supabase"."retention_log" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_retention_log_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "subject_type" text not null,
  "subject_id" text not null,
  "action" text not null constraint bsb_retention_log_action_check check ("action" in ('anonymized', 'deleted')),
  "reference_at" timestamptz not null,
  "keep" interval not null,
  "details" jsonb not null default '{}'::jsonb,
  "applied_at" timestamptz not null default now()
);
create unique index retention_log_subject_idx on "better_supabase"."retention_log" ("tenant_id", "subject_type", "subject_id", "kind");
alter table "better_supabase"."retention_log" enable row level security;
revoke all on "better_supabase"."retention_log" from public, anon, authenticated;
grant all on "better_supabase"."retention_log" to service_role;

-- Applies blocks.data-lifecycle.options.recordRetention (service role): per
-- rule, at most batch records whose reference date is older than the tenant's
-- retention policy for the rule's kind (or the rule's keep). A legal hold on
-- the kind, the record type's held column and a restriction of processing keep
-- a record. Writes one retention_log row per record. Returns { applied: { type:
-- records }, skipped: { type: records a constraint stopped } }.
create or replace function "better_supabase"."apply_record_retention"(batch integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
  v_skipped jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role applies record retention' using errcode = '42501', hint = 'DATA_RETENTION_FORBIDDEN';
  end if;
  return jsonb_build_object('applied', v_done, 'skipped', v_skipped);
end;
$$;
revoke execute on function "better_supabase"."apply_record_retention"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."apply_record_retention"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."fiscal_archive" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."fiscal_archive" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."fiscal_archive" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."fiscal_archive" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "data_exports_tenant_idx" on "better_supabase"."data_exports" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."retention_policies"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."fiscal_retention_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What data-lifecycle declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_data_lifecycle"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"data-lifecycle","level":3,"operations":{"export":"data_lifecycle.export","delete":"organization.delete","cancelDelete":"organization.delete"},"tables":[
  {"name":"better_supabase.retention_policies","table":"\"better_supabase\".\"retention_policies\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.retention_log","table":"\"better_supabase\".\"retention_log\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.data_subject_requests","table":"\"better_supabase\".\"data_subject_requests\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_retention_settings","table":"\"better_supabase\".\"fiscal_retention_settings\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_retained","table":"\"better_supabase\".\"fiscal_retained\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_archive","table":"\"better_supabase\".\"fiscal_archive\"","tenant":"tenant_id","purge":false,"export":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_data_lifecycle"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_data_lifecycle"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block-data data-lifecycle
-- @bsb-hash sha256:4be7b562b329fb1dcc8c097c69ed02653d72ed28de7977837395eae08871c466
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into storage.buckets (id, name, public)
values ('data-exports', 'data-exports', false)
on conflict (id) do nothing;

insert into better_supabase.blocks (name, version, mode)
values ('data-lifecycle', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block data-lifecycle@11 managed
-- @bsb-hash sha256:924915b4718a06500d31a2fbc4d4a97c0149bcdaa2999acd601d2365f2b5a0c1
-- Data exports per user or organization from every installed module's tables and the app's, written to a private bucket by the app's export job, and organization deletion with a grace period that disables the tenant before a purge job deletes its rows.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Exports of a user's or an organization's data, written by the app's
-- export job as one NDJSON file per table under {id}/ in the data-exports bucket.
create table "better_supabase"."data_exports" (
  "id" uuid primary key default gen_random_uuid(),
  "subject" text not null,
  "user_id" uuid references auth.users (id) on delete cascade,
  "tenant_id" uuid,
  "status" text not null default 'pending' constraint bsb_data_exports_status_check check ("status" in ('pending', 'running', 'ready', 'failed')),
  "bucket" text not null default 'data-exports',
  "files" text[] not null default '{}',
  "error" text,
  "requested_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "requested_at" timestamptz not null default now(),
  "completed_at" timestamptz,
  "expires_at" timestamptz
);
alter table "better_supabase"."data_exports" add column "subject_type" text;
alter table "better_supabase"."data_exports" add column "subject_id" text;
alter table "better_supabase"."data_exports" add column "format" text;
alter table "better_supabase"."data_exports" add constraint "bsb_data_exports_subject" check (case "subject"
  when 'user' then "user_id" is not null and "tenant_id" is null and "subject_type" is null and "subject_id" is null
  when 'organization' then "tenant_id" is not null and "user_id" is null and "subject_type" is null and "subject_id" is null
  when 'record' then "subject_type" is not null and "subject_id" is not null and "user_id" is null
  else false
end);
alter table "better_supabase"."data_exports" add constraint "bsb_data_exports_format" check ("format" is null or "format" in ('ndjson', 'csv'));
create unique index "data_exports_open_record_idx" on "better_supabase"."data_exports" ("subject_type", "subject_id", "requested_by") where "status" in ('pending', 'running') and "subject" = 'record';
create unique index data_exports_open_user_idx on "better_supabase"."data_exports" ("user_id") where "status" in ('pending', 'running') and "subject" = 'user';
create unique index data_exports_open_tenant_idx on "better_supabase"."data_exports" ("tenant_id") where "status" in ('pending', 'running') and "subject" = 'organization';
create index data_exports_requested_by_idx on "better_supabase"."data_exports" ("requested_by");
create index data_exports_user_idx on "better_supabase"."data_exports" ("user_id") where "user_id" is not null;
alter table "better_supabase"."data_exports" enable row level security;
revoke all on "better_supabase"."data_exports" from public, anon, authenticated;
grant select on "better_supabase"."data_exports" to authenticated;
grant all on "better_supabase"."data_exports" to service_role;
create policy bsb_data_exports_read on "better_supabase"."data_exports"
  for select to authenticated
  using ("requested_by" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('data_lifecycle.export'))));

-- Organizations waiting for their purge. Requesting disables the tenant
-- through the access contract; cancelling enables it again unless it was
-- disabled before.
create table "better_supabase"."organization_deletions" (
  "tenant_id" uuid primary key,
  "requested_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "requested_at" timestamptz not null default now(),
  "purge_at" timestamptz not null,
  "cancelled_at" timestamptz,
  "purged_at" timestamptz,
  "previously_disabled" boolean not null default false,
  "disabled_at" timestamptz
);
create index organization_deletions_due_idx on "better_supabase"."organization_deletions" ("purge_at") where "cancelled_at" is null and "purged_at" is null;
create index organization_deletions_requested_by_idx on "better_supabase"."organization_deletions" ("requested_by") where "requested_by" is not null;
alter table "better_supabase"."organization_deletions" enable row level security;
revoke all on "better_supabase"."organization_deletions" from public, anon, authenticated;
grant all on "better_supabase"."organization_deletions" to service_role;

-- How long each kind of record is kept: for one tenant, for the tenants
-- on a plan, or for every tenant (both null). A purge keeps a row while
-- retention_for says so, whatever its own older_than argument.
create table "better_supabase"."retention_policies" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "plan" text,
  "kind" text not null constraint bsb_retention_policies_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "keep" interval not null constraint bsb_retention_policies_keep_check check ("keep" > interval '0'),
  "updated_at" timestamptz not null default now(),
  constraint bsb_retention_policies_check check ("tenant_id" is null or "plan" is null),
  unique nulls not distinct ("kind", "tenant_id", "plan")
);
create index retention_policies_tenant_idx on "better_supabase"."retention_policies" ("tenant_id");
alter table "better_supabase"."retention_policies" enable row level security;
revoke all on "better_supabase"."retention_policies" from public, anon, authenticated;
grant all on "better_supabase"."retention_policies" to service_role;

-- Legal holds: while one is active (released_at null), no purge deletes
-- the records it covers. A null tenant holds every tenant, a null kind
-- every kind.
create table "better_supabase"."legal_holds" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "kind" text constraint bsb_legal_holds_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "reason" text not null constraint bsb_legal_holds_reason_check check (length("reason") >= 1 and length("reason") <= 1000),
  "placed_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "placed_at" timestamptz not null default now(),
  "released_by" uuid references auth.users (id) on delete set null,
  "released_at" timestamptz
);
create index legal_holds_tenant_idx on "better_supabase"."legal_holds" ("tenant_id");
create index legal_holds_active_idx on "better_supabase"."legal_holds" ("tenant_id", "kind") where "released_at" is null;
create index legal_holds_placed_by_idx on "better_supabase"."legal_holds" ("placed_by") where "placed_by" is not null;
create index legal_holds_released_by_idx on "better_supabase"."legal_holds" ("released_by") where "released_by" is not null;
alter table "better_supabase"."legal_holds" enable row level security;
revoke all on "better_supabase"."legal_holds" from public, anon, authenticated;
grant all on "better_supabase"."legal_holds" to service_role;

-- The tenant's policy for a kind, else its plan's (the shortest when it has
-- several plans), else the policy for every tenant; null without one.
create or replace function "better_supabase"."retention_for"(kind text, tenant text default null)
returns interval
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_keep interval;
begin
  if retention_for.tenant is not null then
    select x."keep" into v_keep from "better_supabase"."retention_policies" x
    where x."kind" = retention_for.kind and x."tenant_id"::text = retention_for.tenant;
    if v_keep is not null then
      return v_keep;
    end if;
    if pg_input_is_valid(retention_for.tenant, 'uuid') then
      select min(x."keep") into v_keep from "better_supabase"."retention_policies" x
      where x."kind" = retention_for.kind and x."tenant_id" is null
        and x."plan" = any (better_supabase.tenant_plans(retention_for.tenant::uuid));
      if v_keep is not null then
        return v_keep;
      end if;
    end if;
  end if;
  select x."keep" into v_keep from "better_supabase"."retention_policies" x
  where x."kind" = retention_for.kind and x."tenant_id" is null and x."plan" is null;
  return v_keep;
end;
$$;

-- The shortest time any policy keeps a kind, so a purge can bound its scan
-- on the timestamp index before it asks retention_for per row.
create or replace function "better_supabase"."retention_floor"(kind text)
returns interval
language sql
stable
security definer
set search_path = ''
as $$
  select min(x."keep") from "better_supabase"."retention_policies" x where x."kind" = retention_floor.kind
$$;

-- Whether an active hold covers the kind for the tenant. A null tenant (a
-- row that belongs to no tenant) is covered only by a hold on every tenant.
create or replace function "better_supabase"."is_held"(kind text, tenant text default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind" = is_held.kind)
      and (x."tenant_id" is null or x."tenant_id"::text = is_held.tenant)
  )
$$;

-- retention_for and is_held for a purge's where clause: answered once per
-- tenant and statement, kept in a transaction-local setting under the
-- statement's timestamp, so a purge of a million rows asks the policy tables once
-- per tenant instead of once per row. A later statement in the same transaction
-- reads the tables again.
create or replace function "better_supabase"."retention_for_memo"(kind text, tenant text default null)
returns interval
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'rf' || md5(statement_timestamp()::text || retention_for_memo.kind || coalesce(retention_for_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_keep interval;
begin
  if v_memo is not null then
    return nullif(v_memo, '-')::interval;
  end if;
  v_keep := "better_supabase"."retention_for"(retention_for_memo.kind, retention_for_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, coalesce(v_keep::text, '-'));
  return v_keep;
end;
$$;

create or replace function "better_supabase"."is_held_memo"(kind text, tenant text default null)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'ih' || md5(statement_timestamp()::text || is_held_memo.kind || coalesce(is_held_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_held boolean;
begin
  if v_memo is not null then
    return v_memo = 't';
  end if;
  v_held := "better_supabase"."is_held"(is_held_memo.kind, is_held_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, case when v_held then 't' else 'f' end);
  return v_held;
end;
$$;

-- Before when every tenant's rows of a kind may go, so a purge can drop a
-- whole partition: null while any hold covers the kind, else the longest
-- policy or the fallback, whichever keeps more.
create or replace function "better_supabase"."retention_cutoff"(kind text, fallback interval)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select case when exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind" = retention_cutoff.kind)
  ) then null else now() - greatest(
    fallback,
    (select max(x."keep") from "better_supabase"."retention_policies" x where x."kind" = retention_cutoff.kind)
  ) end
$$;

create or replace function "better_supabase"."set_retention_policy"(kind text, keep interval, tenant uuid default null, plan text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."retention_policies";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  insert into "better_supabase"."retention_policies" as x ("kind", "keep", "tenant_id", "plan")
  values (set_retention_policy.kind, set_retention_policy.keep, set_retention_policy.tenant, set_retention_policy.plan)
  on conflict ("kind", "tenant_id", "plan") do update set
    "keep" = excluded."keep",
    "updated_at" = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."delete_retention_policy"(kind text, tenant uuid default null, plan text default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role removes retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  delete from "better_supabase"."retention_policies" x
  where x."kind" = delete_retention_policy.kind
    and x."tenant_id" is not distinct from delete_retention_policy.tenant
    and x."plan" is not distinct from delete_retention_policy.plan;
  return found;
end;
$$;

create or replace function "better_supabase"."list_retention_policies"(kind text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."kind", x."tenant_id" nulls first, x."plan" nulls first), '[]'::jsonb)
  from "better_supabase"."retention_policies" x
  where list_retention_policies.kind is null or x."kind" = list_retention_policies.kind
$$;

create or replace function "better_supabase"."place_legal_hold"(reason text, tenant uuid default null, kind text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role places legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  insert into "better_supabase"."legal_holds" ("reason", "tenant_id", "kind", "placed_by")
  values (place_legal_hold.reason, place_legal_hold.tenant, place_legal_hold.kind, auth.uid())
  returning * into v_row;
  perform "better_supabase".emit_event('legal_hold.placed', jsonb_build_object('holdId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind", 'reason', v_row."reason"), 'legal-holds/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'legal_hold.placed',
    category => 'data',
    target_type => 'legal_hold',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('holdId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind", 'reason', v_row."reason")
  );
  return to_jsonb(v_row);
end;
$$;

-- Releasing keeps the row, so the holds stay on record.
create or replace function "better_supabase"."release_legal_hold"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role releases legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  update "better_supabase"."legal_holds" x set "released_at" = now(), "released_by" = auth.uid()
  where x."id" = release_legal_hold.id and x."released_at" is null
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  perform "better_supabase".emit_event('legal_hold.released', jsonb_build_object('holdId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind", 'reason', v_row."reason"), 'legal-holds/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'legal_hold.released',
    category => 'data',
    target_type => 'legal_hold',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('holdId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind", 'reason', v_row."reason")
  );
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."list_legal_holds"(include_released boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."placed_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."legal_holds" x
  where list_legal_holds.include_released or x."released_at" is null
$$;

revoke execute on function "better_supabase"."retention_for"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_floor"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."is_held"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_for_memo"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."is_held_memo"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_cutoff"(text, interval) from public, anon, authenticated;
revoke execute on function "better_supabase"."set_retention_policy"(text, interval, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."delete_retention_policy"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_retention_policies"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."place_legal_hold"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."release_legal_hold"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_legal_holds"(boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."retention_for"(text, text) to service_role;
grant execute on function "better_supabase"."retention_floor"(text) to service_role;
grant execute on function "better_supabase"."is_held"(text, text) to service_role;
grant execute on function "better_supabase"."retention_for_memo"(text, text) to service_role;
grant execute on function "better_supabase"."is_held_memo"(text, text) to service_role;
grant execute on function "better_supabase"."retention_cutoff"(text, interval) to service_role;
grant execute on function "better_supabase"."set_retention_policy"(text, interval, uuid, text) to service_role;
grant execute on function "better_supabase"."delete_retention_policy"(text, uuid, text) to service_role;
grant execute on function "better_supabase"."list_retention_policies"(text) to service_role;
grant execute on function "better_supabase"."place_legal_hold"(text, uuid, text) to service_role;
grant execute on function "better_supabase"."release_legal_hold"(uuid) to service_role;
grant execute on function "better_supabase"."list_legal_holds"(boolean) to service_role;

-- Deletes the rows of the storage limitation kinds whose retention policy has
-- run out (service role): rejected and withdrawn job applications, mail opens
-- and clicks, call recordings and enrichment data, each only when its module is
-- installed. At most batch rows per kind and call. A legal hold on the kind or a
-- restriction of processing on the row's record keeps it. Returns { kind: rows,
-- objects: [{ bucket, path }] }, the Storage objects of deleted recordings for
-- the caller to remove.
create or replace function "better_supabase"."purge_expired_records"(batch integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_batch integer := greatest(1, least(coalesce(purge_expired_records.batch, 1000), 10000));
  v_floor interval;
  v_count bigint := 0;
  v_objects jsonb := '[]'::jsonb;
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges expired records' using errcode = '42501', hint = 'DATA_PURGE_FORBIDDEN';
  end if;
  v_floor := "better_supabase"."retention_floor"('applications');
  if v_floor is not null then
    with doomed as (
      select x."id" from "better_supabase"."applications" x
      where x."state" in ('rejected', 'withdrawn')
      and x."updated_at" < now() - v_floor
      and x."updated_at" < now() - "better_supabase"."retention_for_memo"('applications', x."tenant_id"::text)
      and not "better_supabase"."is_held_memo"('applications', x."tenant_id"::text)
      and not "better_supabase"."is_subject_restricted"(x."tenant_id"::text, x."candidate_type", x."candidate_id"::text)
      limit v_batch
    )
    delete from "better_supabase"."applications" d using doomed where d."id" = doomed."id";
    get diagnostics v_count = row_count;
    v_done := v_done || jsonb_build_object('applications', v_count);
  end if;
  v_floor := "better_supabase"."retention_floor"('mail_tracking');
  if v_floor is not null then
    with doomed as (
      select x."id" from "better_supabase"."mail_tracking_events" x
      where x."occurred_at" < now() - v_floor
      and x."occurred_at" < now() - "better_supabase"."retention_for_memo"('mail_tracking', x."tenant_id"::text)
      and not "better_supabase"."is_held_memo"('mail_tracking', x."tenant_id"::text)
      limit v_batch
    )
    delete from "better_supabase"."mail_tracking_events" d using doomed where d."id" = doomed."id";
    get diagnostics v_count = row_count;
    v_done := v_done || jsonb_build_object('mail_tracking', v_count);
  end if;
  v_floor := "better_supabase"."retention_floor"('enrichments');
  if v_floor is not null then
    with doomed as (
      select x."id" from "better_supabase"."enrichments" x
      where x."fetched_at" < now() - v_floor
      and x."fetched_at" < now() - "better_supabase"."retention_for_memo"('enrichments', x."tenant_id"::text)
      and not "better_supabase"."is_held_memo"('enrichments', x."tenant_id"::text)
      and not "better_supabase"."is_subject_restricted"(x."tenant_id"::text, case when x."person_id" is not null then 'person' else 'company' end, coalesce(x."person_id", x."company_id")::text)
      limit v_batch
    )
    delete from "better_supabase"."enrichments" d using doomed where d."id" = doomed."id";
    get diagnostics v_count = row_count;
    v_done := v_done || jsonb_build_object('enrichments', v_count);
  end if;
  return v_done || jsonb_build_object('objects', v_objects);
end;
$$;
revoke execute on function "better_supabase"."purge_expired_records"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."purge_expired_records"(integer) to service_role;

-- Fiscal retention: how long each organization keeps its invoices, entries
-- and payments, counted from the end of their fiscal year. extended is the
-- 10-year flag (real estate, OSS supplies); the default is 7 years.
create table "better_supabase"."fiscal_retention_settings" (
  "tenant_id" uuid primary key,
  "extended" boolean not null default false,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."fiscal_retention_settings" enable row level security;
revoke all on "better_supabase"."fiscal_retention_settings" from public, anon, authenticated;
grant all on "better_supabase"."fiscal_retention_settings" to service_role;

-- The date until which each held row must stay, by table and row key. An
-- authorization layer compares retain_until with the clock before it lets a
-- caller delete the row. stamp_fiscal_retention keeps it current and only ever
-- extends it.
create table "better_supabase"."fiscal_retained" (
  "tenant_id" uuid not null,
  "table_name" text not null,
  "row_key" text not null,
  "retain_until" date not null,
  "stamped_at" timestamptz not null default now(),
  primary key ("table_name", "row_key")
);
create index fiscal_retained_tenant_idx on "better_supabase"."fiscal_retained" ("tenant_id");
alter table "better_supabase"."fiscal_retained" enable row level security;
revoke all on "better_supabase"."fiscal_retained" from public, anon, authenticated;
grant all on "better_supabase"."fiscal_retained" to service_role;

-- The held rows of a purged organization, kept as JSON until retain_until.
-- Only the service role and platform staff read it.
create table "better_supabase"."fiscal_archive" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "table_name" text not null,
  "row_key" text not null,
  "row_data" jsonb not null,
  "retain_until" date not null,
  "archived_at" timestamptz not null default now(),
  unique ("table_name", "row_key")
);
create index fiscal_archive_tenant_idx on "better_supabase"."fiscal_archive" ("tenant_id", "id");
create index fiscal_archive_retain_idx on "better_supabase"."fiscal_archive" ("retain_until");
alter table "better_supabase"."fiscal_archive" enable row level security;
revoke all on "better_supabase"."fiscal_archive" from public, anon, authenticated;
grant select on "better_supabase"."fiscal_archive" to authenticated;
grant all on "better_supabase"."fiscal_archive" to service_role;

-- The last day a row dated on_date must be kept: the end of its fiscal year
-- (the month fiscalYearEnd closes it) plus the organization's retention years.
create or replace function "better_supabase"."fiscal_retain_until"(tenant text, on_date date)
returns date
language sql
stable
security invoker
set search_path = ''
as $$
  select (
    make_date(
      extract(year from fiscal_retain_until.on_date)::integer
        + case when extract(month from fiscal_retain_until.on_date) > 12 then 1 else 0 end,
      12, 1
    ) + interval '1 month - 1 day'
    + make_interval(years => case when exists (
      select 1 from "better_supabase"."fiscal_retention_settings" x where x."tenant_id"::text = fiscal_retain_until.tenant and x."extended"
    ) then 10 else 7 end)
  )::date
$$;

-- Sets the 10-year flag for an organization (service role). Restamping extends
-- the rows already held; it never shortens a period.
create or replace function "better_supabase"."set_fiscal_retention"(tenant uuid, extended boolean)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."fiscal_retention_settings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  insert into "better_supabase"."fiscal_retention_settings" as x ("tenant_id", "extended")
  values (set_fiscal_retention.tenant, set_fiscal_retention.extended)
  on conflict ("tenant_id") do update set "extended" = excluded."extended", "updated_at" = now()
  returning * into v_row;
  perform "better_supabase"."fiscal_stamp"(set_fiscal_retention.tenant::text);
  return to_jsonb(v_row);
end;
$$;

-- An organization's fiscal retention: the flag, the years, the rows held and
-- archived, and the last day any of them must be kept.
create or replace function "better_supabase"."get_fiscal_retention"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'extended', coalesce((select x."extended" from "better_supabase"."fiscal_retention_settings" x where x."tenant_id" = get_fiscal_retention.tenant), false),
    'years', case when coalesce((select x."extended" from "better_supabase"."fiscal_retention_settings" x where x."tenant_id" = get_fiscal_retention.tenant), false) then 10 else 7 end,
    'held', (select count(*) from "better_supabase"."fiscal_retained" k where k."tenant_id" = get_fiscal_retention.tenant),
    'archived', (select count(*) from "better_supabase"."fiscal_archive" k where k."tenant_id" = get_fiscal_retention.tenant),
    'retainUntil', (select max(m) from (
      select max(k."retain_until") as m from "better_supabase"."fiscal_retained" k where k."tenant_id" = get_fiscal_retention.tenant
      union all
      select max(k."retain_until") from "better_supabase"."fiscal_archive" k where k."tenant_id" = get_fiscal_retention.tenant
    ) u)
  )
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare. No caller check: only erase_data_subject
-- and the service-role functions below run it.
create or replace function "better_supabase"."fiscal_stamp"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count bigint;
  v_done jsonb := '{}'::jsonb;
begin
  insert into "better_supabase"."fiscal_retained" as r ("tenant_id", "table_name", "row_key", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.ledger_transactions', x."id"::text, "better_supabase"."fiscal_retain_until"(x."tenant_id"::text, x."effective_at"::date)
  from "better_supabase"."ledger_transactions" x 
  where (fiscal_stamp.tenant is null or x."tenant_id"::text = fiscal_stamp.tenant)
    and x."effective_at" is not null and x."kind"::text like 'invoice.%'
  on conflict ("table_name", "row_key") do update set
    "retain_until" = greatest(r."retain_until", excluded."retain_until"),
    "stamped_at" = now()
  where r."retain_until" is distinct from greatest(r."retain_until", excluded."retain_until");
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.ledger_transactions', v_count);
  insert into "better_supabase"."fiscal_retained" as r ("tenant_id", "table_name", "row_key", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.ledger_entries', x."id"::text, "better_supabase"."fiscal_retain_until"(x."tenant_id"::text, p."effective_at"::date)
  from "better_supabase"."ledger_entries" x join "better_supabase"."ledger_transactions" p on p."id" = x."transaction_id"
  where (fiscal_stamp.tenant is null or x."tenant_id"::text = fiscal_stamp.tenant)
    and p."effective_at" is not null and p."kind"::text like 'invoice.%'
  on conflict ("table_name", "row_key") do update set
    "retain_until" = greatest(r."retain_until", excluded."retain_until"),
    "stamped_at" = now()
  where r."retain_until" is distinct from greatest(r."retain_until", excluded."retain_until");
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.ledger_entries', v_count);
  insert into "better_supabase"."fiscal_retained" as r ("tenant_id", "table_name", "row_key", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.invoices', x."id"::text, "better_supabase"."fiscal_retain_until"(x."tenant_id"::text, x."issued_on"::date)
  from "better_supabase"."invoices" x 
  where (fiscal_stamp.tenant is null or x."tenant_id"::text = fiscal_stamp.tenant)
    and x."issued_on" is not null
  on conflict ("table_name", "row_key") do update set
    "retain_until" = greatest(r."retain_until", excluded."retain_until"),
    "stamped_at" = now()
  where r."retain_until" is distinct from greatest(r."retain_until", excluded."retain_until");
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.invoices', v_count);
  insert into "better_supabase"."fiscal_retained" as r ("tenant_id", "table_name", "row_key", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.invoice_lines', x."id"::text, "better_supabase"."fiscal_retain_until"(x."tenant_id"::text, p."issued_on"::date)
  from "better_supabase"."invoice_lines" x join "better_supabase"."invoices" p on p."id" = x."parent_id"
  where (fiscal_stamp.tenant is null or x."tenant_id"::text = fiscal_stamp.tenant)
    and p."issued_on" is not null
  on conflict ("table_name", "row_key") do update set
    "retain_until" = greatest(r."retain_until", excluded."retain_until"),
    "stamped_at" = now()
  where r."retain_until" is distinct from greatest(r."retain_until", excluded."retain_until");
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.invoice_lines', v_count);
  insert into "better_supabase"."fiscal_retained" as r ("tenant_id", "table_name", "row_key", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.invoice_charges', x."id"::text, "better_supabase"."fiscal_retain_until"(x."tenant_id"::text, p."issued_on"::date)
  from "better_supabase"."invoice_charges" x join "better_supabase"."invoices" p on p."id" = x."invoice_id"
  where (fiscal_stamp.tenant is null or x."tenant_id"::text = fiscal_stamp.tenant)
    and p."issued_on" is not null
  on conflict ("table_name", "row_key") do update set
    "retain_until" = greatest(r."retain_until", excluded."retain_until"),
    "stamped_at" = now()
  where r."retain_until" is distinct from greatest(r."retain_until", excluded."retain_until");
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.invoice_charges', v_count);
  insert into "better_supabase"."fiscal_retained" as r ("tenant_id", "table_name", "row_key", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.invoice_allocations', x."id"::text, "better_supabase"."fiscal_retain_until"(x."tenant_id"::text, p."issued_on"::date)
  from "better_supabase"."invoice_allocations" x join "better_supabase"."invoices" p on p."id" = x."invoice_id"
  where (fiscal_stamp.tenant is null or x."tenant_id"::text = fiscal_stamp.tenant)
    and p."issued_on" is not null
  on conflict ("table_name", "row_key") do update set
    "retain_until" = greatest(r."retain_until", excluded."retain_until"),
    "stamped_at" = now()
  where r."retain_until" is distinct from greatest(r."retain_until", excluded."retain_until");
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.invoice_allocations', v_count);
  insert into "better_supabase"."fiscal_retained" as r ("tenant_id", "table_name", "row_key", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.e_invoice_deliveries', x."id"::text, "better_supabase"."fiscal_retain_until"(x."tenant_id"::text, p."issued_on"::date)
  from "better_supabase"."e_invoice_deliveries" x join "better_supabase"."invoices" p on p."id" = x."invoice_id"
  where (fiscal_stamp.tenant is null or x."tenant_id"::text = fiscal_stamp.tenant)
    and p."issued_on" is not null
  on conflict ("table_name", "row_key") do update set
    "retain_until" = greatest(r."retain_until", excluded."retain_until"),
    "stamped_at" = now()
  where r."retain_until" is distinct from greatest(r."retain_until", excluded."retain_until");
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.e_invoice_deliveries', v_count);
  insert into "better_supabase"."fiscal_retained" as r ("tenant_id", "table_name", "row_key", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.accounting_entries', x."id"::text, "better_supabase"."fiscal_retain_until"(x."tenant_id"::text, x."entry_date"::date)
  from "better_supabase"."accounting_entries" x 
  where (fiscal_stamp.tenant is null or x."tenant_id"::text = fiscal_stamp.tenant)
    and x."posted_at" is not null
  on conflict ("table_name", "row_key") do update set
    "retain_until" = greatest(r."retain_until", excluded."retain_until"),
    "stamped_at" = now()
  where r."retain_until" is distinct from greatest(r."retain_until", excluded."retain_until");
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.accounting_entries', v_count);
  insert into "better_supabase"."fiscal_retained" as r ("tenant_id", "table_name", "row_key", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.accounting_entry_lines', x."id"::text, "better_supabase"."fiscal_retain_until"(x."tenant_id"::text, p."entry_date"::date)
  from "better_supabase"."accounting_entry_lines" x join "better_supabase"."accounting_entries" p on p."id" = x."entry_id"
  where (fiscal_stamp.tenant is null or x."tenant_id"::text = fiscal_stamp.tenant)
    and p."posted_at" is not null
  on conflict ("table_name", "row_key") do update set
    "retain_until" = greatest(r."retain_until", excluded."retain_until"),
    "stamped_at" = now()
  where r."retain_until" is distinct from greatest(r."retain_until", excluded."retain_until");
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.accounting_entry_lines', v_count);
  return v_done;
end;
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare (service role). Run it after rows are
-- issued or posted; deleting an organization and erasing a person stamp first.
-- Returns { table: rows stamped }.
create or replace function "better_supabase"."stamp_fiscal_retention"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role stamps fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  return "better_supabase"."fiscal_stamp"(stamp_fiscal_retention.tenant);
end;
$$;

-- Copies the held rows of a tenant to the archive, stamping them first
-- (service role). purge_organization calls it before it deletes anything, and
-- the purger calls it before the archive export. Returns { table: rows copied }.
create or replace function "better_supabase"."archive_fiscal_rows"(tenant text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count bigint;
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role archives fiscal rows' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  perform "better_supabase"."fiscal_stamp"(archive_fiscal_rows.tenant);
  insert into "better_supabase"."fiscal_archive" ("tenant_id", "table_name", "row_key", "row_data", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.ledger_transactions', x."id"::text, to_jsonb(x.*), k."retain_until"
  from "better_supabase"."ledger_transactions" x 
  join "better_supabase"."fiscal_retained" k on k."table_name" = 'better_supabase.ledger_transactions' and k."row_key" = x."id"::text
  where x."tenant_id"::text = archive_fiscal_rows.tenant and x."effective_at" is not null and x."kind"::text like 'invoice.%'
  on conflict ("table_name", "row_key") do nothing;
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.ledger_transactions', v_count);
  insert into "better_supabase"."fiscal_archive" ("tenant_id", "table_name", "row_key", "row_data", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.ledger_entries', x."id"::text, to_jsonb(x.*), k."retain_until"
  from "better_supabase"."ledger_entries" x join "better_supabase"."ledger_transactions" p on p."id" = x."transaction_id"
  join "better_supabase"."fiscal_retained" k on k."table_name" = 'better_supabase.ledger_entries' and k."row_key" = x."id"::text
  where x."tenant_id"::text = archive_fiscal_rows.tenant and p."effective_at" is not null and p."kind"::text like 'invoice.%'
  on conflict ("table_name", "row_key") do nothing;
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.ledger_entries', v_count);
  insert into "better_supabase"."fiscal_archive" ("tenant_id", "table_name", "row_key", "row_data", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.invoices', x."id"::text, to_jsonb(x.*), k."retain_until"
  from "better_supabase"."invoices" x 
  join "better_supabase"."fiscal_retained" k on k."table_name" = 'better_supabase.invoices' and k."row_key" = x."id"::text
  where x."tenant_id"::text = archive_fiscal_rows.tenant and x."issued_on" is not null
  on conflict ("table_name", "row_key") do nothing;
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.invoices', v_count);
  insert into "better_supabase"."fiscal_archive" ("tenant_id", "table_name", "row_key", "row_data", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.invoice_lines', x."id"::text, to_jsonb(x.*), k."retain_until"
  from "better_supabase"."invoice_lines" x join "better_supabase"."invoices" p on p."id" = x."parent_id"
  join "better_supabase"."fiscal_retained" k on k."table_name" = 'better_supabase.invoice_lines' and k."row_key" = x."id"::text
  where x."tenant_id"::text = archive_fiscal_rows.tenant and p."issued_on" is not null
  on conflict ("table_name", "row_key") do nothing;
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.invoice_lines', v_count);
  insert into "better_supabase"."fiscal_archive" ("tenant_id", "table_name", "row_key", "row_data", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.invoice_charges', x."id"::text, to_jsonb(x.*), k."retain_until"
  from "better_supabase"."invoice_charges" x join "better_supabase"."invoices" p on p."id" = x."invoice_id"
  join "better_supabase"."fiscal_retained" k on k."table_name" = 'better_supabase.invoice_charges' and k."row_key" = x."id"::text
  where x."tenant_id"::text = archive_fiscal_rows.tenant and p."issued_on" is not null
  on conflict ("table_name", "row_key") do nothing;
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.invoice_charges', v_count);
  insert into "better_supabase"."fiscal_archive" ("tenant_id", "table_name", "row_key", "row_data", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.invoice_allocations', x."id"::text, to_jsonb(x.*), k."retain_until"
  from "better_supabase"."invoice_allocations" x join "better_supabase"."invoices" p on p."id" = x."invoice_id"
  join "better_supabase"."fiscal_retained" k on k."table_name" = 'better_supabase.invoice_allocations' and k."row_key" = x."id"::text
  where x."tenant_id"::text = archive_fiscal_rows.tenant and p."issued_on" is not null
  on conflict ("table_name", "row_key") do nothing;
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.invoice_allocations', v_count);
  insert into "better_supabase"."fiscal_archive" ("tenant_id", "table_name", "row_key", "row_data", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.e_invoice_deliveries', x."id"::text, to_jsonb(x.*), k."retain_until"
  from "better_supabase"."e_invoice_deliveries" x join "better_supabase"."invoices" p on p."id" = x."invoice_id"
  join "better_supabase"."fiscal_retained" k on k."table_name" = 'better_supabase.e_invoice_deliveries' and k."row_key" = x."id"::text
  where x."tenant_id"::text = archive_fiscal_rows.tenant and p."issued_on" is not null
  on conflict ("table_name", "row_key") do nothing;
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.e_invoice_deliveries', v_count);
  insert into "better_supabase"."fiscal_archive" ("tenant_id", "table_name", "row_key", "row_data", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.accounting_entries', x."id"::text, to_jsonb(x.*), k."retain_until"
  from "better_supabase"."accounting_entries" x 
  join "better_supabase"."fiscal_retained" k on k."table_name" = 'better_supabase.accounting_entries' and k."row_key" = x."id"::text
  where x."tenant_id"::text = archive_fiscal_rows.tenant and x."posted_at" is not null
  on conflict ("table_name", "row_key") do nothing;
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.accounting_entries', v_count);
  insert into "better_supabase"."fiscal_archive" ("tenant_id", "table_name", "row_key", "row_data", "retain_until")
  select x."tenant_id"::text::uuid, 'better_supabase.accounting_entry_lines', x."id"::text, to_jsonb(x.*), k."retain_until"
  from "better_supabase"."accounting_entry_lines" x join "better_supabase"."accounting_entries" p on p."id" = x."entry_id"
  join "better_supabase"."fiscal_retained" k on k."table_name" = 'better_supabase.accounting_entry_lines' and k."row_key" = x."id"::text
  where x."tenant_id"::text = archive_fiscal_rows.tenant and p."posted_at" is not null
  on conflict ("table_name", "row_key") do nothing;
  get diagnostics v_count = row_count;
  v_done := v_done || jsonb_build_object('better_supabase.accounting_entry_lines', v_count);
  return v_done;
end;
$$;

-- A page of the archived rows of a tenant, after the row id `after` (service
-- role): { rows: [{ id, table, key, data, retainUntil, archivedAt }], after }.
create or replace function "better_supabase"."list_fiscal_archive"(tenant text, table_name text default null, after uuid default null, page_size integer default 1000)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_size integer := greatest(1, least(coalesce(page_size, 1000), 10000));
  v_rows jsonb;
  v_last uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role reads the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'table', p."table_name", 'key', p."row_key", 'data', p."row_data", 'retainUntil', p."retain_until", 'archivedAt', p."archived_at") order by p."id"), '[]'::jsonb), (array_agg(p."id" order by p."id" desc))[1]
  into v_rows, v_last
  from (
    select * from "better_supabase"."fiscal_archive" x
    where x."tenant_id"::text = list_fiscal_archive.tenant
      and (list_fiscal_archive.table_name is null or x."table_name" = list_fiscal_archive.table_name)
      and (list_fiscal_archive.after is null or x."id" > list_fiscal_archive.after)
    order by x."id"
    limit v_size
  ) p;
  return jsonb_build_object('rows', v_rows, 'after', case when jsonb_array_length(v_rows) < v_size then null else v_last end);
end;
$$;

-- Deletes archived rows whose period is over (service role); returns how many.
create or replace function "better_supabase"."purge_fiscal_archive"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  with due as (
    select x."id" from "better_supabase"."fiscal_archive" x
    where x."retain_until" < current_date
    order by x."retain_until"
    limit greatest(1, least(coalesce(max_rows, 1000), 10000))
    for update skip locked
  ), gone as (
    delete from "better_supabase"."fiscal_archive" x using due where x."id" = due."id" returning 1
  )
  select count(*) into v_count from gone;
  return jsonb_build_object('deleted', v_count);
end;
$$;

revoke execute on function "better_supabase"."fiscal_retain_until"(text, date) from public, anon, authenticated;
revoke execute on function "better_supabase"."set_fiscal_retention"(uuid, boolean) from public, anon, authenticated;
revoke execute on function "better_supabase"."get_fiscal_retention"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."fiscal_stamp"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."stamp_fiscal_retention"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."archive_fiscal_rows"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_fiscal_archive"(text, text, uuid, integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."purge_fiscal_archive"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."fiscal_retain_until"(text, date) to service_role;
grant execute on function "better_supabase"."set_fiscal_retention"(uuid, boolean) to service_role;
grant execute on function "better_supabase"."get_fiscal_retention"(uuid) to service_role;
grant execute on function "better_supabase"."fiscal_stamp"(text) to service_role;
grant execute on function "better_supabase"."stamp_fiscal_retention"(text) to service_role;
grant execute on function "better_supabase"."archive_fiscal_rows"(text) to service_role;
grant execute on function "better_supabase"."list_fiscal_archive"(text, text, uuid, integer) to service_role;
grant execute on function "better_supabase"."purge_fiscal_archive"(integer) to service_role;


-- One row per data subject request (GDPR Arts. 15 to 18, 20 and 21). due_at
-- is one month after receipt; extended_at records the single extension of two
-- further months. restricted_at marks a fulfilled restriction request (Art.
-- 18): erasure and purges leave the record alone until lifted_at, which needs
-- subject_notified_at, the time the subject was told (Art. 18(3)).
create table "better_supabase"."data_subject_requests" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_data_subject_requests_kind_check check ("kind" in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection')),
  "requester" text not null constraint bsb_data_subject_requests_requester_check check (length("requester") >= 1 and length("requester") <= 320),
  "subject_type" text,
  "subject_id" text,
  "details" text constraint bsb_data_subject_requests_details_check check ("details" is null or length("details") <= 5000),
  "status" text not null default 'received' constraint bsb_data_subject_requests_status_check check ("status" in ('received', 'verified', 'fulfilled', 'refused')),
  "received_at" timestamptz not null default now(),
  "received_by" uuid,
  "due_at" timestamptz not null,
  "extended_at" timestamptz,
  "extension_reason" text,
  "verified_at" timestamptz,
  "verified_by" uuid,
  "verification_method" text,
  "export_id" uuid,
  "resolution" text,
  "closed_at" timestamptz,
  "closed_by" uuid,
  "restricted_at" timestamptz,
  "lifted_at" timestamptz,
  "lifted_by" uuid,
  "subject_notified_at" timestamptz,
  "lift_reason" text constraint bsb_data_subject_requests_lift_reason_check check ("lift_reason" is null or length("lift_reason") <= 2000),
  constraint bsb_data_subject_requests_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_data_subject_requests_check1 check ("restricted_at" is null or "kind" = 'restriction'),
  constraint bsb_data_subject_requests_check2 check ("lifted_at" is null or ("restricted_at" is not null and "subject_notified_at" is not null and "subject_notified_at" <= "lifted_at"))
);
create index data_subject_requests_tenant_idx on "better_supabase"."data_subject_requests" ("tenant_id");
create index data_subject_requests_open_idx on "better_supabase"."data_subject_requests" ("tenant_id", "due_at") where "closed_at" is null;
create index data_subject_requests_restricted_idx on "better_supabase"."data_subject_requests" ("tenant_id", "subject_type", "subject_id") where "restricted_at" is not null and "lifted_at" is null;
alter table "better_supabase"."data_subject_requests" enable row level security;
revoke all on "better_supabase"."data_subject_requests" from public, anon, authenticated;
grant all on "better_supabase"."data_subject_requests" to service_role;

-- Opens a request: kind is access, erasure, rectification, portability,
-- restriction or objection; requester says who asked (an email address or a
-- name). A request about a record names it with subject_type and subject_id,
-- which an access, portability or restriction request needs to be fulfilled.
-- The due date is one calendar month after receipt (Art. 12(3)).
create or replace function "better_supabase"."open_data_subject_request"(tenant uuid, kind text, requester text, subject_type text default null, subject_id text default null, details text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_data_subject_request.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if open_data_subject_request.kind is null or open_data_subject_request.kind not in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection') then
    raise exception 'kind must be access, erasure, rectification, portability, restriction or objection' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if open_data_subject_request.requester is null or length(trim(open_data_subject_request.requester)) = 0 then
    raise exception 'requester is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if (open_data_subject_request.subject_type is null) <> (open_data_subject_request.subject_id is null) then
    raise exception 'subject_type and subject_id go together' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  insert into "better_supabase"."data_subject_requests" ("tenant_id", "kind", "requester", "subject_type", "subject_id", "details", "received_by", "received_at", "due_at")
  values (open_data_subject_request.tenant, open_data_subject_request.kind, trim(open_data_subject_request.requester), open_data_subject_request.subject_type, open_data_subject_request.subject_id, open_data_subject_request.details, auth.uid(), now(), now() + interval '1 month')
  returning * into v_row;
  perform "better_supabase".emit_event('data_subject_request.received', jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at"), 'data-subject-requests/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_subject_request.received',
    category => 'data',
    target_type => 'data_subject_request',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at")
  );
  return to_jsonb(v_row);
end;
$$;

-- Records that the requester's identity was checked (Art. 12(6)); method says
-- how, for example "signed in" or "ID document".
-- @bsb-human-only
create or replace function "better_supabase"."verify_data_subject_request"(id uuid, method text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = verify_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if verify_data_subject_request.method is null or length(trim(verify_data_subject_request.method)) = 0 then
    raise exception 'method is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'verified', "verified_at" = now(), "verified_by" = auth.uid(), "verification_method" = trim(verify_data_subject_request.method)
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('data_subject_request.verified', jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at"), 'data-subject-requests/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_subject_request.verified',
    category => 'data',
    target_type => 'data_subject_request',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at")
  );
  return to_jsonb(v_row);
end;
$$;

-- Extends the due date by two further months, once, when the request is
-- complex or there are many of them (Art. 12(3)): three calendar months after
-- receipt. The reason is kept for the requester.
create or replace function "better_supabase"."extend_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = extend_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."extended_at" is not null then
    raise exception 'the due date was already extended once' using errcode = 'PT409', hint = 'DSAR_EXTENDED';
  end if;
  if extend_data_subject_request.reason is null or length(trim(extend_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "due_at" = x."received_at" + interval '3 months', "extended_at" = now(), "extension_reason" = trim(extend_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('data_subject_request.extended', jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at"), 'data-subject-requests/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_subject_request.extended',
    category => 'data',
    target_type => 'data_subject_request',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at")
  );
  return to_jsonb(v_row);
end;
$$;

-- Fulfils a verified request. Access and portability start the NDJSON export
-- of the named record (request_subject_export) and keep its id; the export job
-- writes the files. Erasure refuses while a legal hold covers every kind of
-- record and otherwise records that the app deleted or anonymized the data;
-- rectification records what changed; restriction marks the named record
-- restricted until lift_data_subject_restriction; objection records whether
-- processing stopped or which compelling grounds override it (Art. 21(1)).
-- resolution is required for all four.
-- @bsb-human-only
create or replace function "better_supabase"."fulfil_data_subject_request"(id uuid, resolution text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
  v_export jsonb;
  v_export_id uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = fulfil_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."kind" in ('access', 'portability') then
    if v_row."subject_type" is null then
      raise exception 'an access or portability request names the record to export' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    v_export := "better_supabase"."request_subject_export"(v_row."subject_type", v_row."subject_id", 'ndjson');
    v_export_id := (v_export ->> 'id')::uuid;
  else
    if fulfil_data_subject_request.resolution is null or length(trim(fulfil_data_subject_request.resolution)) = 0 then
      raise exception 'resolution is required' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    if v_row."kind" = 'erasure' and "better_supabase"."is_held"('data_subject_request', v_row."tenant_id"::text) then
      raise exception 'a legal hold stops the erasure; refuse the request with its reason' using errcode = '55000', hint = 'DSAR_HELD';
    end if;
    if v_row."kind" = 'erasure' and v_row."subject_type" is not null and "better_supabase"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id") then
      raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
    end if;
    if v_row."kind" = 'restriction' and v_row."subject_type" is null then
      raise exception 'a restriction request names the record to restrict' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'fulfilled', "closed_at" = now(), "closed_by" = auth.uid(), "export_id" = v_export_id, "resolution" = nullif(trim(fulfil_data_subject_request.resolution), ''),
    "restricted_at" = case when x."kind" = 'restriction' then now() end
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('data_subject_request.fulfilled', jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at"), 'data-subject-requests/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_subject_request.fulfilled',
    category => 'data',
    target_type => 'data_subject_request',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at")
  );
  return to_jsonb(v_row);
end;
$$;

-- Refuses a request with its reason (Art. 12(4)): the requester gets it with
-- the right to complain to the supervisory authority.
-- @bsb-human-only
create or replace function "better_supabase"."refuse_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = refuse_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if refuse_data_subject_request.reason is null or length(trim(refuse_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'refused', "closed_at" = now(), "closed_by" = auth.uid(), "resolution" = trim(refuse_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('data_subject_request.refused', jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at"), 'data-subject-requests/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_subject_request.refused',
    category => 'data',
    target_type => 'data_subject_request',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at")
  );
  return to_jsonb(v_row);
end;
$$;

-- Lifts the restriction a fulfilled restriction request placed (Art. 18(3)).
-- notified_at is when the subject was told that the restriction ends; it must
-- not be in the future, so the subject always hears first. The reason says
-- which ground ended (the accuracy was verified, the objection was decided).
create or replace function "better_supabase"."lift_data_subject_restriction"(id uuid, notified_at timestamptz, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = lift_data_subject_restriction.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'restriction' or v_row."restricted_at" is null then
    raise exception 'only a fulfilled restriction request is lifted' using errcode = 'PT409', hint = 'DSAR_NOT_RESTRICTED';
  end if;
  if v_row."lifted_at" is not null then
    raise exception 'the restriction was already lifted' using errcode = 'PT409', hint = 'DSAR_LIFTED';
  end if;
  if lift_data_subject_restriction.notified_at is null or lift_data_subject_restriction.notified_at > now() then
    raise exception 'tell the subject before the restriction is lifted (Art. 18(3)) and pass when' using errcode = '22023', hint = 'DSAR_NOT_NOTIFIED';
  end if;
  if lift_data_subject_restriction.reason is null or length(trim(lift_data_subject_restriction.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "lifted_at" = now(), "lifted_by" = auth.uid(), "subject_notified_at" = lift_data_subject_restriction.notified_at, "lift_reason" = trim(lift_data_subject_restriction.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('data_subject_request.restriction_lifted', jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at"), 'data-subject-requests/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_subject_request.restriction_lifted',
    category => 'data',
    target_type => 'data_subject_request',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('requestId', v_row."id", 'organizationId', v_row."tenant_id"::text, 'kind', v_row."kind"::text, 'status', v_row."status"::text, 'dueAt', v_row."due_at")
  );
  return to_jsonb(v_row);
end;
$$;

-- Whether the subject has an active restriction of processing in the tenant:
-- a fulfilled restriction request that was not lifted. Erasure and the purges
-- of the data-lifecycle module skip the subject's rows while it holds.
create or replace function "better_supabase"."is_subject_restricted"(tenant text, subject_type text, subject_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."data_subject_requests" x
    where x."tenant_id" = better_supabase.try_column_type(is_subject_restricted.tenant, (null::"better_supabase"."data_subject_requests")."tenant_id")
      and x."subject_type" = is_subject_restricted.subject_type
      and x."subject_id" = is_subject_restricted.subject_id
      and x."restricted_at" is not null
      and x."lifted_at" is null
  )
$$;

-- The organization's requests, the nearest due date first. status filters by
-- status; open_only leaves out fulfilled and refused ones. overdue is true for
-- an open request past its due date.
create or replace function "better_supabase"."list_data_subject_requests"(tenant uuid, status text default null, open_only boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) order by x."due_at", x."id")
    from "better_supabase"."data_subject_requests" x
    where x."tenant_id" = list_data_subject_requests.tenant
      and (list_data_subject_requests.status is null or x."status" = list_data_subject_requests.status)
      and (not list_data_subject_requests.open_only or x."closed_at" is null)
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) from public, anon;
revoke execute on function "better_supabase"."verify_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."extend_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."fulfil_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."refuse_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."lift_data_subject_restriction"(uuid, timestamptz, text) from public, anon;
revoke execute on function "better_supabase"."is_subject_restricted"(text, text, text) from public, anon, authenticated;
-- The organization's data subject requests as a keyset page, the nearest due date first (ADR 1077). filters is { status, kind (each a value or a list), open (true leaves out fulfilled and refused ones), overdue (true keeps the open ones past their due date), search (subject id and requester), sort (dueAt, receivedAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_data_subject_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_data_subject_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'kind' then (x."kind"::text)::text end) as v
      from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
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
      select 1 from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueAt', 'receivedAt') then
    raise exception 'sort is one of dueAt, receivedAt' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."received_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at" <= (v_after ->> 0)::timestamptz and ((x."received_at" < (v_after ->> 0)::timestamptz) or (x."received_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."received_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_data_subject_requests"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_data_subject_requests"(uuid, jsonb) to authenticated, service_role;

-- One data subject request, or a not-found error. Needs the export permission.
create or replace function "better_supabase"."get_data_subject_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."data_subject_requests"%rowtype;
begin
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = get_data_subject_request.request_id;
  if not found then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  return to_jsonb(v_row) || jsonb_build_object('overdue', v_row."closed_at" is null and v_row."due_at" < now());
end;
$$;
revoke execute on function "better_supabase"."get_data_subject_request"(uuid) from public, anon;
grant execute on function "better_supabase"."get_data_subject_request"(uuid) to authenticated, service_role;

revoke execute on function "better_supabase"."list_data_subject_requests"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) to authenticated, service_role;
grant execute on function "better_supabase"."verify_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."extend_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."fulfil_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."refuse_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."lift_data_subject_restriction"(uuid, timestamptz, text) to authenticated, service_role;
grant execute on function "better_supabase"."is_subject_restricted"(text, text, text) to service_role;
grant execute on function "better_supabase"."list_data_subject_requests"(uuid, text, boolean) to authenticated, service_role;

-- Erases the data of the request's person across the modules' tables that
-- declare a lifecycle erase mode (ADR 0903). delete removes the rows, anonymize
-- sets the personal columns to null and keeps the row, keep leaves it. A table
-- under an active legal hold is untouched and listed under held. The request
-- must be a verified, open erasure of a record whose processing is not
-- restricted (Art. 18); fulfil_data_subject_request closes it.
create or replace function "better_supabase"."erase_data_subject"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
  v_count bigint;
  v_removed jsonb := '{}'::jsonb;
  v_blanked jsonb := '{}'::jsonb;
  v_kept jsonb := '{}'::jsonb;
  v_held jsonb := '{}'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = erase_data_subject.request_id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'erasure' then
    raise exception 'only an erasure request is executed' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = 'PT409', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."subject_type" is null then
    raise exception 'an erasure request names the record to erase' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if "better_supabase"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id") then
    raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
  end if;

  if "better_supabase"."is_held"('audit', v_row."tenant_id"::text) then
    select count(*) into v_count from "better_supabase"."data_subject_requests" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('better_supabase.data_subject_requests', v_count);
  else
    select count(*) into v_count from "better_supabase"."data_subject_requests" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
      v_kept := v_kept || jsonb_build_object('better_supabase.data_subject_requests', v_count);
  end if;

  if "better_supabase"."is_held"('personal_data', v_row."tenant_id"::text) then
    select count(*) into v_count from "better_supabase"."versions" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('better_supabase.versions', v_count);
  else
    with blank as (update "better_supabase"."versions" x set "content" = null, "storage_path" = null where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id" returning 1) select count(*) into v_count from blank;
      v_blanked := v_blanked || jsonb_build_object('better_supabase.versions', v_count);
  end if;

  if "better_supabase"."is_held"('trash', v_row."tenant_id"::text) then
    select count(*) into v_count from "better_supabase"."trash_items" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('better_supabase.trash_items', v_count);
  else
    with blank as (update "better_supabase"."trash_items" x set "title" = null where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id" returning 1) select count(*) into v_count from blank;
      v_blanked := v_blanked || jsonb_build_object('better_supabase.trash_items', v_count);
  end if;

  if "better_supabase"."is_held"('audit', v_row."tenant_id"::text) then
    select count(*) into v_count from "better_supabase"."field_changes" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('better_supabase.field_changes', v_count);
  else
    with blank as (update "better_supabase"."field_changes" x set "old_value" = null, "new_value" = null, "changed_by" = null where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id" returning 1) select count(*) into v_count from blank;
      v_blanked := v_blanked || jsonb_build_object('better_supabase.field_changes', v_count);
  end if;

  if "better_supabase"."is_held"('personal_data', v_row."tenant_id"::text) then
    select count(*) into v_count from "better_supabase"."consents" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('better_supabase.consents', v_count);
  else
    with blank as (update "better_supabase"."consents" x set "grantor_id" = null, "withdrawn_reason" = null, "signature_id" = null where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id" returning 1) select count(*) into v_count from blank;
      v_blanked := v_blanked || jsonb_build_object('better_supabase.consents', v_count);
  end if;

  if "better_supabase"."is_held"('personal_data', v_row."tenant_id"::text) then
    select count(*) into v_count from "better_supabase"."consent_signals" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('better_supabase.consent_signals', v_count);
  else
    with gone as (delete from "better_supabase"."consent_signals" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id" returning 1) select count(*) into v_count from gone;
      v_removed := v_removed || jsonb_build_object('better_supabase.consent_signals', v_count);
  end if;
  perform "better_supabase"."fiscal_stamp"(v_row."tenant_id"::text);
  if "better_supabase"."is_held"('fiscal', v_row."tenant_id"::text) then
    select count(*) into v_count from "better_supabase"."invoices" x where x."tenant_id"::text = v_row."tenant_id"::text and ((x."company_type" = v_row."subject_type" and x."company_id"::text = v_row."subject_id"::text) or (x."contact_type" = v_row."subject_type" and x."contact_id"::text = v_row."subject_id"::text));
    v_held := v_held || jsonb_build_object('better_supabase.invoices', v_count);
  else
    with blank as (update "better_supabase"."invoices" x set "buyer" = null, "note" = null where x."tenant_id"::text = v_row."tenant_id"::text and ((x."company_type" = v_row."subject_type" and x."company_id"::text = v_row."subject_id"::text) or (x."contact_type" = v_row."subject_type" and x."contact_id"::text = v_row."subject_id"::text)) and x."issued_on" is not null returning 1) select count(*) into v_count from blank;
      v_blanked := v_blanked || jsonb_build_object('better_supabase.invoices', v_count);
    with gone as (delete from "better_supabase"."invoices" x where x."tenant_id"::text = v_row."tenant_id"::text and ((x."company_type" = v_row."subject_type" and x."company_id"::text = v_row."subject_id"::text) or (x."contact_type" = v_row."subject_type" and x."contact_id"::text = v_row."subject_id"::text)) and not (x."issued_on" is not null) returning 1) select count(*) into v_count from gone;
    v_removed := v_removed || jsonb_build_object('better_supabase.invoices', v_count);
  end if;
  return jsonb_build_object('removed', v_removed, 'blanked', v_blanked, 'kept', v_kept, 'held', v_held);
end;
$$;

revoke execute on function "better_supabase"."erase_data_subject"(uuid) from public, anon;
grant execute on function "better_supabase"."erase_data_subject"(uuid) to authenticated, service_role;



-- The tables a restore may write, from the same list an export reads. Each
-- entry: name, tenantColumn, columns (writable and not omitted from exports),
-- keyColumns (the primary key without the tenant column) and references (the
-- listed tables its foreign keys point at).
create or replace function "better_supabase"."data_restore_tables"()
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  return (
  with listed as (
    select t.name, t.tbl, t.col, t.omit, to_regclass(t.tbl) as oid
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = 'organization' and t.exported and to_regclass(t.tbl) is not null
      and t.name not in (
        select b.value ->> 'name'
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') b
        where b.value ->> 'restore' = 'false'
      )
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', l.name,
    'tenantColumn', l.col,
    'columns', (
      select coalesce(jsonb_agg(a.attname order by a.attnum), '[]'::jsonb)
      from pg_catalog.pg_attribute a
      where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped
        and a.attgenerated = '' and a.attidentity <> 'a'
        and a.attname <> all (coalesce(l.omit, '{}'))
    ),
    'keyColumns', (
      select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
      join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
      where c.conrelid = l.oid and c.contype = 'p' and a.attname <> l.col
    ),
    'references', (
      select coalesce(jsonb_agg(distinct o.name), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      join listed o on o.oid = c.confrelid
      where c.conrelid = l.oid and c.contype = 'f' and c.confrelid <> c.conrelid
    )
  ) order by l.name), '[]'::jsonb)
  from listed l
  );
end
$$;
revoke execute on function "better_supabase"."data_restore_tables"() from public, anon, authenticated;
grant execute on function "better_supabase"."data_restore_tables"() to service_role;

-- The write function of the data_lifecycle_row import target: item.data is
-- { table, row }. The row goes into the importing organization (its tenant
-- column is replaced) and updates the row with the same primary key, unless
-- that row belongs to another organization.
create or replace function "better_supabase"."restore_data_row"(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text := item #>> '{data,table}';
  v_row jsonb := item #> '{data,row}';
  v_tenant text := item ->> 'tenant';
  v_table jsonb;
  v_tbl text;
  v_tenant_col text;
  v_columns text[];
  v_keys text[];
  v_given text[];
  v_cols text[];
  v_pk text[];
  v_sets text[];
  v_sql text;
  v_count bigint;
  v_creator uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role restores data' using errcode = '42501', hint = 'DATA_RESTORE_FORBIDDEN';
  end if;
  select r."created_by"::uuid into v_creator
  from "better_supabase"."import_runs" r where r."id" = restore_data_row.run;
  if not found then
    raise exception 'a restore runs inside an import run' using errcode = '42501', hint = 'DATA_RESTORE_FORBIDDEN';
  end if;
  if v_creator is not null and coalesce(better_supabase.can_user(v_creator, 'tenant', v_tenant::uuid, 'organization.delete'), false) is false then
    raise exception 'the run''s creator can''t restore this organization' using errcode = '42501', hint = 'DATA_RESTORE_FORBIDDEN';
  end if;
  if v_name is null or jsonb_typeof(v_row) is distinct from 'object' then
    raise exception 'an item needs data.table and a data.row object' using errcode = '22023', hint = 'DATA_RESTORE_ROW_INVALID';
  end if;
  select x.value into v_table
  from jsonb_array_elements("better_supabase"."data_restore_tables"()) x
  where x.value ->> 'name' = v_name;
  if v_table is null then
    raise exception 'The restore has no table %', v_name using errcode = '22023', hint = 'DATA_RESTORE_TABLE';
  end if;
  select t.tbl into v_tbl from "better_supabase"."data_lifecycle_tables"() t
  where t.subject = 'organization' and t.name = v_name and t.exported;
  v_tenant_col := v_table ->> 'tenantColumn';
  select coalesce(array_agg(c.value), '{}') into v_columns from jsonb_array_elements_text(v_table -> 'columns') c;
  select coalesce(array_agg(c.value), '{}') into v_keys from jsonb_array_elements_text(v_table -> 'keyColumns') c;
  select coalesce(array_agg(k.key), '{}') into v_given from jsonb_object_keys(v_row) k(key);
  if exists (select 1 from unnest(v_given) g where g <> all (v_columns)) then
    raise exception 'The table % has no column %', v_name, (select g from unnest(v_given) g where g <> all (v_columns) limit 1) using errcode = '22023', hint = 'DATA_RESTORE_COLUMN';
  end if;

  select array_agg(distinct c) into v_cols from unnest(v_given || array[v_tenant_col]) c;
  v_row := v_row || pg_catalog.jsonb_build_object(v_tenant_col, v_tenant);
  v_pk := v_keys || case when v_tenant_col = any (
    select a.attname from pg_catalog.pg_constraint c
    cross join lateral unnest(c.conkey) k(attnum)
    join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
    where c.conrelid = to_regclass(v_tbl) and c.contype = 'p'
  ) then array[v_tenant_col] else '{}'::text[] end;

  v_sql := pg_catalog.format(
    'insert into %s as t (%s) select %s from jsonb_populate_record(null::%s, $1) r',
    v_tbl,
    (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_cols) c),
    (select string_agg(pg_catalog.format('r.%I', c), ', ') from unnest(v_cols) c),
    v_tbl
  );
  if cardinality(v_pk) > 0 then
    select array_agg(pg_catalog.format('%I = excluded.%I', c, c)) into v_sets
    from unnest(v_cols) c where c <> all (v_pk);
    v_sql := v_sql || pg_catalog.format(
      ' on conflict ' || '(%s) do update set %s where t.%I::text = excluded.%I::text',
      (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_pk) c),
      coalesce(array_to_string(v_sets, ', '), pg_catalog.format('%I = excluded.%I', v_pk[1], v_pk[1])),
      v_tenant_col, v_tenant_col
    );
  end if;
  execute v_sql using v_row;
  get diagnostics v_count = row_count;
  if v_count = 0 then
    raise exception 'The row of % belongs to another organization', v_name using errcode = '23505', hint = 'DATA_RESTORE_ROW_CONFLICT';
  end if;
  return pg_catalog.jsonb_build_object('subjectId', item ->> 'key', 'subjectType', 'data_lifecycle_row');
end;
$$;
revoke execute on function "better_supabase"."restore_data_row"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."restore_data_row"(uuid, jsonb, text) to service_role;



-- Every installed block's manifest (block_manifest_<block>), the blocks others
-- reference first. A block adds or drops its own function, so this one never
-- changes with the installed blocks.
create or replace function better_supabase.block_manifests()
returns table (block text, manifest jsonb)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_fn record;
  v_manifest jsonb;
  v_manifests jsonb[] := '{}';
begin
  for v_fn in
    select p.proname as name, p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure('better_supabase.block_manifests()')) as own
    from pg_catalog.pg_proc p
    where p.pronamespace = 'better_supabase'::regnamespace
      and p.proname like 'block\_manifest\_%'
      and p.pronargs = 0
  loop
    -- Leaving one out would leave its tables out of an export or the purge.
    if not v_fn.own then
      raise exception 'better_supabase.% has another owner than block_manifests', v_fn.name
        using errcode = '42501', hint = 'LIFECYCLE_MANIFEST_OWNER';
    end if;
    execute pg_catalog.format('select better_supabase.%I()', v_fn.name) into v_manifest;
    -- An array grows in place; one jsonb document is copied on every append.
    v_manifests := v_manifests || v_manifest;
  end loop;
  return query
    select s.value ->> 'block', s.value
    from unnest(v_manifests) as s(value)
    order by (s.value ->> 'level')::integer, s.value ->> 'block';
end;
$$;
revoke execute on function better_supabase.block_manifests() from public, anon, authenticated;
grant execute on function better_supabase.block_manifests() to service_role;

-- What an export reads and the purge clears: subject, display name,
-- quoted table, column and whether the purge deletes it.

create or replace function "better_supabase"."data_lifecycle_tables"()
returns table (subject text, name text, tbl text, col text, purge boolean, omit text[], exported boolean)
language sql
stable
set search_path = ''
as $$
  select m.* from (
    select k.subject, t.value ->> 'name', t.value ->> 'table', t.value ->> k.key,
      coalesce((t.value ->> 'purge')::boolean, true),
      array(select jsonb_array_elements_text(t.value -> 'omit')),
      coalesce((t.value ->> 'export')::boolean, true)
    from (values (1, 'user', 'user'), (2, 'organization', 'tenant')) as k(n, subject, key)
    cross join better_supabase.block_manifests() with ordinality as s(block, manifest, n)
    cross join lateral jsonb_array_elements(s.manifest -> 'tables') with ordinality as t(value, n)
    where t.value ? k.key
    order by k.n, s.n, t.n
  ) as m(subject, name, tbl, col, purge, omit, exported)
$$;

-- The credential_ref columns of module tables: display name, quoted table,
-- column and the user column a ref is revoked for (null for the app).

create or replace function "better_supabase"."data_lifecycle_credentials"()
returns table (name text, tbl text, col text, user_col text)
language sql
stable
set search_path = ''
as $$
  select t.value ->> 'name', t.value ->> 'table', c.value ->> 'column', c.value ->> 'user'
  from better_supabase.block_manifests() s,
    jsonb_array_elements(s.manifest -> 'tables') t,
    jsonb_array_elements(t.value -> 'credentials') c
$$;

-- The credential_refs in the rows a due purge deletes (service role), for
-- the purger to revoke through its CredentialProvider first. in_tenant is
-- false for a ref that doesn't carry the organization; those stay unrevoked.
create or replace function "better_supabase"."organization_credential_refs"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_entry record;
  v_type text;
  v_refs jsonb;
  v_all jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."organization_deletions" x
    where x."tenant_id" = organization_credential_refs.tenant and x."cancelled_at" is null
      and x."purged_at" is null and x."purge_at" <= now()
  ) then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = organization_credential_refs.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  for v_entry in
    select c.name, c.tbl, c.col, c.user_col, t.col as tenant_col
    from "better_supabase"."data_lifecycle_credentials"() c
    join "better_supabase"."data_lifecycle_tables"() t on t.subject = 'organization' and t.name = c.name and t.purge
    -- A text column (payment_accounts) holds the name of a credential, not a ref.
    join pg_catalog.pg_attribute r on r.attrelid = to_regclass(c.tbl) and r.attname = c.col
      and r.atttypid = 'pg_catalog.jsonb'::regtype and not r.attisdropped
    order by c.name, c.col
  loop
    select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
    from pg_catalog.pg_attribute a
    where a.attrelid = to_regclass(v_entry.tbl) and a.attname = v_entry.tenant_col and not a.attisdropped;
    execute format(
      'select coalesce(jsonb_agg(jsonb_build_object(''table'', $2, ''column'', $3, ''ref'', r.ref, ''user_id'', r.user_id, ''in_tenant'', not (jsonb_typeof(r.ref -> ''tenant'') is distinct from ''string'' or (r.ref ->> ''tenant'') is distinct from ($1)::text))), ''[]''::jsonb)
       from (select t.%I as ref, %s as user_id from %s t where t.%I = $1::%s) r
       where jsonb_typeof(r.ref) = ''object''',
      v_entry.col,
      case when v_entry.user_col is null then 'null::text' else format('t.%I::text', v_entry.user_col) end,
      v_entry.tbl, v_entry.tenant_col, v_type
    ) into v_refs
    using organization_credential_refs.tenant::text, v_entry.name, v_entry.col;
    v_all := v_all || v_refs;
  end loop;
  return v_all;
end;
$$;
revoke execute on function "better_supabase"."data_lifecycle_credentials"() from public, anon, authenticated;
revoke execute on function "better_supabase"."organization_credential_refs"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_lifecycle_credentials"() to service_role;
grant execute on function "better_supabase"."organization_credential_refs"(uuid) to service_role;

create or replace function "better_supabase"."data_export_object_allowed"(path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  -- Files sit under <export id>/, so the primary key finds the one export.
  select exists (
    select 1 from "better_supabase"."data_exports" x
    where x."id" = case when split_part(path, '/', 1) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then split_part(path, '/', 1)::uuid end
      and x."bucket" = 'data-exports'
      and x."status" = 'ready'
      and (x."expires_at" is null or x."expires_at" > now())
      and path = any (x."files")
      and (x."requested_by" = auth.uid() or (x."tenant_id" is not null and coalesce(better_supabase.can('tenant', x."tenant_id", 'data_lifecycle.export'), false)))
  )
$$;
revoke execute on function "better_supabase"."data_export_object_allowed"(text) from public, anon;
grant execute on function "better_supabase"."data_export_object_allowed"(text) to authenticated, service_role;

create policy bsb_data_exports_select on storage.objects
  for select to authenticated
  using (bucket_id = 'data-exports' and "better_supabase"."data_export_object_allowed"(name));

-- The caller's own data (subject 'user') or a tenant's (needs the export
-- permission). An open export for the same subject is returned instead
-- of a second one.
create or replace function "better_supabase"."request_data_export"(subject text default 'user', tenant uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_data_export.subject = 'organization' then
    if request_data_export.tenant is null or not coalesce(better_supabase.can('tenant', request_data_export.tenant, 'data_lifecycle.export'), false) then
      raise exception 'You may not export this organization''s data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
    end if;
    select * into v_row from "better_supabase"."data_exports" x where x."tenant_id" = request_data_export.tenant and x."subject" = 'organization' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "better_supabase"."data_exports" ("subject", "tenant_id") values ('organization', request_data_export.tenant) returning * into v_row;
      perform "better_supabase".emit_event('data_export.requested', jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"), 'data-exports/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_export.requested',
    category => 'data',
    target_type => 'data_export',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id")
  );
    end if;
  elsif request_data_export.subject = 'user' then
    select * into v_row from "better_supabase"."data_exports" x where x."user_id" = auth.uid() and x."subject" = 'user' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "better_supabase"."data_exports" ("subject", "user_id") values ('user', auth.uid()) returning * into v_row;
      perform "better_supabase".emit_event('data_export.requested', jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"), 'data-exports/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_export.requested',
    category => 'data',
    target_type => 'data_export',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id")
  );
    end if;
  else
    raise exception 'subject must be user or organization' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- A record export's rows, from request_subject_export until the export job
-- writes them: parts maps each file name to its rows.
create table "better_supabase"."data_export_contents" (
  "export_id" uuid primary key references "better_supabase"."data_exports" ("id") on delete cascade,
  "parts" jsonb not null default '{}'::jsonb
);
alter table "better_supabase"."data_export_contents" enable row level security;
revoke all on "better_supabase"."data_export_contents" from public, anon, authenticated;
grant all on "better_supabase"."data_export_contents" to service_role;

-- One record's data (subject 'record'): its own row, decrypted through its
-- table's reveal function as the caller, and every installed module's rows
-- attached to it. A record type with an export action needs it; any other
-- needs the export permission in the record's tenant or the record's manage
-- action, and the record's read action when the type has one. Columns the
-- exports leave out and credential columns stay out of the record's row. An
-- open export of the record by the caller is returned instead of a second one.
create or replace function "better_supabase"."request_subject_export"(subject_type text, subject_id text, format text default 'ndjson')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
  v_tenant uuid;
  v_record jsonb;
  v_name text;
  v_reveal text;
  v_reveal_schema text;
  v_proc text;
  v_arg text;
  v_sealed text[];
  v_plain jsonb;
  v_entry record;
  v_rows jsonb;
  v_fields jsonb;
  v_parts jsonb := '{}'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_subject_export.format is null or request_subject_export.format not in ('ndjson', 'csv') then
    raise exception 'format must be ndjson or csv' using errcode = '22023', hint = 'DATA_EXPORT_FORMAT';
  end if;
  raise exception 'No record type can be exported' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  if v_record is null or not ((v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'data_lifecycle.export'), false))) then
    raise exception 'You may not export this record' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x
  where x."subject" = 'record' and x."subject_type" = request_subject_export.subject_type
    and x."subject_id" = request_subject_export.subject_id and x."requested_by" = auth.uid()
    and x."status" in ('pending', 'running');
  if v_row."id" is not null then
    return to_jsonb(v_row);
  end if;
  -- Only the owner's reveal function, so one another role created never runs
  -- with this function's rights.
  select pg_catalog.format('%I.%I', n.nspname, p.proname), pg_catalog.format_type(p.proargtypes[0], null),
    array(select a.name from unnest(p.proargnames, p.proargmodes::text[]) with ordinality a(name, mode, n)
      where a.mode = 't' order by a.n offset 1)
  into v_proc, v_arg, v_sealed
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = v_reveal_schema and p.proname = v_reveal and p.pronargs = 1
    and p.proowner = (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user)
  limit 1;
  -- The stored ciphertext never leaves: a caller the reveal returns no row
  -- for gets the record without its encrypted columns.
  if v_proc is not null then
    execute format('select to_jsonb(r.*) from %s(array[$1]::%s) r', v_proc, v_arg) into v_plain
    using request_subject_export.subject_id;
    v_record := (v_record - coalesce(v_sealed, '{}'::text[])) || coalesce(v_plain, '{}'::jsonb);
  end if;
  v_record := v_record
    - array(select o from "better_supabase"."data_lifecycle_tables"() t, unnest(t.omit) o where t.name = v_name)
    - array(select jsonb_array_elements_text(t.value -> 'omit')
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
        where t.value ->> 'name' = v_name)
    - array(select k from jsonb_object_keys(v_record) k where k ~* 'token|secret|_hash|password|api_key|license_key');
  v_parts := jsonb_build_object(v_name, jsonb_build_array(v_record));
  for v_entry in
    select t.value ->> 'name' as name, t.value ->> 'table' as tbl, t.value -> 'record' as rec,
      array(select jsonb_array_elements_text(t.value -> 'omit')) as omit
    from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
    where t.value ? 'record' and to_regclass(t.value ->> 'table') is not null
      and t.value ->> 'name' <> 'better_supabase.field_values'
  loop
    execute pg_catalog.format(
      'select coalesce(jsonb_agg((to_jsonb(t.*) - $1) order by t.ctid), ''[]''::jsonb) from %s t where t.%I::text = $2 and t.%I::text = $3%s',
      v_entry.tbl, v_entry.rec ->> 'type', v_entry.rec ->> 'id',
      case when v_entry.rec ? 'tenant' then pg_catalog.format(' and ($4 is null or t.%I::text = $4)', v_entry.rec ->> 'tenant') else '' end
    ) into v_rows
    using v_entry.omit, request_subject_export.subject_type, request_subject_export.subject_id, v_tenant::text;
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object(v_entry.name, v_rows);
    end if;
  end loop;
  if v_tenant is not null then
    v_fields := coalesce("better_supabase"."get_field_values"(v_tenant, request_subject_export.subject_type, request_subject_export.subject_id), '[]'::jsonb);
    select coalesce(jsonb_agg(((to_jsonb(t.*)) || jsonb_build_object('value_text', f.value ->> 'text')) order by t.ctid), '[]'::jsonb) into v_rows
    from "better_supabase"."field_values" t
    join jsonb_array_elements(v_fields) f on f.value ->> 'id' = t."id"::text
    where t."subject_type"::text = request_subject_export.subject_type and t."subject_id"::text = request_subject_export.subject_id and t."tenant_id"::text = v_tenant::text;
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object('better_supabase.field_values', v_rows);
    end if;
  end if;
  insert into "better_supabase"."data_exports" ("subject", "tenant_id", "subject_type", "subject_id", "format")
  values ('record', v_tenant, request_subject_export.subject_type, request_subject_export.subject_id, request_subject_export.format)
  returning * into v_row;
  insert into "better_supabase"."data_export_contents" ("export_id", "parts") values (v_row."id", v_parts);
  perform "better_supabase".emit_event('data_export.requested', jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id"), 'data-exports/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_export.requested',
    category => 'data',
    target_type => 'data_export',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id")
  );
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."request_subject_export"(text, text, text) from public, anon;
grant execute on function "better_supabase"."request_subject_export"(text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_data_exports"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."requested_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."data_exports" x
  where case when list_data_exports.tenant is null
    then (x."subject" = 'user' and x."user_id" = auth.uid()) or (x."subject" = 'record' and x."tenant_id" is null and x."requested_by" = auth.uid())
    else x."tenant_id" = list_data_exports.tenant
  end
$$;

create or replace function "better_supabase"."get_data_export"(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x.*) from "better_supabase"."data_exports" x where x."id" = get_data_export.id
$$;

-- Starts a pending (or failed) export and returns it with the tables to
-- read (service role).
create or replace function "better_supabase"."claim_data_export"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'running', "error" = null
  where x."id" = claim_data_export.id and x."status" in ('pending', 'failed')
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  return to_jsonb(v_row) || jsonb_build_object('tables', case when v_row."subject"::text = 'record' then (select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb)
      from "better_supabase"."data_export_contents" c, jsonb_object_keys(c."parts") k(key)
      where c."export_id" = v_row."id") else (
    select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb)
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
  ) end);
end;
$$;

-- A page of the subject's rows in one table, after the ctid `after`
-- (service role): { rows, after }, with after null on the last page.
create or replace function "better_supabase"."data_export_rows"(id uuid, table_name text, after text default null, page_size integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
  v_table record;
  v_type text;
  v_rows jsonb;
  v_after text;
  v_offset integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_rows.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  if v_row."subject"::text = 'record' then
    select c."parts" -> data_export_rows.table_name into v_rows
    from "better_supabase"."data_export_contents" c where c."export_id" = v_row."id";
    if v_rows is null or jsonb_typeof(v_rows) <> 'array' then
      raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
    end if;
    v_offset := coalesce(nullif(data_export_rows.after, '')::integer, 0);
    return jsonb_build_object(
      'rows', (select coalesce(jsonb_agg(r.value order by r.n), '[]'::jsonb)
        from jsonb_array_elements(v_rows) with ordinality r(value, n)
        where r.n > v_offset and r.n <= v_offset + greatest(1, least(data_export_rows.page_size, 10000))),
      'after', case when v_offset + greatest(1, least(data_export_rows.page_size, 10000)) < jsonb_array_length(v_rows) then (v_offset + greatest(1, least(data_export_rows.page_size, 10000)))::text end
    );
  end if;
  select * into v_table from "better_supabase"."data_lifecycle_tables"() t
  where t.subject = v_row."subject" and t.name = data_export_rows.table_name and t.exported;
  if v_table.tbl is null or to_regclass(v_table.tbl) is null then
    raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
  end if;
  select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
  from pg_catalog.pg_attribute a
  where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
  execute format(
    'select coalesce(jsonb_agg((to_jsonb(p.*) - ''_ctid'') - $4::text[] order by p._ctid), ''[]''::jsonb), max(p._ctid)::text, count(*)
     from (select t.ctid as _ctid, t.* from %s t where t.%I = $1::%s and ($2::tid is null or t.ctid > $2::tid) order by t.ctid limit $3) p',
    v_table.tbl, v_table.col, v_type
  ) into v_rows, v_after
  using case when v_row."subject" = 'user' then v_row."user_id"::text else v_row."tenant_id"::text end,
    data_export_rows.after, greatest(1, least(data_export_rows.page_size, 10000)), coalesce(v_table.omit, '{}');
  return jsonb_build_object(
    'rows', v_rows,
    'after', case when jsonb_array_length(v_rows) < greatest(1, least(data_export_rows.page_size, 10000)) then null else v_after end
  );
end;
$$;


-- The columns of a running export's tables (service role). Each entry: name,
-- columns (name, type, nullable and the labels of an enum, without the omitted
-- ones), keyColumns (the primary key) and references (its foreign keys to other
-- exported tables). A record export has no tables of its own, so its list is
-- empty.
create or replace function "better_supabase"."data_export_columns"(id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_columns.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  return (
    with listed as (
      select t.name, coalesce(t.omit, '{}') as omit, to_regclass(t.tbl) as oid
      from "better_supabase"."data_lifecycle_tables"() t
      where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'name', l.name,
      'columns', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'name', a.attname,
          'type', pg_catalog.format_type(b.oid, null),
          'nullable', not (a.attnotnull or t.typnotnull),
          'values', (
            select jsonb_agg(v.enumlabel order by v.enumsortorder)
            from pg_catalog.pg_enum v where v.enumtypid in (b.oid, b.typelem)
          )
        ) order by a.attnum), '[]'::jsonb)
        from pg_catalog.pg_attribute a
        join pg_catalog.pg_type t on t.oid = a.atttypid
        join pg_catalog.pg_type b on b.oid = case when t.typtype = 'd' then t.typbasetype else t.oid end
        where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped and a.attname <> all (l.omit)
      ),
      'keyColumns', (
        select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
        join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
        where c.conrelid = l.oid and c.contype = 'p'
      ),
      'references', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'table', o.name,
          'columns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.conkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
          ),
          'targetColumns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.confkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.confrelid and a.attnum = k.attnum
          )
        ) order by c.conname), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        join listed o on o.oid = c.confrelid
        where c.conrelid = l.oid and c.contype = 'f' and c.conparentid = 0
      )
    ) order by l.name), '[]'::jsonb)
    from listed l
  );
end;
$$;
revoke execute on function "better_supabase"."data_export_columns"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_export_columns"(uuid) to service_role;

create or replace function "better_supabase"."complete_data_export"(id uuid, files text[])
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'ready', "files" = complete_data_export.files,
    "completed_at" = now(), "expires_at" = now() + '7 days'::interval
  where x."id" = complete_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  delete from "better_supabase"."data_export_contents" c where c."export_id" = v_row."id";
  perform "better_supabase".emit_event('data_export.completed', jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'files', to_jsonb(v_row."files"), 'expiresAt', v_row."expires_at"), 'data-exports/' || v_row."id"::text, (v_row."tenant_id")::text, 'data_export.completed:' || v_row."id"::text || ':' || v_row."completed_at"::text, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_export.completed',
    category => 'data',
    target_type => 'data_export',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'files', to_jsonb(v_row."files"), 'expiresAt', v_row."expires_at"),
    idempotency_key => 'data_export.completed:' || v_row."id"::text || ':' || v_row."completed_at"::text
  );
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."fail_data_export"(id uuid, error text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'failed', "error" = fail_data_export.error, "completed_at" = now()
  where x."id" = fail_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  perform "better_supabase".emit_event('data_export.failed', jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'error', v_row."error"), 'data-exports/' || v_row."id"::text, (v_row."tenant_id")::text, 'data_export.failed:' || v_row."id"::text || ':' || v_row."completed_at"::text, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'data_export.failed',
    category => 'data',
    target_type => 'data_export',
    record_id => v_row."id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('exportId', v_row."id", 'subject', v_row."subject", 'organizationId', v_row."tenant_id"::text, 'userId', v_row."user_id", 'requestedBy', v_row."requested_by", 'subjectType', v_row."subject_type", 'subjectId', v_row."subject_id", 'error', v_row."error"),
    idempotency_key => 'data_export.failed:' || v_row."id"::text || ':' || v_row."completed_at"::text
  );
  return to_jsonb(v_row);
end;
$$;

-- Schedules the purge after the grace period and disables the tenant.
-- Needs the delete permission; requesting again moves the purge date.
create or replace function "better_supabase"."request_organization_deletion"(tenant uuid, grace interval default '30 days'::interval)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
  v_disabled boolean;
  v_disabled_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', request_organization_deletion.tenant, 'organization.delete'), false) then
    raise exception 'You may not delete this organization' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if request_organization_deletion.grace < interval '0' then
    raise exception 'grace must not be negative' using errcode = '22023', hint = 'ORGANIZATION_DELETION_GRACE';
  end if;
  if exists (select 1 from "better_supabase"."organization_deletions" x where x."tenant_id" = request_organization_deletion.tenant and x."purged_at" is not null) then
    raise exception 'The organization was already purged' using errcode = 'P0002', hint = 'ORGANIZATION_PURGED';
  end if;
  select "disabled_at" is not null into v_disabled from "better_supabase"."organizations" where "id" = request_organization_deletion.tenant;
  update "better_supabase"."organizations" set "disabled_at" = coalesce("disabled_at", now()) where "id" = request_organization_deletion.tenant
  returning "disabled_at" into v_disabled_at;
  insert into "better_supabase"."organization_deletions" as x ("tenant_id", "requested_by", "purge_at", "previously_disabled", "disabled_at")
  values (request_organization_deletion.tenant, auth.uid(), now() + request_organization_deletion.grace, coalesce(v_disabled, false), v_disabled_at)
  on conflict ("tenant_id") do update set
    "requested_by" = excluded."requested_by",
    "requested_at" = now(),
    "purge_at" = excluded."purge_at",
    "previously_disabled" = case when x."cancelled_at" is null then x."previously_disabled" else excluded."previously_disabled" end,
    "disabled_at" = case when x."cancelled_at" is null then x."disabled_at" else excluded."disabled_at" end,
    "cancelled_at" = null
  returning * into v_row;
  perform "better_supabase".emit_event('organization.deletion_requested', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'userId', auth.uid(), 'purgeAfter', v_row."purge_at"), 'organizations/' || v_row."tenant_id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'organization.deletion_requested',
    category => 'data',
    target_type => 'organization',
    record_id => v_row."tenant_id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'userId', auth.uid(), 'purgeAfter', v_row."purge_at")
  );
  return to_jsonb(v_row);
end;
$$;

-- The requester, a member holding the cancelDelete permission or the service
-- role cancels a pending purge. The tenant is disabled meanwhile, so this
-- asks member_can_while_deleting, which skips the disabled-tenant check.
create or replace function "better_supabase"."cancel_organization_deletion"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."tenant_id" = cancel_organization_deletion.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."requested_by" = auth.uid(), false) or coalesce(better_supabase.member_can_while_deleting(auth.uid(), cancel_organization_deletion.tenant, 'organization.delete'), false)) then
    raise exception 'You may not cancel this deletion' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  update "better_supabase"."organization_deletions" x set "cancelled_at" = now()
  where x."tenant_id" = v_row."tenant_id"
  returning * into v_row;
  if not v_row."previously_disabled" then
    update "better_supabase"."organizations" set "disabled_at" = null where "id" = cancel_organization_deletion.tenant
      and (v_row."disabled_at" is null or "disabled_at" = v_row."disabled_at");
  end if;
  perform "better_supabase".emit_event('organization.deletion_cancelled', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'userId', auth.uid(), 'purgeAfter', v_row."purge_at"), 'organizations/' || v_row."tenant_id"::text, (v_row."tenant_id")::text, null, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'organization.deletion_cancelled',
    category => 'data',
    target_type => 'organization',
    record_id => v_row."tenant_id"::text,
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'userId', auth.uid(), 'purgeAfter', v_row."purge_at")
  );
  return to_jsonb(v_row);
end;
$$;

-- The pending deletion, for the organization's members.
create or replace function "better_supabase"."organization_deletion"(tenant uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select to_jsonb(x.*) from "better_supabase"."organization_deletions" x
  where x."tenant_id" = organization_deletion.tenant
    and x."cancelled_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = organization_deletion.tenant and mm."user_id" = auth.uid()))
$$;

-- The pending deletions of several organizations in one call, for their
-- members. A list page reads every organization the caller belongs to without
-- one round trip per organization. At most 1000 organizations per call. It runs
-- as the caller and asks organization_deletion for each one, which keeps that
-- function's membership check.
create or replace function "better_supabase"."organization_deletions_of"(tenants uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.deletion), '[]'::jsonb)
  from unnest(organization_deletions_of.tenants[1:1000]) as t(tenant)
  cross join lateral (select "better_supabase"."organization_deletion"(t.tenant) as deletion) x
  where x.deletion is not null
$$;

create or replace function "better_supabase"."due_organization_deletions"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."purge_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."organization_deletions" y
    where y."purge_at" <= now() and y."cancelled_at" is null and y."purged_at" is null
    order by y."purge_at"
    limit greatest(1, least(due_organization_deletions.max_rows, 1000))
  ) x
$$;

-- Deletes a due organization's rows (service role): the app's
-- on_organization_purge(tenant) hook first, then each purged table, then
-- the organization. Returns { organizationId, deleted: { table: rows } }.
create or replace function "better_supabase"."purge_organization"(tenant uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
  v_table record;
  v_type text;
  v_count bigint;
  v_deleted jsonb := '{}'::jsonb;
  v_pending text[];
  v_tables jsonb;
  v_left text[];
  v_name text;
  v_pass integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."tenant_id" = purge_organization.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null or v_row."purge_at" > now() then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = purge_organization.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  -- Held fiscal rows move to the archive before anything is deleted.
  perform "better_supabase"."archive_fiscal_rows"(purge_organization.tenant::text);
  declare
    v_hook regprocedure := to_regprocedure('"public"."on_organization_purge"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using purge_organization.tenant;
    end if;
  end;
  -- Tables go in reverse order; a table whose rows another table still
  -- references (a restricting foreign key) waits for a later pass.
  select coalesce(array_agg(t.name order by t.n desc), '{}'),
    coalesce(jsonb_object_agg(t.name, jsonb_build_object('tbl', t.tbl, 'col', t.col) order by t.n desc), '{}'::jsonb)
  into v_pending, v_tables
  from "better_supabase"."data_lifecycle_tables"() with ordinality as t(subject, name, tbl, col, purge, omit, exported, n)
  where t.subject = 'organization' and t.purge and to_regclass(t.tbl) is not null
      and to_regclass(t.tbl) <> to_regclass('"better_supabase"."organization_deletions"') and to_regclass(t.tbl) is distinct from to_regclass('"better_supabase"."organizations"');
  perform set_config('better_supabase.purge_tenant', purge_organization.tenant::text, true);
  for v_pass in 1..10 loop
    exit when cardinality(v_pending) = 0;
    v_left := '{}';
    foreach v_name in array v_pending loop
      select x.tbl, x.col into v_table from jsonb_to_record(v_tables -> v_name) as x(tbl text, col text);
      select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
      begin
        execute format('delete from %s t where t.%I = $1::%s', v_table.tbl, v_table.col, v_type)
          using purge_organization.tenant::text;
        get diagnostics v_count = row_count;
        v_deleted := v_deleted || jsonb_build_object(v_name, coalesce((v_deleted ->> v_name)::bigint, 0) + v_count);
      exception when foreign_key_violation or restrict_violation or check_violation then
        -- Another table's rows still point here (or a set null action breaks
        -- a check on them): try again after the other tables.
        v_left := v_left || v_name;
      end;
    end loop;
    if v_left = v_pending then
      raise exception 'Rows in % still have references the purge does not delete', array_to_string(v_left, ', ')
        using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
    end if;
    v_pending := v_left;
  end loop;
  perform set_config('better_supabase.purge_tenant', '', true);
  update "better_supabase"."organization_deletions" x set "purged_at" = now() where x."tenant_id" = v_row."tenant_id" returning * into v_row;
  begin
    delete from "better_supabase"."organizations" where "id" = purge_organization.tenant;
  exception when foreign_key_violation or restrict_violation then
    raise exception 'Rows still reference the organization: %', sqlerrm
      using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
  end;
  perform "better_supabase".emit_event('organization.purged', jsonb_build_object('organizationId', v_row."tenant_id"::text, 'userId', null::uuid, 'purgeAfter', v_row."purge_at"), 'organizations/' || v_row."tenant_id"::text, (null)::text, 'organization.purged:' || v_row."tenant_id"::text, 'better-supabase/data-lifecycle');
  perform better_supabase.audit_event(
    event_type => 'organization.purged',
    category => 'data',
    target_type => 'organization',
    record_id => v_row."tenant_id"::text,
    tenant => (null)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id"::text, 'userId', null::uuid, 'purgeAfter', v_row."purge_at"),
    idempotency_key => 'organization.purged:' || v_row."tenant_id"::text
  );
  return jsonb_build_object('organizationId', v_row."tenant_id"::text, 'deleted', v_deleted);
end;
$$;

-- Exports past expires_at, oldest first, with their files, for the purger to
-- remove from Storage before forget_data_exports drops the rows.
create or replace function "better_supabase"."expired_data_exports"(max_rows integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'bucket', x."bucket", 'files', to_jsonb(x."files")) order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."data_exports" y
    where y."expires_at" < now()
    order by y."expires_at"
    limit greatest(1, least(coalesce(max_rows, 100), 1000))
  ) x
$$;

-- Deletes the export rows (their files are already gone); returns how many.
create or replace function "better_supabase"."forget_data_exports"(ids uuid[])
returns integer
language sql
security definer
set search_path = ''
as $$
  with removed as (
    delete from "better_supabase"."data_exports" x where x."id" = any (forget_data_exports.ids) and x."expires_at" < now() returning 1
  )
  select count(*)::integer from removed
$$;

revoke execute on function "better_supabase"."expired_data_exports"(integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."forget_data_exports"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."expired_data_exports"(integer) to service_role;

-- Anonymizes the rows blocks.data-lifecycle.options.anonymize names once
-- their time is up (service role): at most max_rows per rule, each row once,
-- marked with the time. Returns { table: rows }.
create or replace function "better_supabase"."anonymize_due"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role anonymizes rows' using errcode = '42501', hint = 'DATA_ANONYMIZE_FORBIDDEN';
  end if;
  return v_done;
end;
$$;
revoke execute on function "better_supabase"."anonymize_due"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."anonymize_due"(integer) to service_role;

grant execute on function "better_supabase"."forget_data_exports"(uuid[]) to service_role;
revoke execute on function "better_supabase"."data_lifecycle_tables"() from public, anon, authenticated;
revoke execute on function "better_supabase"."request_data_export"(text, uuid) from public, anon;
revoke execute on function "better_supabase"."list_data_exports"(uuid) from public, anon;
revoke execute on function "better_supabase"."get_data_export"(uuid) from public, anon;
revoke execute on function "better_supabase"."claim_data_export"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."data_export_rows"(uuid, text, text, integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."complete_data_export"(uuid, text[]) from public, anon, authenticated;
revoke execute on function "better_supabase"."fail_data_export"(uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."request_organization_deletion"(uuid, interval) from public, anon;
revoke execute on function "better_supabase"."cancel_organization_deletion"(uuid) from public, anon;
revoke execute on function "better_supabase"."organization_deletion"(uuid) from public, anon;
revoke execute on function "better_supabase"."organization_deletions_of"(uuid[]) from public, anon;
revoke execute on function "better_supabase"."due_organization_deletions"(integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."purge_organization"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_lifecycle_tables"() to service_role;
grant execute on function "better_supabase"."request_data_export"(text, uuid) to authenticated, service_role;
grant execute on function "better_supabase"."list_data_exports"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."get_data_export"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."claim_data_export"(uuid) to service_role;
grant execute on function "better_supabase"."data_export_rows"(uuid, text, text, integer) to service_role;
grant execute on function "better_supabase"."complete_data_export"(uuid, text[]) to service_role;
grant execute on function "better_supabase"."fail_data_export"(uuid, text) to service_role;
grant execute on function "better_supabase"."request_organization_deletion"(uuid, interval) to authenticated, service_role;
grant execute on function "better_supabase"."cancel_organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."organization_deletions_of"(uuid[]) to authenticated, service_role;
grant execute on function "better_supabase"."due_organization_deletions"(integer) to service_role;
grant execute on function "better_supabase"."purge_organization"(uuid) to service_role;

-- Evidence of retention bound to a record type: one row per record a rule of
-- blocks.data-lifecycle.options.recordRetention anonymized or deleted, with
-- the reference date, the period it kept the record for and what changed.
-- A record with a row here is never processed again for the same kind.
create table "better_supabase"."retention_log" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_retention_log_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "subject_type" text not null,
  "subject_id" text not null,
  "action" text not null constraint bsb_retention_log_action_check check ("action" in ('anonymized', 'deleted')),
  "reference_at" timestamptz not null,
  "keep" interval not null,
  "details" jsonb not null default '{}'::jsonb,
  "applied_at" timestamptz not null default now()
);
create unique index retention_log_subject_idx on "better_supabase"."retention_log" ("tenant_id", "subject_type", "subject_id", "kind");
alter table "better_supabase"."retention_log" enable row level security;
revoke all on "better_supabase"."retention_log" from public, anon, authenticated;
grant all on "better_supabase"."retention_log" to service_role;

-- Applies blocks.data-lifecycle.options.recordRetention (service role): per
-- rule, at most batch records whose reference date is older than the tenant's
-- retention policy for the rule's kind (or the rule's keep). A legal hold on
-- the kind, the record type's held column and a restriction of processing keep
-- a record. Writes one retention_log row per record. Returns { applied: { type:
-- records }, skipped: { type: records a constraint stopped } }.
create or replace function "better_supabase"."apply_record_retention"(batch integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
  v_skipped jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role applies record retention' using errcode = '42501', hint = 'DATA_RETENTION_FORBIDDEN';
  end if;
  return jsonb_build_object('applied', v_done, 'skipped', v_skipped);
end;
$$;
revoke execute on function "better_supabase"."apply_record_retention"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."apply_record_retention"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."fiscal_archive" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."fiscal_archive" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."fiscal_archive" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."fiscal_archive" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "data_exports_tenant_idx" on "better_supabase"."data_exports" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."retention_policies"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."fiscal_retention_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What data-lifecycle declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_data_lifecycle"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"data-lifecycle","level":3,"operations":{"export":"data_lifecycle.export","delete":"organization.delete","cancelDelete":"organization.delete"},"tables":[
  {"name":"better_supabase.retention_policies","table":"\"better_supabase\".\"retention_policies\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.retention_log","table":"\"better_supabase\".\"retention_log\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.data_subject_requests","table":"\"better_supabase\".\"data_subject_requests\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_retention_settings","table":"\"better_supabase\".\"fiscal_retention_settings\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_retained","table":"\"better_supabase\".\"fiscal_retained\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_archive","table":"\"better_supabase\".\"fiscal_archive\"","tenant":"tenant_id","purge":false,"export":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_data_lifecycle"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_data_lifecycle"() to service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block-data data-lifecycle
-- @bsb-hash sha256:4be7b562b329fb1dcc8c097c69ed02653d72ed28de7977837395eae08871c466
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into storage.buckets (id, name, public)
values ('data-exports', 'data-exports', false)
on conflict (id) do nothing;

insert into better_supabase.blocks (name, version, mode)
values ('data-lifecycle', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block data-lifecycle@11 managed
-- @bsb-hash sha256:3bbc856a99b1900dd992ad2f3bf5e30bf5d1f6516709b7a520b2125ed829b049
-- Data exports per user or organization from every installed module's tables and the app's, written to a private bucket by the app's export job, and organization deletion with a grace period that disables the tenant before a purge job deletes its rows.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Exports of a user's or an organization's data, written by the app's
-- export job as one NDJSON file per table under {id}/ in the data-exports bucket.
create table "app_private"."data_exports" (
  "id" uuid primary key default gen_random_uuid(),
  "subject" text not null,
  "user_id" uuid references auth.users (id) on delete cascade,
  "tenant_id" uuid,
  "status" text not null default 'pending' constraint bsb_data_exports_status_check check ("status" in ('pending', 'running', 'ready', 'failed')),
  "bucket" text not null default 'data-exports',
  "files" text[] not null default '{}',
  "error" text,
  "requested_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "requested_at" timestamptz not null default now(),
  "completed_at" timestamptz,
  "expires_at" timestamptz
);
alter table "app_private"."data_exports" add column "subject_type" text;
alter table "app_private"."data_exports" add column "subject_id" text;
alter table "app_private"."data_exports" add column "format" text;
alter table "app_private"."data_exports" add constraint "bsb_data_exports_subject" check (case "subject"
  when 'user' then "user_id" is not null and "tenant_id" is null and "subject_type" is null and "subject_id" is null
  when 'organization' then "tenant_id" is not null and "user_id" is null and "subject_type" is null and "subject_id" is null
  when 'record' then "subject_type" is not null and "subject_id" is not null and "user_id" is null
  else false
end);
alter table "app_private"."data_exports" add constraint "bsb_data_exports_format" check ("format" is null or "format" in ('ndjson', 'csv'));
create unique index "data_exports_open_record_idx" on "app_private"."data_exports" ("subject_type", "subject_id", "requested_by") where "status" in ('pending', 'running') and "subject" = 'record';
create unique index data_exports_open_user_idx on "app_private"."data_exports" ("user_id") where "status" in ('pending', 'running') and "subject" = 'user';
create unique index data_exports_open_tenant_idx on "app_private"."data_exports" ("tenant_id") where "status" in ('pending', 'running') and "subject" = 'organization';
create index data_exports_requested_by_idx on "app_private"."data_exports" ("requested_by");
create index data_exports_user_idx on "app_private"."data_exports" ("user_id") where "user_id" is not null;
alter table "app_private"."data_exports" enable row level security;
revoke all on "app_private"."data_exports" from public, anon, authenticated;
grant select on "app_private"."data_exports" to authenticated;
grant all on "app_private"."data_exports" to service_role;
create policy bsb_data_exports_read on "app_private"."data_exports"
  for select to authenticated
  using ("requested_by" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('data_lifecycle.export'))));

-- Organizations waiting for their purge. Requesting disables the tenant
-- through the access contract; cancelling enables it again unless it was
-- disabled before.
create table "app_private"."organization_deletions" (
  "tenant_id" uuid primary key,
  "requested_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "requested_at" timestamptz not null default now(),
  "purge_at" timestamptz not null,
  "cancelled_at" timestamptz,
  "purged_at" timestamptz,
  "previously_disabled" boolean not null default false,
  "disabled_at" timestamptz
);
create index organization_deletions_due_idx on "app_private"."organization_deletions" ("purge_at") where "cancelled_at" is null and "purged_at" is null;
create index organization_deletions_requested_by_idx on "app_private"."organization_deletions" ("requested_by") where "requested_by" is not null;
alter table "app_private"."organization_deletions" enable row level security;
revoke all on "app_private"."organization_deletions" from public, anon, authenticated;
grant all on "app_private"."organization_deletions" to service_role;

-- How long each kind of record is kept: for one tenant, for the tenants
-- on a plan, or for every tenant (both null). A purge keeps a row while
-- retention_for says so, whatever its own older_than argument.
create table "app_private"."retention_policies" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "plan" text,
  "kind" text not null constraint bsb_retention_policies_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "keep" interval not null constraint bsb_retention_policies_keep_check check ("keep" > interval '0'),
  "updated_at" timestamptz not null default now(),
  constraint bsb_retention_policies_check check ("tenant_id" is null or "plan" is null),
  unique nulls not distinct ("kind", "tenant_id", "plan")
);
create index retention_policies_tenant_idx on "app_private"."retention_policies" ("tenant_id");
alter table "app_private"."retention_policies" enable row level security;
revoke all on "app_private"."retention_policies" from public, anon, authenticated;
grant all on "app_private"."retention_policies" to service_role;

-- Legal holds: while one is active (released_at null), no purge deletes
-- the records it covers. A null tenant holds every tenant, a null kind
-- every kind.
create table "app_private"."legal_holds" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "kind" text constraint bsb_legal_holds_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "reason" text not null constraint bsb_legal_holds_reason_check check (length("reason") >= 1 and length("reason") <= 1000),
  "placed_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "placed_at" timestamptz not null default now(),
  "released_by" uuid references auth.users (id) on delete set null,
  "released_at" timestamptz
);
create index legal_holds_tenant_idx on "app_private"."legal_holds" ("tenant_id");
create index legal_holds_active_idx on "app_private"."legal_holds" ("tenant_id", "kind") where "released_at" is null;
create index legal_holds_placed_by_idx on "app_private"."legal_holds" ("placed_by") where "placed_by" is not null;
create index legal_holds_released_by_idx on "app_private"."legal_holds" ("released_by") where "released_by" is not null;
alter table "app_private"."legal_holds" enable row level security;
revoke all on "app_private"."legal_holds" from public, anon, authenticated;
grant all on "app_private"."legal_holds" to service_role;

-- The tenant's policy for a kind, else its plan's (the shortest when it has
-- several plans), else the policy for every tenant; null without one.
create or replace function "app_private"."retention_for"(kind text, tenant text default null)
returns interval
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_keep interval;
begin
  if retention_for.tenant is not null then
    select x."keep" into v_keep from "app_private"."retention_policies" x
    where x."kind" = retention_for.kind and x."tenant_id"::text = retention_for.tenant;
    if v_keep is not null then
      return v_keep;
    end if;
    
  end if;
  select x."keep" into v_keep from "app_private"."retention_policies" x
  where x."kind" = retention_for.kind and x."tenant_id" is null and x."plan" is null;
  return v_keep;
end;
$$;

-- The shortest time any policy keeps a kind, so a purge can bound its scan
-- on the timestamp index before it asks retention_for per row.
create or replace function "app_private"."retention_floor"(kind text)
returns interval
language sql
stable
security definer
set search_path = ''
as $$
  select min(x."keep") from "app_private"."retention_policies" x where x."kind" = retention_floor.kind
$$;

-- Whether an active hold covers the kind for the tenant. A null tenant (a
-- row that belongs to no tenant) is covered only by a hold on every tenant.
create or replace function "app_private"."is_held"(kind text, tenant text default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "app_private"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind" = is_held.kind)
      and (x."tenant_id" is null or x."tenant_id"::text = is_held.tenant)
  )
$$;

-- retention_for and is_held for a purge's where clause: answered once per
-- tenant and statement, kept in a transaction-local setting under the
-- statement's timestamp, so a purge of a million rows asks the policy tables once
-- per tenant instead of once per row. A later statement in the same transaction
-- reads the tables again.
create or replace function "app_private"."retention_for_memo"(kind text, tenant text default null)
returns interval
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'rf' || md5(statement_timestamp()::text || retention_for_memo.kind || coalesce(retention_for_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_keep interval;
begin
  if v_memo is not null then
    return nullif(v_memo, '-')::interval;
  end if;
  v_keep := "app_private"."retention_for"(retention_for_memo.kind, retention_for_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, coalesce(v_keep::text, '-'));
  return v_keep;
end;
$$;

create or replace function "app_private"."is_held_memo"(kind text, tenant text default null)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'ih' || md5(statement_timestamp()::text || is_held_memo.kind || coalesce(is_held_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_held boolean;
begin
  if v_memo is not null then
    return v_memo = 't';
  end if;
  v_held := "app_private"."is_held"(is_held_memo.kind, is_held_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, case when v_held then 't' else 'f' end);
  return v_held;
end;
$$;

-- Before when every tenant's rows of a kind may go, so a purge can drop a
-- whole partition: null while any hold covers the kind, else the longest
-- policy or the fallback, whichever keeps more.
create or replace function "app_private"."retention_cutoff"(kind text, fallback interval)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select case when exists (
    select 1 from "app_private"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind" = retention_cutoff.kind)
  ) then null else now() - greatest(
    fallback,
    (select max(x."keep") from "app_private"."retention_policies" x where x."kind" = retention_cutoff.kind)
  ) end
$$;

create or replace function "app_private"."set_retention_policy"(kind text, keep interval, tenant uuid default null, plan text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."retention_policies";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  insert into "app_private"."retention_policies" as x ("kind", "keep", "tenant_id", "plan")
  values (set_retention_policy.kind, set_retention_policy.keep, set_retention_policy.tenant, set_retention_policy.plan)
  on conflict ("kind", "tenant_id", "plan") do update set
    "keep" = excluded."keep",
    "updated_at" = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

create or replace function "app_private"."delete_retention_policy"(kind text, tenant uuid default null, plan text default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role removes retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  delete from "app_private"."retention_policies" x
  where x."kind" = delete_retention_policy.kind
    and x."tenant_id" is not distinct from delete_retention_policy.tenant
    and x."plan" is not distinct from delete_retention_policy.plan;
  return found;
end;
$$;

create or replace function "app_private"."list_retention_policies"(kind text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."kind", x."tenant_id" nulls first, x."plan" nulls first), '[]'::jsonb)
  from "app_private"."retention_policies" x
  where list_retention_policies.kind is null or x."kind" = list_retention_policies.kind
$$;

create or replace function "app_private"."place_legal_hold"(reason text, tenant uuid default null, kind text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role places legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  insert into "app_private"."legal_holds" ("reason", "tenant_id", "kind", "placed_by")
  values (place_legal_hold.reason, place_legal_hold.tenant, place_legal_hold.kind, auth.uid())
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Releasing keeps the row, so the holds stay on record.
create or replace function "app_private"."release_legal_hold"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role releases legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  update "app_private"."legal_holds" x set "released_at" = now(), "released_by" = auth.uid()
  where x."id" = release_legal_hold.id and x."released_at" is null
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  null;
  return to_jsonb(v_row);
end;
$$;

create or replace function "app_private"."list_legal_holds"(include_released boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."placed_at" desc, x."id"), '[]'::jsonb)
  from "app_private"."legal_holds" x
  where list_legal_holds.include_released or x."released_at" is null
$$;

revoke execute on function "app_private"."retention_for"(text, text) from public, anon, authenticated;
revoke execute on function "app_private"."retention_floor"(text) from public, anon, authenticated;
revoke execute on function "app_private"."is_held"(text, text) from public, anon, authenticated;
revoke execute on function "app_private"."retention_for_memo"(text, text) from public, anon, authenticated;
revoke execute on function "app_private"."is_held_memo"(text, text) from public, anon, authenticated;
revoke execute on function "app_private"."retention_cutoff"(text, interval) from public, anon, authenticated;
revoke execute on function "app_private"."set_retention_policy"(text, interval, uuid, text) from public, anon, authenticated;
revoke execute on function "app_private"."delete_retention_policy"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "app_private"."list_retention_policies"(text) from public, anon, authenticated;
revoke execute on function "app_private"."place_legal_hold"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "app_private"."release_legal_hold"(uuid) from public, anon, authenticated;
revoke execute on function "app_private"."list_legal_holds"(boolean) from public, anon, authenticated;
grant execute on function "app_private"."retention_for"(text, text) to service_role;
grant execute on function "app_private"."retention_floor"(text) to service_role;
grant execute on function "app_private"."is_held"(text, text) to service_role;
grant execute on function "app_private"."retention_for_memo"(text, text) to service_role;
grant execute on function "app_private"."is_held_memo"(text, text) to service_role;
grant execute on function "app_private"."retention_cutoff"(text, interval) to service_role;
grant execute on function "app_private"."set_retention_policy"(text, interval, uuid, text) to service_role;
grant execute on function "app_private"."delete_retention_policy"(text, uuid, text) to service_role;
grant execute on function "app_private"."list_retention_policies"(text) to service_role;
grant execute on function "app_private"."place_legal_hold"(text, uuid, text) to service_role;
grant execute on function "app_private"."release_legal_hold"(uuid) to service_role;
grant execute on function "app_private"."list_legal_holds"(boolean) to service_role;

-- Deletes the rows of the storage limitation kinds whose retention policy has
-- run out (service role): rejected and withdrawn job applications, mail opens
-- and clicks, call recordings and enrichment data, each only when its module is
-- installed. At most batch rows per kind and call. A legal hold on the kind or a
-- restriction of processing on the row's record keeps it. Returns { kind: rows,
-- objects: [{ bucket, path }] }, the Storage objects of deleted recordings for
-- the caller to remove.
create or replace function "app_private"."purge_expired_records"(batch integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_objects jsonb := '[]'::jsonb;
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges expired records' using errcode = '42501', hint = 'DATA_PURGE_FORBIDDEN';
  end if;
  return v_done || jsonb_build_object('objects', v_objects);
end;
$$;
revoke execute on function "app_private"."purge_expired_records"(integer) from public, anon, authenticated;
grant execute on function "app_private"."purge_expired_records"(integer) to service_role;

-- Fiscal retention: how long each organization keeps its invoices, entries
-- and payments, counted from the end of their fiscal year. extended is the
-- 10-year flag (real estate, OSS supplies); the default is 7 years.
create table "app_private"."fiscal_retention_settings" (
  "tenant_id" uuid primary key,
  "extended" boolean not null default false,
  "updated_at" timestamptz not null default now()
);
alter table "app_private"."fiscal_retention_settings" enable row level security;
revoke all on "app_private"."fiscal_retention_settings" from public, anon, authenticated;
grant all on "app_private"."fiscal_retention_settings" to service_role;

-- The date until which each held row must stay, by table and row key. An
-- authorization layer compares retain_until with the clock before it lets a
-- caller delete the row. stamp_fiscal_retention keeps it current and only ever
-- extends it.
create table "app_private"."fiscal_retained" (
  "tenant_id" uuid not null,
  "table_name" text not null,
  "row_key" text not null,
  "retain_until" date not null,
  "stamped_at" timestamptz not null default now(),
  primary key ("table_name", "row_key")
);
create index fiscal_retained_tenant_idx on "app_private"."fiscal_retained" ("tenant_id");
alter table "app_private"."fiscal_retained" enable row level security;
revoke all on "app_private"."fiscal_retained" from public, anon, authenticated;
grant all on "app_private"."fiscal_retained" to service_role;

-- The held rows of a purged organization, kept as JSON until retain_until.
-- Only the service role and platform staff read it.
create table "app_private"."fiscal_archive" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "table_name" text not null,
  "row_key" text not null,
  "row_data" jsonb not null,
  "retain_until" date not null,
  "archived_at" timestamptz not null default now(),
  unique ("table_name", "row_key")
);
create index fiscal_archive_tenant_idx on "app_private"."fiscal_archive" ("tenant_id", "id");
create index fiscal_archive_retain_idx on "app_private"."fiscal_archive" ("retain_until");
alter table "app_private"."fiscal_archive" enable row level security;
revoke all on "app_private"."fiscal_archive" from public, anon, authenticated;
grant select on "app_private"."fiscal_archive" to authenticated;
grant all on "app_private"."fiscal_archive" to service_role;

-- The last day a row dated on_date must be kept: the end of its fiscal year
-- (the month fiscalYearEnd closes it) plus the organization's retention years.
create or replace function "app_private"."fiscal_retain_until"(tenant text, on_date date)
returns date
language sql
stable
security invoker
set search_path = ''
as $$
  select (
    make_date(
      extract(year from fiscal_retain_until.on_date)::integer
        + case when extract(month from fiscal_retain_until.on_date) > 12 then 1 else 0 end,
      12, 1
    ) + interval '1 month - 1 day'
    + make_interval(years => case when exists (
      select 1 from "app_private"."fiscal_retention_settings" x where x."tenant_id"::text = fiscal_retain_until.tenant and x."extended"
    ) then 10 else 7 end)
  )::date
$$;

-- Sets the 10-year flag for an organization (service role). Restamping extends
-- the rows already held; it never shortens a period.
create or replace function "app_private"."set_fiscal_retention"(tenant uuid, extended boolean)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."fiscal_retention_settings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  insert into "app_private"."fiscal_retention_settings" as x ("tenant_id", "extended")
  values (set_fiscal_retention.tenant, set_fiscal_retention.extended)
  on conflict ("tenant_id") do update set "extended" = excluded."extended", "updated_at" = now()
  returning * into v_row;
  perform "app_private"."fiscal_stamp"(set_fiscal_retention.tenant::text);
  return to_jsonb(v_row);
end;
$$;

-- An organization's fiscal retention: the flag, the years, the rows held and
-- archived, and the last day any of them must be kept.
create or replace function "app_private"."get_fiscal_retention"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'extended', coalesce((select x."extended" from "app_private"."fiscal_retention_settings" x where x."tenant_id" = get_fiscal_retention.tenant), false),
    'years', case when coalesce((select x."extended" from "app_private"."fiscal_retention_settings" x where x."tenant_id" = get_fiscal_retention.tenant), false) then 10 else 7 end,
    'held', (select count(*) from "app_private"."fiscal_retained" k where k."tenant_id" = get_fiscal_retention.tenant),
    'archived', (select count(*) from "app_private"."fiscal_archive" k where k."tenant_id" = get_fiscal_retention.tenant),
    'retainUntil', (select max(m) from (
      select max(k."retain_until") as m from "app_private"."fiscal_retained" k where k."tenant_id" = get_fiscal_retention.tenant
      union all
      select max(k."retain_until") from "app_private"."fiscal_archive" k where k."tenant_id" = get_fiscal_retention.tenant
    ) u)
  )
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare. No caller check: only erase_data_subject
-- and the service-role functions below run it.
create or replace function "app_private"."fiscal_stamp"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  return v_done;
end;
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare (service role). Run it after rows are
-- issued or posted; deleting an organization and erasing a person stamp first.
-- Returns { table: rows stamped }.
create or replace function "app_private"."stamp_fiscal_retention"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role stamps fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  return "app_private"."fiscal_stamp"(stamp_fiscal_retention.tenant);
end;
$$;

-- Copies the held rows of a tenant to the archive, stamping them first
-- (service role). purge_organization calls it before it deletes anything, and
-- the purger calls it before the archive export. Returns { table: rows copied }.
create or replace function "app_private"."archive_fiscal_rows"(tenant text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role archives fiscal rows' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  perform "app_private"."fiscal_stamp"(archive_fiscal_rows.tenant);
  return v_done;
end;
$$;

-- A page of the archived rows of a tenant, after the row id `after` (service
-- role): { rows: [{ id, table, key, data, retainUntil, archivedAt }], after }.
create or replace function "app_private"."list_fiscal_archive"(tenant text, table_name text default null, after uuid default null, page_size integer default 1000)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_size integer := greatest(1, least(coalesce(page_size, 1000), 10000));
  v_rows jsonb;
  v_last uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role reads the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'table', p."table_name", 'key', p."row_key", 'data', p."row_data", 'retainUntil', p."retain_until", 'archivedAt', p."archived_at") order by p."id"), '[]'::jsonb), (array_agg(p."id" order by p."id" desc))[1]
  into v_rows, v_last
  from (
    select * from "app_private"."fiscal_archive" x
    where x."tenant_id"::text = list_fiscal_archive.tenant
      and (list_fiscal_archive.table_name is null or x."table_name" = list_fiscal_archive.table_name)
      and (list_fiscal_archive.after is null or x."id" > list_fiscal_archive.after)
    order by x."id"
    limit v_size
  ) p;
  return jsonb_build_object('rows', v_rows, 'after', case when jsonb_array_length(v_rows) < v_size then null else v_last end);
end;
$$;

-- Deletes archived rows whose period is over (service role); returns how many.
create or replace function "app_private"."purge_fiscal_archive"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  with due as (
    select x."id" from "app_private"."fiscal_archive" x
    where x."retain_until" < current_date
    order by x."retain_until"
    limit greatest(1, least(coalesce(max_rows, 1000), 10000))
    for update skip locked
  ), gone as (
    delete from "app_private"."fiscal_archive" x using due where x."id" = due."id" returning 1
  )
  select count(*) into v_count from gone;
  return jsonb_build_object('deleted', v_count);
end;
$$;

revoke execute on function "app_private"."fiscal_retain_until"(text, date) from public, anon, authenticated;
revoke execute on function "app_private"."set_fiscal_retention"(uuid, boolean) from public, anon, authenticated;
revoke execute on function "app_private"."get_fiscal_retention"(uuid) from public, anon, authenticated;
revoke execute on function "app_private"."fiscal_stamp"(text) from public, anon, authenticated;
revoke execute on function "app_private"."stamp_fiscal_retention"(text) from public, anon, authenticated;
revoke execute on function "app_private"."archive_fiscal_rows"(text) from public, anon, authenticated;
revoke execute on function "app_private"."list_fiscal_archive"(text, text, uuid, integer) from public, anon, authenticated;
revoke execute on function "app_private"."purge_fiscal_archive"(integer) from public, anon, authenticated;
grant execute on function "app_private"."fiscal_retain_until"(text, date) to service_role;
grant execute on function "app_private"."set_fiscal_retention"(uuid, boolean) to service_role;
grant execute on function "app_private"."get_fiscal_retention"(uuid) to service_role;
grant execute on function "app_private"."fiscal_stamp"(text) to service_role;
grant execute on function "app_private"."stamp_fiscal_retention"(text) to service_role;
grant execute on function "app_private"."archive_fiscal_rows"(text) to service_role;
grant execute on function "app_private"."list_fiscal_archive"(text, text, uuid, integer) to service_role;
grant execute on function "app_private"."purge_fiscal_archive"(integer) to service_role;


-- One row per data subject request (GDPR Arts. 15 to 18, 20 and 21). due_at
-- is one month after receipt; extended_at records the single extension of two
-- further months. restricted_at marks a fulfilled restriction request (Art.
-- 18): erasure and purges leave the record alone until lifted_at, which needs
-- subject_notified_at, the time the subject was told (Art. 18(3)).
create table "app_private"."data_subject_requests" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_data_subject_requests_kind_check check ("kind" in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection')),
  "requester" text not null constraint bsb_data_subject_requests_requester_check check (length("requester") >= 1 and length("requester") <= 320),
  "subject_type" text,
  "subject_id" text,
  "details" text constraint bsb_data_subject_requests_details_check check ("details" is null or length("details") <= 5000),
  "status" text not null default 'received' constraint bsb_data_subject_requests_status_check check ("status" in ('received', 'verified', 'fulfilled', 'refused')),
  "received_at" timestamptz not null default now(),
  "received_by" uuid,
  "due_at" timestamptz not null,
  "extended_at" timestamptz,
  "extension_reason" text,
  "verified_at" timestamptz,
  "verified_by" uuid,
  "verification_method" text,
  "export_id" uuid,
  "resolution" text,
  "closed_at" timestamptz,
  "closed_by" uuid,
  "restricted_at" timestamptz,
  "lifted_at" timestamptz,
  "lifted_by" uuid,
  "subject_notified_at" timestamptz,
  "lift_reason" text constraint bsb_data_subject_requests_lift_reason_check check ("lift_reason" is null or length("lift_reason") <= 2000),
  constraint bsb_data_subject_requests_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_data_subject_requests_check1 check ("restricted_at" is null or "kind" = 'restriction'),
  constraint bsb_data_subject_requests_check2 check ("lifted_at" is null or ("restricted_at" is not null and "subject_notified_at" is not null and "subject_notified_at" <= "lifted_at"))
);
create index data_subject_requests_tenant_idx on "app_private"."data_subject_requests" ("tenant_id");
create index data_subject_requests_open_idx on "app_private"."data_subject_requests" ("tenant_id", "due_at") where "closed_at" is null;
create index data_subject_requests_restricted_idx on "app_private"."data_subject_requests" ("tenant_id", "subject_type", "subject_id") where "restricted_at" is not null and "lifted_at" is null;
alter table "app_private"."data_subject_requests" enable row level security;
revoke all on "app_private"."data_subject_requests" from public, anon, authenticated;
grant all on "app_private"."data_subject_requests" to service_role;

-- Opens a request: kind is access, erasure, rectification, portability,
-- restriction or objection; requester says who asked (an email address or a
-- name). A request about a record names it with subject_type and subject_id,
-- which an access, portability or restriction request needs to be fulfilled.
-- The due date is one calendar month after receipt (Art. 12(3)).
create or replace function "app_private"."open_data_subject_request"(tenant uuid, kind text, requester text, subject_type text default null, subject_id text default null, details text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_data_subject_request.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if open_data_subject_request.kind is null or open_data_subject_request.kind not in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection') then
    raise exception 'kind must be access, erasure, rectification, portability, restriction or objection' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if open_data_subject_request.requester is null or length(trim(open_data_subject_request.requester)) = 0 then
    raise exception 'requester is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if (open_data_subject_request.subject_type is null) <> (open_data_subject_request.subject_id is null) then
    raise exception 'subject_type and subject_id go together' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  insert into "app_private"."data_subject_requests" ("tenant_id", "kind", "requester", "subject_type", "subject_id", "details", "received_by", "received_at", "due_at")
  values (open_data_subject_request.tenant, open_data_subject_request.kind, trim(open_data_subject_request.requester), open_data_subject_request.subject_type, open_data_subject_request.subject_id, open_data_subject_request.details, auth.uid(), now(), now() + interval '1 month')
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Records that the requester's identity was checked (Art. 12(6)); method says
-- how, for example "signed in" or "ID document".
-- @bsb-human-only
create or replace function "app_private"."verify_data_subject_request"(id uuid, method text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."data_subject_requests" x where x."id" = verify_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if verify_data_subject_request.method is null or length(trim(verify_data_subject_request.method)) = 0 then
    raise exception 'method is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "app_private"."data_subject_requests" x set "status" = 'verified', "verified_at" = now(), "verified_by" = auth.uid(), "verification_method" = trim(verify_data_subject_request.method)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Extends the due date by two further months, once, when the request is
-- complex or there are many of them (Art. 12(3)): three calendar months after
-- receipt. The reason is kept for the requester.
create or replace function "app_private"."extend_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."data_subject_requests" x where x."id" = extend_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."extended_at" is not null then
    raise exception 'the due date was already extended once' using errcode = 'PT409', hint = 'DSAR_EXTENDED';
  end if;
  if extend_data_subject_request.reason is null or length(trim(extend_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "app_private"."data_subject_requests" x set "due_at" = x."received_at" + interval '3 months', "extended_at" = now(), "extension_reason" = trim(extend_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Fulfils a verified request. Access and portability start the NDJSON export
-- of the named record (request_subject_export) and keep its id; the export job
-- writes the files. Erasure refuses while a legal hold covers every kind of
-- record and otherwise records that the app deleted or anonymized the data;
-- rectification records what changed; restriction marks the named record
-- restricted until lift_data_subject_restriction; objection records whether
-- processing stopped or which compelling grounds override it (Art. 21(1)).
-- resolution is required for all four.
-- @bsb-human-only
create or replace function "app_private"."fulfil_data_subject_request"(id uuid, resolution text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."data_subject_requests";
  v_export jsonb;
  v_export_id uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."data_subject_requests" x where x."id" = fulfil_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."kind" in ('access', 'portability') then
    if v_row."subject_type" is null then
      raise exception 'an access or portability request names the record to export' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    v_export := "app_private"."request_subject_export"(v_row."subject_type", v_row."subject_id", 'ndjson');
    v_export_id := (v_export ->> 'id')::uuid;
  else
    if fulfil_data_subject_request.resolution is null or length(trim(fulfil_data_subject_request.resolution)) = 0 then
      raise exception 'resolution is required' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    if v_row."kind" = 'erasure' and "app_private"."is_held"('data_subject_request', v_row."tenant_id"::text) then
      raise exception 'a legal hold stops the erasure; refuse the request with its reason' using errcode = '55000', hint = 'DSAR_HELD';
    end if;
    if v_row."kind" = 'erasure' and v_row."subject_type" is not null and "app_private"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id") then
      raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
    end if;
    if v_row."kind" = 'restriction' and v_row."subject_type" is null then
      raise exception 'a restriction request names the record to restrict' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
  end if;
  update "app_private"."data_subject_requests" x set "status" = 'fulfilled', "closed_at" = now(), "closed_by" = auth.uid(), "export_id" = v_export_id, "resolution" = nullif(trim(fulfil_data_subject_request.resolution), ''),
    "restricted_at" = case when x."kind" = 'restriction' then now() end
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Refuses a request with its reason (Art. 12(4)): the requester gets it with
-- the right to complain to the supervisory authority.
-- @bsb-human-only
create or replace function "app_private"."refuse_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."data_subject_requests" x where x."id" = refuse_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if refuse_data_subject_request.reason is null or length(trim(refuse_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "app_private"."data_subject_requests" x set "status" = 'refused', "closed_at" = now(), "closed_by" = auth.uid(), "resolution" = trim(refuse_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Lifts the restriction a fulfilled restriction request placed (Art. 18(3)).
-- notified_at is when the subject was told that the restriction ends; it must
-- not be in the future, so the subject always hears first. The reason says
-- which ground ended (the accuracy was verified, the objection was decided).
create or replace function "app_private"."lift_data_subject_restriction"(id uuid, notified_at timestamptz, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."data_subject_requests" x where x."id" = lift_data_subject_restriction.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'restriction' or v_row."restricted_at" is null then
    raise exception 'only a fulfilled restriction request is lifted' using errcode = 'PT409', hint = 'DSAR_NOT_RESTRICTED';
  end if;
  if v_row."lifted_at" is not null then
    raise exception 'the restriction was already lifted' using errcode = 'PT409', hint = 'DSAR_LIFTED';
  end if;
  if lift_data_subject_restriction.notified_at is null or lift_data_subject_restriction.notified_at > now() then
    raise exception 'tell the subject before the restriction is lifted (Art. 18(3)) and pass when' using errcode = '22023', hint = 'DSAR_NOT_NOTIFIED';
  end if;
  if lift_data_subject_restriction.reason is null or length(trim(lift_data_subject_restriction.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "app_private"."data_subject_requests" x set "lifted_at" = now(), "lifted_by" = auth.uid(), "subject_notified_at" = lift_data_subject_restriction.notified_at, "lift_reason" = trim(lift_data_subject_restriction.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Whether the subject has an active restriction of processing in the tenant:
-- a fulfilled restriction request that was not lifted. Erasure and the purges
-- of the data-lifecycle module skip the subject's rows while it holds.
create or replace function "app_private"."is_subject_restricted"(tenant text, subject_type text, subject_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "app_private"."data_subject_requests" x
    where x."tenant_id" = better_supabase.try_column_type(is_subject_restricted.tenant, (null::"app_private"."data_subject_requests")."tenant_id")
      and x."subject_type" = is_subject_restricted.subject_type
      and x."subject_id" = is_subject_restricted.subject_id
      and x."restricted_at" is not null
      and x."lifted_at" is null
  )
$$;

-- The organization's requests, the nearest due date first. status filters by
-- status; open_only leaves out fulfilled and refused ones. overdue is true for
-- an open request past its due date.
create or replace function "app_private"."list_data_subject_requests"(tenant uuid, status text default null, open_only boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) order by x."due_at", x."id")
    from "app_private"."data_subject_requests" x
    where x."tenant_id" = list_data_subject_requests.tenant
      and (list_data_subject_requests.status is null or x."status" = list_data_subject_requests.status)
      and (not list_data_subject_requests.open_only or x."closed_at" is null)
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "app_private"."open_data_subject_request"(uuid, text, text, text, text, text) from public, anon;
revoke execute on function "app_private"."verify_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "app_private"."extend_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "app_private"."fulfil_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "app_private"."refuse_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "app_private"."lift_data_subject_restriction"(uuid, timestamptz, text) from public, anon;
revoke execute on function "app_private"."is_subject_restricted"(text, text, text) from public, anon, authenticated;
-- The organization's data subject requests as a keyset page, the nearest due date first (ADR 1077). filters is { status, kind (each a value or a list), open (true leaves out fulfilled and refused ones), overdue (true keeps the open ones past their due date), search (subject id and requester), sort (dueAt, receivedAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "app_private"."page_data_subject_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_data_subject_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'kind' then (x."kind"::text)::text end) as v
      from "app_private"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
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
      select 1 from "app_private"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueAt', 'receivedAt') then
    raise exception 'sort is one of dueAt, receivedAt' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."received_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at" <= (v_after ->> 0)::timestamptz and ((x."received_at" < (v_after ->> 0)::timestamptz) or (x."received_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."received_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_data_subject_requests"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_data_subject_requests"(uuid, jsonb) to authenticated, service_role;

-- One data subject request, or a not-found error. Needs the export permission.
create or replace function "app_private"."get_data_subject_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."data_subject_requests"%rowtype;
begin
  select * into v_row from "app_private"."data_subject_requests" x where x."id" = get_data_subject_request.request_id;
  if not found then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  return to_jsonb(v_row) || jsonb_build_object('overdue', v_row."closed_at" is null and v_row."due_at" < now());
end;
$$;
revoke execute on function "app_private"."get_data_subject_request"(uuid) from public, anon;
grant execute on function "app_private"."get_data_subject_request"(uuid) to authenticated, service_role;

revoke execute on function "app_private"."list_data_subject_requests"(uuid, text, boolean) from public, anon;
grant execute on function "app_private"."open_data_subject_request"(uuid, text, text, text, text, text) to authenticated, service_role;
grant execute on function "app_private"."verify_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "app_private"."extend_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "app_private"."fulfil_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "app_private"."refuse_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "app_private"."lift_data_subject_restriction"(uuid, timestamptz, text) to authenticated, service_role;
grant execute on function "app_private"."is_subject_restricted"(text, text, text) to service_role;
grant execute on function "app_private"."list_data_subject_requests"(uuid, text, boolean) to authenticated, service_role;

-- Erases the data of the request's person across the modules' tables that
-- declare a lifecycle erase mode (ADR 0903). delete removes the rows, anonymize
-- sets the personal columns to null and keeps the row, keep leaves it. A table
-- under an active legal hold is untouched and listed under held. The request
-- must be a verified, open erasure of a record whose processing is not
-- restricted (Art. 18); fulfil_data_subject_request closes it.
create or replace function "app_private"."erase_data_subject"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."data_subject_requests";
  v_count bigint;
  v_removed jsonb := '{}'::jsonb;
  v_blanked jsonb := '{}'::jsonb;
  v_kept jsonb := '{}'::jsonb;
  v_held jsonb := '{}'::jsonb;
begin
  select * into v_row from "app_private"."data_subject_requests" x where x."id" = erase_data_subject.request_id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'erasure' then
    raise exception 'only an erasure request is executed' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = 'PT409', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."subject_type" is null then
    raise exception 'an erasure request names the record to erase' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if "app_private"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id") then
    raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
  end if;

  if "app_private"."is_held"('audit', v_row."tenant_id"::text) then
    select count(*) into v_count from "app_private"."data_subject_requests" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('app_private.data_subject_requests', v_count);
  else
    select count(*) into v_count from "app_private"."data_subject_requests" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
      v_kept := v_kept || jsonb_build_object('app_private.data_subject_requests', v_count);
  end if;
  return jsonb_build_object('removed', v_removed, 'blanked', v_blanked, 'kept', v_kept, 'held', v_held);
end;
$$;

revoke execute on function "app_private"."erase_data_subject"(uuid) from public, anon;
grant execute on function "app_private"."erase_data_subject"(uuid) to authenticated, service_role;



-- The tables a restore may write, from the same list an export reads. Each
-- entry: name, tenantColumn, columns (writable and not omitted from exports),
-- keyColumns (the primary key without the tenant column) and references (the
-- listed tables its foreign keys point at).
create or replace function "app_private"."data_restore_tables"()
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  return (
  with listed as (
    select t.name, t.tbl, t.col, t.omit, to_regclass(t.tbl) as oid
    from "app_private"."data_lifecycle_tables"() t
    where t.subject = 'organization' and t.exported and to_regclass(t.tbl) is not null
      and t.name not in (
        select b.value ->> 'name'
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') b
        where b.value ->> 'restore' = 'false'
      )
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', l.name,
    'tenantColumn', l.col,
    'columns', (
      select coalesce(jsonb_agg(a.attname order by a.attnum), '[]'::jsonb)
      from pg_catalog.pg_attribute a
      where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped
        and a.attgenerated = '' and a.attidentity <> 'a'
        and a.attname <> all (coalesce(l.omit, '{}'))
    ),
    'keyColumns', (
      select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
      join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
      where c.conrelid = l.oid and c.contype = 'p' and a.attname <> l.col
    ),
    'references', (
      select coalesce(jsonb_agg(distinct o.name), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      join listed o on o.oid = c.confrelid
      where c.conrelid = l.oid and c.contype = 'f' and c.confrelid <> c.conrelid
    )
  ) order by l.name), '[]'::jsonb)
  from listed l
  );
end
$$;
revoke execute on function "app_private"."data_restore_tables"() from public, anon, authenticated;
grant execute on function "app_private"."data_restore_tables"() to service_role;

-- The write function of the data_lifecycle_row import target: item.data is
-- { table, row }. The row goes into the importing organization (its tenant
-- column is replaced) and updates the row with the same primary key, unless
-- that row belongs to another organization.
create or replace function "app_private"."restore_data_row"(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text := item #>> '{data,table}';
  v_row jsonb := item #> '{data,row}';
  v_tenant text := item ->> 'tenant';
  v_table jsonb;
  v_tbl text;
  v_tenant_col text;
  v_columns text[];
  v_keys text[];
  v_given text[];
  v_cols text[];
  v_pk text[];
  v_sets text[];
  v_sql text;
  v_count bigint;
  v_creator uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role restores data' using errcode = '42501', hint = 'DATA_RESTORE_FORBIDDEN';
  end if;
  if v_name is null or jsonb_typeof(v_row) is distinct from 'object' then
    raise exception 'an item needs data.table and a data.row object' using errcode = '22023', hint = 'DATA_RESTORE_ROW_INVALID';
  end if;
  select x.value into v_table
  from jsonb_array_elements("app_private"."data_restore_tables"()) x
  where x.value ->> 'name' = v_name;
  if v_table is null then
    raise exception 'The restore has no table %', v_name using errcode = '22023', hint = 'DATA_RESTORE_TABLE';
  end if;
  select t.tbl into v_tbl from "app_private"."data_lifecycle_tables"() t
  where t.subject = 'organization' and t.name = v_name and t.exported;
  v_tenant_col := v_table ->> 'tenantColumn';
  select coalesce(array_agg(c.value), '{}') into v_columns from jsonb_array_elements_text(v_table -> 'columns') c;
  select coalesce(array_agg(c.value), '{}') into v_keys from jsonb_array_elements_text(v_table -> 'keyColumns') c;
  select coalesce(array_agg(k.key), '{}') into v_given from jsonb_object_keys(v_row) k(key);
  if exists (select 1 from unnest(v_given) g where g <> all (v_columns)) then
    raise exception 'The table % has no column %', v_name, (select g from unnest(v_given) g where g <> all (v_columns) limit 1) using errcode = '22023', hint = 'DATA_RESTORE_COLUMN';
  end if;

  select array_agg(distinct c) into v_cols from unnest(v_given || array[v_tenant_col]) c;
  v_row := v_row || pg_catalog.jsonb_build_object(v_tenant_col, v_tenant);
  v_pk := v_keys || case when v_tenant_col = any (
    select a.attname from pg_catalog.pg_constraint c
    cross join lateral unnest(c.conkey) k(attnum)
    join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
    where c.conrelid = to_regclass(v_tbl) and c.contype = 'p'
  ) then array[v_tenant_col] else '{}'::text[] end;

  v_sql := pg_catalog.format(
    'insert into %s as t (%s) select %s from jsonb_populate_record(null::%s, $1) r',
    v_tbl,
    (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_cols) c),
    (select string_agg(pg_catalog.format('r.%I', c), ', ') from unnest(v_cols) c),
    v_tbl
  );
  if cardinality(v_pk) > 0 then
    select array_agg(pg_catalog.format('%I = excluded.%I', c, c)) into v_sets
    from unnest(v_cols) c where c <> all (v_pk);
    v_sql := v_sql || pg_catalog.format(
      ' on conflict ' || '(%s) do update set %s where t.%I::text = excluded.%I::text',
      (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_pk) c),
      coalesce(array_to_string(v_sets, ', '), pg_catalog.format('%I = excluded.%I', v_pk[1], v_pk[1])),
      v_tenant_col, v_tenant_col
    );
  end if;
  execute v_sql using v_row;
  get diagnostics v_count = row_count;
  if v_count = 0 then
    raise exception 'The row of % belongs to another organization', v_name using errcode = '23505', hint = 'DATA_RESTORE_ROW_CONFLICT';
  end if;
  return pg_catalog.jsonb_build_object('subjectId', item ->> 'key', 'subjectType', 'data_lifecycle_row');
end;
$$;
revoke execute on function "app_private"."restore_data_row"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "app_private"."restore_data_row"(uuid, jsonb, text) to service_role;



-- Every installed block's manifest (block_manifest_<block>), the blocks others
-- reference first. A block adds or drops its own function, so this one never
-- changes with the installed blocks.
create or replace function better_supabase.block_manifests()
returns table (block text, manifest jsonb)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_fn record;
  v_manifest jsonb;
  v_manifests jsonb[] := '{}';
begin
  for v_fn in
    select p.proname as name, p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure('better_supabase.block_manifests()')) as own
    from pg_catalog.pg_proc p
    where p.pronamespace = 'better_supabase'::regnamespace
      and p.proname like 'block\_manifest\_%'
      and p.pronargs = 0
  loop
    -- Leaving one out would leave its tables out of an export or the purge.
    if not v_fn.own then
      raise exception 'better_supabase.% has another owner than block_manifests', v_fn.name
        using errcode = '42501', hint = 'LIFECYCLE_MANIFEST_OWNER';
    end if;
    execute pg_catalog.format('select better_supabase.%I()', v_fn.name) into v_manifest;
    -- An array grows in place; one jsonb document is copied on every append.
    v_manifests := v_manifests || v_manifest;
  end loop;
  return query
    select s.value ->> 'block', s.value
    from unnest(v_manifests) as s(value)
    order by (s.value ->> 'level')::integer, s.value ->> 'block';
end;
$$;
revoke execute on function better_supabase.block_manifests() from public, anon, authenticated;
grant execute on function better_supabase.block_manifests() to service_role;

-- What an export reads and the purge clears: subject, display name,
-- quoted table, column and whether the purge deletes it.

create or replace function "app_private"."data_lifecycle_tables"()
returns table (subject text, name text, tbl text, col text, purge boolean, omit text[], exported boolean)
language sql
stable
set search_path = ''
as $$
  select m.* from (
    select k.subject, t.value ->> 'name', t.value ->> 'table', t.value ->> k.key,
      coalesce((t.value ->> 'purge')::boolean, true),
      array(select jsonb_array_elements_text(t.value -> 'omit')),
      coalesce((t.value ->> 'export')::boolean, true)
    from (values (1, 'user', 'user'), (2, 'organization', 'tenant')) as k(n, subject, key)
    cross join better_supabase.block_manifests() with ordinality as s(block, manifest, n)
    cross join lateral jsonb_array_elements(s.manifest -> 'tables') with ordinality as t(value, n)
    where t.value ? k.key
    order by k.n, s.n, t.n
  ) as m(subject, name, tbl, col, purge, omit, exported)
$$;

-- The credential_ref columns of module tables: display name, quoted table,
-- column and the user column a ref is revoked for (null for the app).

create or replace function "app_private"."data_lifecycle_credentials"()
returns table (name text, tbl text, col text, user_col text)
language sql
stable
set search_path = ''
as $$
  select t.value ->> 'name', t.value ->> 'table', c.value ->> 'column', c.value ->> 'user'
  from better_supabase.block_manifests() s,
    jsonb_array_elements(s.manifest -> 'tables') t,
    jsonb_array_elements(t.value -> 'credentials') c
$$;

-- The credential_refs in the rows a due purge deletes (service role), for
-- the purger to revoke through its CredentialProvider first. in_tenant is
-- false for a ref that doesn't carry the organization; those stay unrevoked.
create or replace function "app_private"."organization_credential_refs"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_entry record;
  v_type text;
  v_refs jsonb;
  v_all jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "app_private"."organization_deletions" x
    where x."tenant_id" = organization_credential_refs.tenant and x."cancelled_at" is null
      and x."purged_at" is null and x."purge_at" <= now()
  ) then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "app_private"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = organization_credential_refs.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  for v_entry in
    select c.name, c.tbl, c.col, c.user_col, t.col as tenant_col
    from "app_private"."data_lifecycle_credentials"() c
    join "app_private"."data_lifecycle_tables"() t on t.subject = 'organization' and t.name = c.name and t.purge
    -- A text column (payment_accounts) holds the name of a credential, not a ref.
    join pg_catalog.pg_attribute r on r.attrelid = to_regclass(c.tbl) and r.attname = c.col
      and r.atttypid = 'pg_catalog.jsonb'::regtype and not r.attisdropped
    order by c.name, c.col
  loop
    select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
    from pg_catalog.pg_attribute a
    where a.attrelid = to_regclass(v_entry.tbl) and a.attname = v_entry.tenant_col and not a.attisdropped;
    execute format(
      'select coalesce(jsonb_agg(jsonb_build_object(''table'', $2, ''column'', $3, ''ref'', r.ref, ''user_id'', r.user_id, ''in_tenant'', not (jsonb_typeof(r.ref -> ''tenant'') is distinct from ''string'' or (r.ref ->> ''tenant'') is distinct from ($1)::text))), ''[]''::jsonb)
       from (select t.%I as ref, %s as user_id from %s t where t.%I = $1::%s) r
       where jsonb_typeof(r.ref) = ''object''',
      v_entry.col,
      case when v_entry.user_col is null then 'null::text' else format('t.%I::text', v_entry.user_col) end,
      v_entry.tbl, v_entry.tenant_col, v_type
    ) into v_refs
    using organization_credential_refs.tenant::text, v_entry.name, v_entry.col;
    v_all := v_all || v_refs;
  end loop;
  return v_all;
end;
$$;
revoke execute on function "app_private"."data_lifecycle_credentials"() from public, anon, authenticated;
revoke execute on function "app_private"."organization_credential_refs"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."data_lifecycle_credentials"() to service_role;
grant execute on function "app_private"."organization_credential_refs"(uuid) to service_role;

create or replace function "app_private"."data_export_object_allowed"(path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  -- Files sit under <export id>/, so the primary key finds the one export.
  select exists (
    select 1 from "app_private"."data_exports" x
    where x."id" = case when split_part(path, '/', 1) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then split_part(path, '/', 1)::uuid end
      and x."bucket" = 'data-exports'
      and x."status" = 'ready'
      and (x."expires_at" is null or x."expires_at" > now())
      and path = any (x."files")
      and (x."requested_by" = auth.uid() or (x."tenant_id" is not null and coalesce(better_supabase.can('tenant', x."tenant_id", 'data_lifecycle.export'), false)))
  )
$$;
revoke execute on function "app_private"."data_export_object_allowed"(text) from public, anon;
grant execute on function "app_private"."data_export_object_allowed"(text) to authenticated, service_role;

create policy bsb_data_exports_select on storage.objects
  for select to authenticated
  using (bucket_id = 'data-exports' and "app_private"."data_export_object_allowed"(name));

-- The caller's own data (subject 'user') or a tenant's (needs the export
-- permission). An open export for the same subject is returned instead
-- of a second one.
create or replace function "app_private"."request_data_export"(subject text default 'user', tenant uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."data_exports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_data_export.subject = 'organization' then
    if request_data_export.tenant is null or not coalesce(better_supabase.can('tenant', request_data_export.tenant, 'data_lifecycle.export'), false) then
      raise exception 'You may not export this organization''s data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
    end if;
    select * into v_row from "app_private"."data_exports" x where x."tenant_id" = request_data_export.tenant and x."subject" = 'organization' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "app_private"."data_exports" ("subject", "tenant_id") values ('organization', request_data_export.tenant) returning * into v_row;
      null;
    end if;
  elsif request_data_export.subject = 'user' then
    select * into v_row from "app_private"."data_exports" x where x."user_id" = auth.uid() and x."subject" = 'user' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "app_private"."data_exports" ("subject", "user_id") values ('user', auth.uid()) returning * into v_row;
      null;
    end if;
  else
    raise exception 'subject must be user or organization' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- A record export's rows, from request_subject_export until the export job
-- writes them: parts maps each file name to its rows.
create table "app_private"."data_export_contents" (
  "export_id" uuid primary key references "app_private"."data_exports" ("id") on delete cascade,
  "parts" jsonb not null default '{}'::jsonb
);
alter table "app_private"."data_export_contents" enable row level security;
revoke all on "app_private"."data_export_contents" from public, anon, authenticated;
grant all on "app_private"."data_export_contents" to service_role;

-- One record's data (subject 'record'): its own row, decrypted through its
-- table's reveal function as the caller, and every installed module's rows
-- attached to it. A record type with an export action needs it; any other
-- needs the export permission in the record's tenant or the record's manage
-- action, and the record's read action when the type has one. Columns the
-- exports leave out and credential columns stay out of the record's row. An
-- open export of the record by the caller is returned instead of a second one.
create or replace function "app_private"."request_subject_export"(subject_type text, subject_id text, format text default 'ndjson')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."data_exports";
  v_tenant uuid;
  v_record jsonb;
  v_name text;
  v_reveal text;
  v_reveal_schema text;
  v_proc text;
  v_arg text;
  v_sealed text[];
  v_plain jsonb;
  v_entry record;
  v_rows jsonb;
  v_parts jsonb := '{}'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_subject_export.format is null or request_subject_export.format not in ('ndjson', 'csv') then
    raise exception 'format must be ndjson or csv' using errcode = '22023', hint = 'DATA_EXPORT_FORMAT';
  end if;
  raise exception 'No record type can be exported' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  if v_record is null or not ((v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'data_lifecycle.export'), false))) then
    raise exception 'You may not export this record' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."data_exports" x
  where x."subject" = 'record' and x."subject_type" = request_subject_export.subject_type
    and x."subject_id" = request_subject_export.subject_id and x."requested_by" = auth.uid()
    and x."status" in ('pending', 'running');
  if v_row."id" is not null then
    return to_jsonb(v_row);
  end if;
  -- Only the owner's reveal function, so one another role created never runs
  -- with this function's rights.
  select pg_catalog.format('%I.%I', n.nspname, p.proname), pg_catalog.format_type(p.proargtypes[0], null),
    array(select a.name from unnest(p.proargnames, p.proargmodes::text[]) with ordinality a(name, mode, n)
      where a.mode = 't' order by a.n offset 1)
  into v_proc, v_arg, v_sealed
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = v_reveal_schema and p.proname = v_reveal and p.pronargs = 1
    and p.proowner = (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user)
  limit 1;
  -- The stored ciphertext never leaves: a caller the reveal returns no row
  -- for gets the record without its encrypted columns.
  if v_proc is not null then
    execute format('select to_jsonb(r.*) from %s(array[$1]::%s) r', v_proc, v_arg) into v_plain
    using request_subject_export.subject_id;
    v_record := (v_record - coalesce(v_sealed, '{}'::text[])) || coalesce(v_plain, '{}'::jsonb);
  end if;
  v_record := v_record
    - array(select o from "app_private"."data_lifecycle_tables"() t, unnest(t.omit) o where t.name = v_name)
    - array(select jsonb_array_elements_text(t.value -> 'omit')
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
        where t.value ->> 'name' = v_name)
    - array(select k from jsonb_object_keys(v_record) k where k ~* 'token|secret|_hash|password|api_key|license_key');
  v_parts := jsonb_build_object(v_name, jsonb_build_array(v_record));
  for v_entry in
    select t.value ->> 'name' as name, t.value ->> 'table' as tbl, t.value -> 'record' as rec,
      array(select jsonb_array_elements_text(t.value -> 'omit')) as omit
    from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
    where t.value ? 'record' and to_regclass(t.value ->> 'table') is not null
  loop
    execute pg_catalog.format(
      'select coalesce(jsonb_agg((to_jsonb(t.*) - $1) order by t.ctid), ''[]''::jsonb) from %s t where t.%I::text = $2 and t.%I::text = $3%s',
      v_entry.tbl, v_entry.rec ->> 'type', v_entry.rec ->> 'id',
      case when v_entry.rec ? 'tenant' then pg_catalog.format(' and ($4 is null or t.%I::text = $4)', v_entry.rec ->> 'tenant') else '' end
    ) into v_rows
    using v_entry.omit, request_subject_export.subject_type, request_subject_export.subject_id, v_tenant::text;
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object(v_entry.name, v_rows);
    end if;
  end loop;
  insert into "app_private"."data_exports" ("subject", "tenant_id", "subject_type", "subject_id", "format")
  values ('record', v_tenant, request_subject_export.subject_type, request_subject_export.subject_id, request_subject_export.format)
  returning * into v_row;
  insert into "app_private"."data_export_contents" ("export_id", "parts") values (v_row."id", v_parts);
  null;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "app_private"."request_subject_export"(text, text, text) from public, anon;
grant execute on function "app_private"."request_subject_export"(text, text, text) to authenticated, service_role;

create or replace function "app_private"."list_data_exports"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."requested_at" desc, x."id"), '[]'::jsonb)
  from "app_private"."data_exports" x
  where case when list_data_exports.tenant is null
    then (x."subject" = 'user' and x."user_id" = auth.uid()) or (x."subject" = 'record' and x."tenant_id" is null and x."requested_by" = auth.uid())
    else x."tenant_id" = list_data_exports.tenant
  end
$$;

create or replace function "app_private"."get_data_export"(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x.*) from "app_private"."data_exports" x where x."id" = get_data_export.id
$$;

-- Starts a pending (or failed) export and returns it with the tables to
-- read (service role).
create or replace function "app_private"."claim_data_export"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "app_private"."data_exports" x set "status" = 'running', "error" = null
  where x."id" = claim_data_export.id and x."status" in ('pending', 'failed')
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  return to_jsonb(v_row) || jsonb_build_object('tables', case when v_row."subject"::text = 'record' then (select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb)
      from "app_private"."data_export_contents" c, jsonb_object_keys(c."parts") k(key)
      where c."export_id" = v_row."id") else (
    select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb)
    from "app_private"."data_lifecycle_tables"() t
    where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
  ) end);
end;
$$;

-- A page of the subject's rows in one table, after the ctid `after`
-- (service role): { rows, after }, with after null on the last page.
create or replace function "app_private"."data_export_rows"(id uuid, table_name text, after text default null, page_size integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."data_exports";
  v_table record;
  v_type text;
  v_rows jsonb;
  v_after text;
  v_offset integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."data_exports" x where x."id" = data_export_rows.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  if v_row."subject"::text = 'record' then
    select c."parts" -> data_export_rows.table_name into v_rows
    from "app_private"."data_export_contents" c where c."export_id" = v_row."id";
    if v_rows is null or jsonb_typeof(v_rows) <> 'array' then
      raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
    end if;
    v_offset := coalesce(nullif(data_export_rows.after, '')::integer, 0);
    return jsonb_build_object(
      'rows', (select coalesce(jsonb_agg(r.value order by r.n), '[]'::jsonb)
        from jsonb_array_elements(v_rows) with ordinality r(value, n)
        where r.n > v_offset and r.n <= v_offset + greatest(1, least(data_export_rows.page_size, 10000))),
      'after', case when v_offset + greatest(1, least(data_export_rows.page_size, 10000)) < jsonb_array_length(v_rows) then (v_offset + greatest(1, least(data_export_rows.page_size, 10000)))::text end
    );
  end if;
  select * into v_table from "app_private"."data_lifecycle_tables"() t
  where t.subject = v_row."subject" and t.name = data_export_rows.table_name and t.exported;
  if v_table.tbl is null or to_regclass(v_table.tbl) is null then
    raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
  end if;
  select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
  from pg_catalog.pg_attribute a
  where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
  execute format(
    'select coalesce(jsonb_agg((to_jsonb(p.*) - ''_ctid'') - $4::text[] order by p._ctid), ''[]''::jsonb), max(p._ctid)::text, count(*)
     from (select t.ctid as _ctid, t.* from %s t where t.%I = $1::%s and ($2::tid is null or t.ctid > $2::tid) order by t.ctid limit $3) p',
    v_table.tbl, v_table.col, v_type
  ) into v_rows, v_after
  using case when v_row."subject" = 'user' then v_row."user_id"::text else v_row."tenant_id"::text end,
    data_export_rows.after, greatest(1, least(data_export_rows.page_size, 10000)), coalesce(v_table.omit, '{}');
  return jsonb_build_object(
    'rows', v_rows,
    'after', case when jsonb_array_length(v_rows) < greatest(1, least(data_export_rows.page_size, 10000)) then null else v_after end
  );
end;
$$;


-- The columns of a running export's tables (service role). Each entry: name,
-- columns (name, type, nullable and the labels of an enum, without the omitted
-- ones), keyColumns (the primary key) and references (its foreign keys to other
-- exported tables). A record export has no tables of its own, so its list is
-- empty.
create or replace function "app_private"."data_export_columns"(id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."data_exports" x where x."id" = data_export_columns.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  return (
    with listed as (
      select t.name, coalesce(t.omit, '{}') as omit, to_regclass(t.tbl) as oid
      from "app_private"."data_lifecycle_tables"() t
      where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'name', l.name,
      'columns', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'name', a.attname,
          'type', pg_catalog.format_type(b.oid, null),
          'nullable', not (a.attnotnull or t.typnotnull),
          'values', (
            select jsonb_agg(v.enumlabel order by v.enumsortorder)
            from pg_catalog.pg_enum v where v.enumtypid in (b.oid, b.typelem)
          )
        ) order by a.attnum), '[]'::jsonb)
        from pg_catalog.pg_attribute a
        join pg_catalog.pg_type t on t.oid = a.atttypid
        join pg_catalog.pg_type b on b.oid = case when t.typtype = 'd' then t.typbasetype else t.oid end
        where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped and a.attname <> all (l.omit)
      ),
      'keyColumns', (
        select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
        join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
        where c.conrelid = l.oid and c.contype = 'p'
      ),
      'references', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'table', o.name,
          'columns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.conkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
          ),
          'targetColumns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.confkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.confrelid and a.attnum = k.attnum
          )
        ) order by c.conname), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        join listed o on o.oid = c.confrelid
        where c.conrelid = l.oid and c.contype = 'f' and c.conparentid = 0
      )
    ) order by l.name), '[]'::jsonb)
    from listed l
  );
end;
$$;
revoke execute on function "app_private"."data_export_columns"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."data_export_columns"(uuid) to service_role;

create or replace function "app_private"."complete_data_export"(id uuid, files text[])
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "app_private"."data_exports" x set "status" = 'ready', "files" = complete_data_export.files,
    "completed_at" = now(), "expires_at" = now() + '7 days'::interval
  where x."id" = complete_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  delete from "app_private"."data_export_contents" c where c."export_id" = v_row."id";
  null;
  return to_jsonb(v_row);
end;
$$;

create or replace function "app_private"."fail_data_export"(id uuid, error text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "app_private"."data_exports" x set "status" = 'failed', "error" = fail_data_export.error, "completed_at" = now()
  where x."id" = fail_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Schedules the purge after the grace period and disables the tenant.
-- Needs the delete permission; requesting again moves the purge date.
create or replace function "app_private"."request_organization_deletion"(tenant uuid, grace interval default '30 days'::interval)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."organization_deletions";
  v_disabled boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', request_organization_deletion.tenant, 'organization.delete'), false) then
    raise exception 'You may not delete this organization' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if request_organization_deletion.grace < interval '0' then
    raise exception 'grace must not be negative' using errcode = '22023', hint = 'ORGANIZATION_DELETION_GRACE';
  end if;
  if exists (select 1 from "app_private"."organization_deletions" x where x."tenant_id" = request_organization_deletion.tenant and x."purged_at" is not null) then
    raise exception 'The organization was already purged' using errcode = 'P0002', hint = 'ORGANIZATION_PURGED';
  end if;
  v_disabled := false;
  insert into "app_private"."organization_deletions" as x ("tenant_id", "requested_by", "purge_at", "previously_disabled")
  values (request_organization_deletion.tenant, auth.uid(), now() + request_organization_deletion.grace, coalesce(v_disabled, false))
  on conflict ("tenant_id") do update set
    "requested_by" = excluded."requested_by",
    "requested_at" = now(),
    "purge_at" = excluded."purge_at",
    "previously_disabled" = case when x."cancelled_at" is null then x."previously_disabled" else excluded."previously_disabled" end,
    "cancelled_at" = null
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- The requester, a member holding the cancelDelete permission or the service
-- role cancels a pending purge. The tenant is disabled meanwhile, so this
-- asks member_can_while_deleting, which skips the disabled-tenant check.
create or replace function "app_private"."cancel_organization_deletion"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."organization_deletions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."organization_deletions" x
  where x."tenant_id" = cancel_organization_deletion.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."requested_by" = auth.uid(), false) or coalesce(better_supabase.member_can_while_deleting(auth.uid(), cancel_organization_deletion.tenant, 'organization.delete'), false)) then
    raise exception 'You may not cancel this deletion' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  update "app_private"."organization_deletions" x set "cancelled_at" = now()
  where x."tenant_id" = v_row."tenant_id"
  returning * into v_row;
  
  null;
  return to_jsonb(v_row);
end;
$$;

-- The pending deletion, for the organization's members.
create or replace function "app_private"."organization_deletion"(tenant uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select to_jsonb(x.*) from "app_private"."organization_deletions" x
  where x."tenant_id" = organization_deletion.tenant
    and x."cancelled_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = organization_deletion.tenant and mm."user_id" = auth.uid()))
$$;

-- The pending deletions of several organizations in one call, for their
-- members. A list page reads every organization the caller belongs to without
-- one round trip per organization. At most 1000 organizations per call. It runs
-- as the caller and asks organization_deletion for each one, which keeps that
-- function's membership check.
create or replace function "app_private"."organization_deletions_of"(tenants uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.deletion), '[]'::jsonb)
  from unnest(organization_deletions_of.tenants[1:1000]) as t(tenant)
  cross join lateral (select "app_private"."organization_deletion"(t.tenant) as deletion) x
  where x.deletion is not null
$$;

create or replace function "app_private"."due_organization_deletions"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."purge_at"), '[]'::jsonb)
  from (
    select * from "app_private"."organization_deletions" y
    where y."purge_at" <= now() and y."cancelled_at" is null and y."purged_at" is null
    order by y."purge_at"
    limit greatest(1, least(due_organization_deletions.max_rows, 1000))
  ) x
$$;

-- Deletes a due organization's rows (service role): the app's
-- on_organization_purge(tenant) hook first, then each purged table, then
-- the organization. Returns { organizationId, deleted: { table: rows } }.
create or replace function "app_private"."purge_organization"(tenant uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "app_private"."organization_deletions";
  v_table record;
  v_type text;
  v_count bigint;
  v_deleted jsonb := '{}'::jsonb;
  v_pending text[];
  v_tables jsonb;
  v_left text[];
  v_name text;
  v_pass integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  select * into v_row from "app_private"."organization_deletions" x
  where x."tenant_id" = purge_organization.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null or v_row."purge_at" > now() then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "app_private"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = purge_organization.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  -- Held fiscal rows move to the archive before anything is deleted.
  perform "app_private"."archive_fiscal_rows"(purge_organization.tenant::text);
  declare
    v_hook regprocedure := to_regprocedure('"public"."on_organization_purge"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using purge_organization.tenant;
    end if;
  end;
  -- Tables go in reverse order; a table whose rows another table still
  -- references (a restricting foreign key) waits for a later pass.
  select coalesce(array_agg(t.name order by t.n desc), '{}'),
    coalesce(jsonb_object_agg(t.name, jsonb_build_object('tbl', t.tbl, 'col', t.col) order by t.n desc), '{}'::jsonb)
  into v_pending, v_tables
  from "app_private"."data_lifecycle_tables"() with ordinality as t(subject, name, tbl, col, purge, omit, exported, n)
  where t.subject = 'organization' and t.purge and to_regclass(t.tbl) is not null
      and to_regclass(t.tbl) <> to_regclass('"app_private"."organization_deletions"');
  perform set_config('better_supabase.purge_tenant', purge_organization.tenant::text, true);
  for v_pass in 1..10 loop
    exit when cardinality(v_pending) = 0;
    v_left := '{}';
    foreach v_name in array v_pending loop
      select x.tbl, x.col into v_table from jsonb_to_record(v_tables -> v_name) as x(tbl text, col text);
      select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
      begin
        execute format('delete from %s t where t.%I = $1::%s', v_table.tbl, v_table.col, v_type)
          using purge_organization.tenant::text;
        get diagnostics v_count = row_count;
        v_deleted := v_deleted || jsonb_build_object(v_name, coalesce((v_deleted ->> v_name)::bigint, 0) + v_count);
      exception when foreign_key_violation or restrict_violation or check_violation then
        -- Another table's rows still point here (or a set null action breaks
        -- a check on them): try again after the other tables.
        v_left := v_left || v_name;
      end;
    end loop;
    if v_left = v_pending then
      raise exception 'Rows in % still have references the purge does not delete', array_to_string(v_left, ', ')
        using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
    end if;
    v_pending := v_left;
  end loop;
  perform set_config('better_supabase.purge_tenant', '', true);
  update "app_private"."organization_deletions" x set "purged_at" = now() where x."tenant_id" = v_row."tenant_id" returning * into v_row;
  
  null;
  return jsonb_build_object('organizationId', v_row."tenant_id"::text, 'deleted', v_deleted);
end;
$$;

-- Exports past expires_at, oldest first, with their files, for the purger to
-- remove from Storage before forget_data_exports drops the rows.
create or replace function "app_private"."expired_data_exports"(max_rows integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'bucket', x."bucket", 'files', to_jsonb(x."files")) order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "app_private"."data_exports" y
    where y."expires_at" < now()
    order by y."expires_at"
    limit greatest(1, least(coalesce(max_rows, 100), 1000))
  ) x
$$;

-- Deletes the export rows (their files are already gone); returns how many.
create or replace function "app_private"."forget_data_exports"(ids uuid[])
returns integer
language sql
security definer
set search_path = ''
as $$
  with removed as (
    delete from "app_private"."data_exports" x where x."id" = any (forget_data_exports.ids) and x."expires_at" < now() returning 1
  )
  select count(*)::integer from removed
$$;

revoke execute on function "app_private"."expired_data_exports"(integer) from public, anon, authenticated;
revoke execute on function "app_private"."forget_data_exports"(uuid[]) from public, anon, authenticated;
grant execute on function "app_private"."expired_data_exports"(integer) to service_role;

-- Anonymizes the rows blocks.data-lifecycle.options.anonymize names once
-- their time is up (service role): at most max_rows per rule, each row once,
-- marked with the time. Returns { table: rows }.
create or replace function "app_private"."anonymize_due"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role anonymizes rows' using errcode = '42501', hint = 'DATA_ANONYMIZE_FORBIDDEN';
  end if;
  return v_done;
end;
$$;
revoke execute on function "app_private"."anonymize_due"(integer) from public, anon, authenticated;
grant execute on function "app_private"."anonymize_due"(integer) to service_role;

grant execute on function "app_private"."forget_data_exports"(uuid[]) to service_role;
revoke execute on function "app_private"."data_lifecycle_tables"() from public, anon, authenticated;
revoke execute on function "app_private"."request_data_export"(text, uuid) from public, anon;
revoke execute on function "app_private"."list_data_exports"(uuid) from public, anon;
revoke execute on function "app_private"."get_data_export"(uuid) from public, anon;
revoke execute on function "app_private"."claim_data_export"(uuid) from public, anon, authenticated;
revoke execute on function "app_private"."data_export_rows"(uuid, text, text, integer) from public, anon, authenticated;
revoke execute on function "app_private"."complete_data_export"(uuid, text[]) from public, anon, authenticated;
revoke execute on function "app_private"."fail_data_export"(uuid, text) from public, anon, authenticated;
revoke execute on function "app_private"."request_organization_deletion"(uuid, interval) from public, anon;
revoke execute on function "app_private"."cancel_organization_deletion"(uuid) from public, anon;
revoke execute on function "app_private"."organization_deletion"(uuid) from public, anon;
revoke execute on function "app_private"."organization_deletions_of"(uuid[]) from public, anon;
revoke execute on function "app_private"."due_organization_deletions"(integer) from public, anon, authenticated;
revoke execute on function "app_private"."purge_organization"(uuid) from public, anon, authenticated;
grant execute on function "app_private"."data_lifecycle_tables"() to service_role;
grant execute on function "app_private"."request_data_export"(text, uuid) to authenticated, service_role;
grant execute on function "app_private"."list_data_exports"(uuid) to authenticated, service_role;
grant execute on function "app_private"."get_data_export"(uuid) to authenticated, service_role;
grant execute on function "app_private"."claim_data_export"(uuid) to service_role;
grant execute on function "app_private"."data_export_rows"(uuid, text, text, integer) to service_role;
grant execute on function "app_private"."complete_data_export"(uuid, text[]) to service_role;
grant execute on function "app_private"."fail_data_export"(uuid, text) to service_role;
grant execute on function "app_private"."request_organization_deletion"(uuid, interval) to authenticated, service_role;
grant execute on function "app_private"."cancel_organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "app_private"."organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "app_private"."organization_deletions_of"(uuid[]) to authenticated, service_role;
grant execute on function "app_private"."due_organization_deletions"(integer) to service_role;
grant execute on function "app_private"."purge_organization"(uuid) to service_role;

-- Evidence of retention bound to a record type: one row per record a rule of
-- blocks.data-lifecycle.options.recordRetention anonymized or deleted, with
-- the reference date, the period it kept the record for and what changed.
-- A record with a row here is never processed again for the same kind.
create table "app_private"."retention_log" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_retention_log_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "subject_type" text not null,
  "subject_id" text not null,
  "action" text not null constraint bsb_retention_log_action_check check ("action" in ('anonymized', 'deleted')),
  "reference_at" timestamptz not null,
  "keep" interval not null,
  "details" jsonb not null default '{}'::jsonb,
  "applied_at" timestamptz not null default now()
);
create unique index retention_log_subject_idx on "app_private"."retention_log" ("tenant_id", "subject_type", "subject_id", "kind");
alter table "app_private"."retention_log" enable row level security;
revoke all on "app_private"."retention_log" from public, anon, authenticated;
grant all on "app_private"."retention_log" to service_role;

-- Applies blocks.data-lifecycle.options.recordRetention (service role): per
-- rule, at most batch records whose reference date is older than the tenant's
-- retention policy for the rule's kind (or the rule's keep). A legal hold on
-- the kind, the record type's held column and a restriction of processing keep
-- a record. Writes one retention_log row per record. Returns { applied: { type:
-- records }, skipped: { type: records a constraint stopped } }.
create or replace function "app_private"."apply_record_retention"(batch integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
  v_skipped jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role applies record retention' using errcode = '42501', hint = 'DATA_RETENTION_FORBIDDEN';
  end if;
  return jsonb_build_object('applied', v_done, 'skipped', v_skipped);
end;
$$;
revoke execute on function "app_private"."apply_record_retention"(integer) from public, anon, authenticated;
grant execute on function "app_private"."apply_record_retention"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."fiscal_archive" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "app_private"."fiscal_archive" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."fiscal_archive" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."fiscal_archive" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "data_exports_tenant_idx" on "app_private"."data_exports" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."retention_policies"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."fiscal_retention_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What data-lifecycle declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_data_lifecycle"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"data-lifecycle","level":3,"operations":{"export":"data_lifecycle.export","delete":"organization.delete","cancelDelete":"organization.delete"},"tables":[
  {"name":"app_private.retention_policies","table":"\"app_private\".\"retention_policies\"","tenant":"tenant_id","export":false},
  {"name":"app_private.retention_log","table":"\"app_private\".\"retention_log\"","tenant":"tenant_id","export":false},
  {"name":"app_private.data_subject_requests","table":"\"app_private\".\"data_subject_requests\"","tenant":"tenant_id","export":false},
  {"name":"app_private.fiscal_retention_settings","table":"\"app_private\".\"fiscal_retention_settings\"","tenant":"tenant_id","export":false},
  {"name":"app_private.fiscal_retained","table":"\"app_private\".\"fiscal_retained\"","tenant":"tenant_id","export":false},
  {"name":"app_private.fiscal_archive","table":"\"app_private\".\"fiscal_archive\"","tenant":"tenant_id","purge":false,"export":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_data_lifecycle"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_data_lifecycle"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block-data data-lifecycle
-- @bsb-hash sha256:4be7b562b329fb1dcc8c097c69ed02653d72ed28de7977837395eae08871c466
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into storage.buckets (id, name, public)
values ('data-exports', 'data-exports', false)
on conflict (id) do nothing;

insert into better_supabase.blocks (name, version, mode)
values ('data-lifecycle', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block data-lifecycle@11 managed
-- @bsb-hash sha256:89f3579a711389b48ce3da1a5bfb8b0cc4e736e0acb4d8dd060f06f49ef69902
-- Data exports per user or organization from every installed module's tables and the app's, written to a private bucket by the app's export job, and organization deletion with a grace period that disables the tenant before a purge job deletes its rows.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Exports of a user's or an organization's data, written by the app's
-- export job as one NDJSON file per table under {id}/ in the data-exports bucket.
create table "better_supabase"."data_exports" (
  "id" uuid primary key default gen_random_uuid(),
  "subject" text not null,
  "user_id" uuid references auth.users (id) on delete cascade,
  "tenant_id" uuid,
  "status" text not null default 'pending' constraint bsb_data_exports_status_check check ("status" in ('pending', 'running', 'ready', 'failed')),
  "bucket" text not null default 'data-exports',
  "files" text[] not null default '{}',
  "error" text,
  "requested_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "requested_at" timestamptz not null default now(),
  "completed_at" timestamptz,
  "expires_at" timestamptz
);
alter table "better_supabase"."data_exports" add column "subject_type" text;
alter table "better_supabase"."data_exports" add column "subject_id" text;
alter table "better_supabase"."data_exports" add column "format" text;
alter table "better_supabase"."data_exports" add constraint "bsb_data_exports_subject" check (case "subject"
  when 'user' then "user_id" is not null and "tenant_id" is null and "subject_type" is null and "subject_id" is null
  when 'organization' then "tenant_id" is not null and "user_id" is null and "subject_type" is null and "subject_id" is null
  when 'record' then "subject_type" is not null and "subject_id" is not null and "user_id" is null
  else false
end);
alter table "better_supabase"."data_exports" add constraint "bsb_data_exports_format" check ("format" is null or "format" in ('ndjson', 'csv'));
create unique index "data_exports_open_record_idx" on "better_supabase"."data_exports" ("subject_type", "subject_id", "requested_by") where "status" in ('pending', 'running') and "subject" = 'record';
create unique index data_exports_open_user_idx on "better_supabase"."data_exports" ("user_id") where "status" in ('pending', 'running') and "subject" = 'user';
create unique index data_exports_open_tenant_idx on "better_supabase"."data_exports" ("tenant_id") where "status" in ('pending', 'running') and "subject" = 'organization';
create index data_exports_requested_by_idx on "better_supabase"."data_exports" ("requested_by");
create index data_exports_user_idx on "better_supabase"."data_exports" ("user_id") where "user_id" is not null;
alter table "better_supabase"."data_exports" enable row level security;
revoke all on "better_supabase"."data_exports" from public, anon, authenticated;
grant select on "better_supabase"."data_exports" to authenticated;
grant all on "better_supabase"."data_exports" to service_role;
create policy bsb_data_exports_read on "better_supabase"."data_exports"
  for select to authenticated
  using ("requested_by" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('data_lifecycle.export'))));

-- Organizations waiting for their purge. Requesting disables the tenant
-- through the access contract; cancelling enables it again unless it was
-- disabled before.
create table "better_supabase"."organization_deletions" (
  "tenant_id" uuid primary key,
  "requested_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "requested_at" timestamptz not null default now(),
  "purge_at" timestamptz not null,
  "cancelled_at" timestamptz,
  "purged_at" timestamptz,
  "previously_disabled" boolean not null default false,
  "disabled_at" timestamptz
);
create index organization_deletions_due_idx on "better_supabase"."organization_deletions" ("purge_at") where "cancelled_at" is null and "purged_at" is null;
create index organization_deletions_requested_by_idx on "better_supabase"."organization_deletions" ("requested_by") where "requested_by" is not null;
alter table "better_supabase"."organization_deletions" enable row level security;
revoke all on "better_supabase"."organization_deletions" from public, anon, authenticated;
grant all on "better_supabase"."organization_deletions" to service_role;

-- How long each kind of record is kept: for one tenant, for the tenants
-- on a plan, or for every tenant (both null). A purge keeps a row while
-- retention_for says so, whatever its own older_than argument.
create table "better_supabase"."retention_policies" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "plan" text,
  "kind" text not null constraint bsb_retention_policies_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "keep" interval not null constraint bsb_retention_policies_keep_check check ("keep" > interval '0'),
  "updated_at" timestamptz not null default now(),
  constraint bsb_retention_policies_check check ("tenant_id" is null or "plan" is null),
  unique nulls not distinct ("kind", "tenant_id", "plan")
);
create index retention_policies_tenant_idx on "better_supabase"."retention_policies" ("tenant_id");
alter table "better_supabase"."retention_policies" enable row level security;
revoke all on "better_supabase"."retention_policies" from public, anon, authenticated;
grant all on "better_supabase"."retention_policies" to service_role;

-- Legal holds: while one is active (released_at null), no purge deletes
-- the records it covers. A null tenant holds every tenant, a null kind
-- every kind.
create table "better_supabase"."legal_holds" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid,
  "kind" text constraint bsb_legal_holds_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "reason" text not null constraint bsb_legal_holds_reason_check check (length("reason") >= 1 and length("reason") <= 1000),
  "placed_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "placed_at" timestamptz not null default now(),
  "released_by" uuid references auth.users (id) on delete set null,
  "released_at" timestamptz
);
create index legal_holds_tenant_idx on "better_supabase"."legal_holds" ("tenant_id");
create index legal_holds_active_idx on "better_supabase"."legal_holds" ("tenant_id", "kind") where "released_at" is null;
create index legal_holds_placed_by_idx on "better_supabase"."legal_holds" ("placed_by") where "placed_by" is not null;
create index legal_holds_released_by_idx on "better_supabase"."legal_holds" ("released_by") where "released_by" is not null;
alter table "better_supabase"."legal_holds" enable row level security;
revoke all on "better_supabase"."legal_holds" from public, anon, authenticated;
grant all on "better_supabase"."legal_holds" to service_role;

-- The tenant's policy for a kind, else its plan's (the shortest when it has
-- several plans), else the policy for every tenant; null without one.
create or replace function "better_supabase"."retention_for"(kind text, tenant text default null)
returns interval
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_keep interval;
begin
  if retention_for.tenant is not null then
    select x."keep" into v_keep from "better_supabase"."retention_policies" x
    where x."kind" = retention_for.kind and x."tenant_id"::text = retention_for.tenant;
    if v_keep is not null then
      return v_keep;
    end if;
    
  end if;
  select x."keep" into v_keep from "better_supabase"."retention_policies" x
  where x."kind" = retention_for.kind and x."tenant_id" is null and x."plan" is null;
  return v_keep;
end;
$$;

-- The shortest time any policy keeps a kind, so a purge can bound its scan
-- on the timestamp index before it asks retention_for per row.
create or replace function "better_supabase"."retention_floor"(kind text)
returns interval
language sql
stable
security definer
set search_path = ''
as $$
  select min(x."keep") from "better_supabase"."retention_policies" x where x."kind" = retention_floor.kind
$$;

-- Whether an active hold covers the kind for the tenant. A null tenant (a
-- row that belongs to no tenant) is covered only by a hold on every tenant.
create or replace function "better_supabase"."is_held"(kind text, tenant text default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind" = is_held.kind)
      and (x."tenant_id" is null or x."tenant_id"::text = is_held.tenant)
  )
$$;

-- retention_for and is_held for a purge's where clause: answered once per
-- tenant and statement, kept in a transaction-local setting under the
-- statement's timestamp, so a purge of a million rows asks the policy tables once
-- per tenant instead of once per row. A later statement in the same transaction
-- reads the tables again.
create or replace function "better_supabase"."retention_for_memo"(kind text, tenant text default null)
returns interval
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'rf' || md5(statement_timestamp()::text || retention_for_memo.kind || coalesce(retention_for_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_keep interval;
begin
  if v_memo is not null then
    return nullif(v_memo, '-')::interval;
  end if;
  v_keep := "better_supabase"."retention_for"(retention_for_memo.kind, retention_for_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, coalesce(v_keep::text, '-'));
  return v_keep;
end;
$$;

create or replace function "better_supabase"."is_held_memo"(kind text, tenant text default null)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'ih' || md5(statement_timestamp()::text || is_held_memo.kind || coalesce(is_held_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_held boolean;
begin
  if v_memo is not null then
    return v_memo = 't';
  end if;
  v_held := "better_supabase"."is_held"(is_held_memo.kind, is_held_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, case when v_held then 't' else 'f' end);
  return v_held;
end;
$$;

-- Before when every tenant's rows of a kind may go, so a purge can drop a
-- whole partition: null while any hold covers the kind, else the longest
-- policy or the fallback, whichever keeps more.
create or replace function "better_supabase"."retention_cutoff"(kind text, fallback interval)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select case when exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind" = retention_cutoff.kind)
  ) then null else now() - greatest(
    fallback,
    (select max(x."keep") from "better_supabase"."retention_policies" x where x."kind" = retention_cutoff.kind)
  ) end
$$;

create or replace function "better_supabase"."set_retention_policy"(kind text, keep interval, tenant uuid default null, plan text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."retention_policies";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  insert into "better_supabase"."retention_policies" as x ("kind", "keep", "tenant_id", "plan")
  values (set_retention_policy.kind, set_retention_policy.keep, set_retention_policy.tenant, set_retention_policy.plan)
  on conflict ("kind", "tenant_id", "plan") do update set
    "keep" = excluded."keep",
    "updated_at" = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."delete_retention_policy"(kind text, tenant uuid default null, plan text default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role removes retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  delete from "better_supabase"."retention_policies" x
  where x."kind" = delete_retention_policy.kind
    and x."tenant_id" is not distinct from delete_retention_policy.tenant
    and x."plan" is not distinct from delete_retention_policy.plan;
  return found;
end;
$$;

create or replace function "better_supabase"."list_retention_policies"(kind text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."kind", x."tenant_id" nulls first, x."plan" nulls first), '[]'::jsonb)
  from "better_supabase"."retention_policies" x
  where list_retention_policies.kind is null or x."kind" = list_retention_policies.kind
$$;

create or replace function "better_supabase"."place_legal_hold"(reason text, tenant uuid default null, kind text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role places legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  insert into "better_supabase"."legal_holds" ("reason", "tenant_id", "kind", "placed_by")
  values (place_legal_hold.reason, place_legal_hold.tenant, place_legal_hold.kind, auth.uid())
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Releasing keeps the row, so the holds stay on record.
create or replace function "better_supabase"."release_legal_hold"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role releases legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  update "better_supabase"."legal_holds" x set "released_at" = now(), "released_by" = auth.uid()
  where x."id" = release_legal_hold.id and x."released_at" is null
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  null;
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."list_legal_holds"(include_released boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."placed_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."legal_holds" x
  where list_legal_holds.include_released or x."released_at" is null
$$;

revoke execute on function "better_supabase"."retention_for"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_floor"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."is_held"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_for_memo"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."is_held_memo"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_cutoff"(text, interval) from public, anon, authenticated;
revoke execute on function "better_supabase"."set_retention_policy"(text, interval, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."delete_retention_policy"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_retention_policies"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."place_legal_hold"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."release_legal_hold"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_legal_holds"(boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."retention_for"(text, text) to service_role;
grant execute on function "better_supabase"."retention_floor"(text) to service_role;
grant execute on function "better_supabase"."is_held"(text, text) to service_role;
grant execute on function "better_supabase"."retention_for_memo"(text, text) to service_role;
grant execute on function "better_supabase"."is_held_memo"(text, text) to service_role;
grant execute on function "better_supabase"."retention_cutoff"(text, interval) to service_role;
grant execute on function "better_supabase"."set_retention_policy"(text, interval, uuid, text) to service_role;
grant execute on function "better_supabase"."delete_retention_policy"(text, uuid, text) to service_role;
grant execute on function "better_supabase"."list_retention_policies"(text) to service_role;
grant execute on function "better_supabase"."place_legal_hold"(text, uuid, text) to service_role;
grant execute on function "better_supabase"."release_legal_hold"(uuid) to service_role;
grant execute on function "better_supabase"."list_legal_holds"(boolean) to service_role;

-- Deletes the rows of the storage limitation kinds whose retention policy has
-- run out (service role): rejected and withdrawn job applications, mail opens
-- and clicks, call recordings and enrichment data, each only when its module is
-- installed. At most batch rows per kind and call. A legal hold on the kind or a
-- restriction of processing on the row's record keeps it. Returns { kind: rows,
-- objects: [{ bucket, path }] }, the Storage objects of deleted recordings for
-- the caller to remove.
create or replace function "better_supabase"."purge_expired_records"(batch integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_objects jsonb := '[]'::jsonb;
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges expired records' using errcode = '42501', hint = 'DATA_PURGE_FORBIDDEN';
  end if;
  return v_done || jsonb_build_object('objects', v_objects);
end;
$$;
revoke execute on function "better_supabase"."purge_expired_records"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."purge_expired_records"(integer) to service_role;

-- Fiscal retention: how long each organization keeps its invoices, entries
-- and payments, counted from the end of their fiscal year. extended is the
-- 10-year flag (real estate, OSS supplies); the default is 7 years.
create table "better_supabase"."fiscal_retention_settings" (
  "tenant_id" uuid primary key,
  "extended" boolean not null default false,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."fiscal_retention_settings" enable row level security;
revoke all on "better_supabase"."fiscal_retention_settings" from public, anon, authenticated;
grant all on "better_supabase"."fiscal_retention_settings" to service_role;

-- The date until which each held row must stay, by table and row key. An
-- authorization layer compares retain_until with the clock before it lets a
-- caller delete the row. stamp_fiscal_retention keeps it current and only ever
-- extends it.
create table "better_supabase"."fiscal_retained" (
  "tenant_id" uuid not null,
  "table_name" text not null,
  "row_key" text not null,
  "retain_until" date not null,
  "stamped_at" timestamptz not null default now(),
  primary key ("table_name", "row_key")
);
create index fiscal_retained_tenant_idx on "better_supabase"."fiscal_retained" ("tenant_id");
alter table "better_supabase"."fiscal_retained" enable row level security;
revoke all on "better_supabase"."fiscal_retained" from public, anon, authenticated;
grant all on "better_supabase"."fiscal_retained" to service_role;

-- The held rows of a purged organization, kept as JSON until retain_until.
-- Only the service role and platform staff read it.
create table "better_supabase"."fiscal_archive" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "table_name" text not null,
  "row_key" text not null,
  "row_data" jsonb not null,
  "retain_until" date not null,
  "archived_at" timestamptz not null default now(),
  unique ("table_name", "row_key")
);
create index fiscal_archive_tenant_idx on "better_supabase"."fiscal_archive" ("tenant_id", "id");
create index fiscal_archive_retain_idx on "better_supabase"."fiscal_archive" ("retain_until");
alter table "better_supabase"."fiscal_archive" enable row level security;
revoke all on "better_supabase"."fiscal_archive" from public, anon, authenticated;
grant select on "better_supabase"."fiscal_archive" to authenticated;
grant all on "better_supabase"."fiscal_archive" to service_role;

-- The last day a row dated on_date must be kept: the end of its fiscal year
-- (the month fiscalYearEnd closes it) plus the organization's retention years.
create or replace function "better_supabase"."fiscal_retain_until"(tenant text, on_date date)
returns date
language sql
stable
security invoker
set search_path = ''
as $$
  select (
    make_date(
      extract(year from fiscal_retain_until.on_date)::integer
        + case when extract(month from fiscal_retain_until.on_date) > 12 then 1 else 0 end,
      12, 1
    ) + interval '1 month - 1 day'
    + make_interval(years => case when exists (
      select 1 from "better_supabase"."fiscal_retention_settings" x where x."tenant_id"::text = fiscal_retain_until.tenant and x."extended"
    ) then 10 else 7 end)
  )::date
$$;

-- Sets the 10-year flag for an organization (service role). Restamping extends
-- the rows already held; it never shortens a period.
create or replace function "better_supabase"."set_fiscal_retention"(tenant uuid, extended boolean)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."fiscal_retention_settings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  insert into "better_supabase"."fiscal_retention_settings" as x ("tenant_id", "extended")
  values (set_fiscal_retention.tenant, set_fiscal_retention.extended)
  on conflict ("tenant_id") do update set "extended" = excluded."extended", "updated_at" = now()
  returning * into v_row;
  perform "better_supabase"."fiscal_stamp"(set_fiscal_retention.tenant::text);
  return to_jsonb(v_row);
end;
$$;

-- An organization's fiscal retention: the flag, the years, the rows held and
-- archived, and the last day any of them must be kept.
create or replace function "better_supabase"."get_fiscal_retention"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'extended', coalesce((select x."extended" from "better_supabase"."fiscal_retention_settings" x where x."tenant_id" = get_fiscal_retention.tenant), false),
    'years', case when coalesce((select x."extended" from "better_supabase"."fiscal_retention_settings" x where x."tenant_id" = get_fiscal_retention.tenant), false) then 10 else 7 end,
    'held', (select count(*) from "better_supabase"."fiscal_retained" k where k."tenant_id" = get_fiscal_retention.tenant),
    'archived', (select count(*) from "better_supabase"."fiscal_archive" k where k."tenant_id" = get_fiscal_retention.tenant),
    'retainUntil', (select max(m) from (
      select max(k."retain_until") as m from "better_supabase"."fiscal_retained" k where k."tenant_id" = get_fiscal_retention.tenant
      union all
      select max(k."retain_until") from "better_supabase"."fiscal_archive" k where k."tenant_id" = get_fiscal_retention.tenant
    ) u)
  )
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare. No caller check: only erase_data_subject
-- and the service-role functions below run it.
create or replace function "better_supabase"."fiscal_stamp"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  return v_done;
end;
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare (service role). Run it after rows are
-- issued or posted; deleting an organization and erasing a person stamp first.
-- Returns { table: rows stamped }.
create or replace function "better_supabase"."stamp_fiscal_retention"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role stamps fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  return "better_supabase"."fiscal_stamp"(stamp_fiscal_retention.tenant);
end;
$$;

-- Copies the held rows of a tenant to the archive, stamping them first
-- (service role). purge_organization calls it before it deletes anything, and
-- the purger calls it before the archive export. Returns { table: rows copied }.
create or replace function "better_supabase"."archive_fiscal_rows"(tenant text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role archives fiscal rows' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  perform "better_supabase"."fiscal_stamp"(archive_fiscal_rows.tenant);
  return v_done;
end;
$$;

-- A page of the archived rows of a tenant, after the row id `after` (service
-- role): { rows: [{ id, table, key, data, retainUntil, archivedAt }], after }.
create or replace function "better_supabase"."list_fiscal_archive"(tenant text, table_name text default null, after uuid default null, page_size integer default 1000)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_size integer := greatest(1, least(coalesce(page_size, 1000), 10000));
  v_rows jsonb;
  v_last uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role reads the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'table', p."table_name", 'key', p."row_key", 'data', p."row_data", 'retainUntil', p."retain_until", 'archivedAt', p."archived_at") order by p."id"), '[]'::jsonb), (array_agg(p."id" order by p."id" desc))[1]
  into v_rows, v_last
  from (
    select * from "better_supabase"."fiscal_archive" x
    where x."tenant_id"::text = list_fiscal_archive.tenant
      and (list_fiscal_archive.table_name is null or x."table_name" = list_fiscal_archive.table_name)
      and (list_fiscal_archive.after is null or x."id" > list_fiscal_archive.after)
    order by x."id"
    limit v_size
  ) p;
  return jsonb_build_object('rows', v_rows, 'after', case when jsonb_array_length(v_rows) < v_size then null else v_last end);
end;
$$;

-- Deletes archived rows whose period is over (service role); returns how many.
create or replace function "better_supabase"."purge_fiscal_archive"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  with due as (
    select x."id" from "better_supabase"."fiscal_archive" x
    where x."retain_until" < current_date
    order by x."retain_until"
    limit greatest(1, least(coalesce(max_rows, 1000), 10000))
    for update skip locked
  ), gone as (
    delete from "better_supabase"."fiscal_archive" x using due where x."id" = due."id" returning 1
  )
  select count(*) into v_count from gone;
  return jsonb_build_object('deleted', v_count);
end;
$$;

revoke execute on function "better_supabase"."fiscal_retain_until"(text, date) from public, anon, authenticated;
revoke execute on function "better_supabase"."set_fiscal_retention"(uuid, boolean) from public, anon, authenticated;
revoke execute on function "better_supabase"."get_fiscal_retention"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."fiscal_stamp"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."stamp_fiscal_retention"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."archive_fiscal_rows"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_fiscal_archive"(text, text, uuid, integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."purge_fiscal_archive"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."fiscal_retain_until"(text, date) to service_role;
grant execute on function "better_supabase"."set_fiscal_retention"(uuid, boolean) to service_role;
grant execute on function "better_supabase"."get_fiscal_retention"(uuid) to service_role;
grant execute on function "better_supabase"."fiscal_stamp"(text) to service_role;
grant execute on function "better_supabase"."stamp_fiscal_retention"(text) to service_role;
grant execute on function "better_supabase"."archive_fiscal_rows"(text) to service_role;
grant execute on function "better_supabase"."list_fiscal_archive"(text, text, uuid, integer) to service_role;
grant execute on function "better_supabase"."purge_fiscal_archive"(integer) to service_role;


-- One row per data subject request (GDPR Arts. 15 to 18, 20 and 21). due_at
-- is one month after receipt; extended_at records the single extension of two
-- further months. restricted_at marks a fulfilled restriction request (Art.
-- 18): erasure and purges leave the record alone until lifted_at, which needs
-- subject_notified_at, the time the subject was told (Art. 18(3)).
create table "better_supabase"."data_subject_requests" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_data_subject_requests_kind_check check ("kind" in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection')),
  "requester" text not null constraint bsb_data_subject_requests_requester_check check (length("requester") >= 1 and length("requester") <= 320),
  "subject_type" text,
  "subject_id" text,
  "details" text constraint bsb_data_subject_requests_details_check check ("details" is null or length("details") <= 5000),
  "status" text not null default 'received' constraint bsb_data_subject_requests_status_check check ("status" in ('received', 'verified', 'fulfilled', 'refused')),
  "received_at" timestamptz not null default now(),
  "received_by" uuid,
  "due_at" timestamptz not null,
  "extended_at" timestamptz,
  "extension_reason" text,
  "verified_at" timestamptz,
  "verified_by" uuid,
  "verification_method" text,
  "export_id" uuid,
  "resolution" text,
  "closed_at" timestamptz,
  "closed_by" uuid,
  "restricted_at" timestamptz,
  "lifted_at" timestamptz,
  "lifted_by" uuid,
  "subject_notified_at" timestamptz,
  "lift_reason" text constraint bsb_data_subject_requests_lift_reason_check check ("lift_reason" is null or length("lift_reason") <= 2000),
  constraint bsb_data_subject_requests_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_data_subject_requests_check1 check ("restricted_at" is null or "kind" = 'restriction'),
  constraint bsb_data_subject_requests_check2 check ("lifted_at" is null or ("restricted_at" is not null and "subject_notified_at" is not null and "subject_notified_at" <= "lifted_at"))
);
create index data_subject_requests_tenant_idx on "better_supabase"."data_subject_requests" ("tenant_id");
create index data_subject_requests_open_idx on "better_supabase"."data_subject_requests" ("tenant_id", "due_at") where "closed_at" is null;
create index data_subject_requests_restricted_idx on "better_supabase"."data_subject_requests" ("tenant_id", "subject_type", "subject_id") where "restricted_at" is not null and "lifted_at" is null;
alter table "better_supabase"."data_subject_requests" enable row level security;
revoke all on "better_supabase"."data_subject_requests" from public, anon, authenticated;
grant all on "better_supabase"."data_subject_requests" to service_role;

-- Opens a request: kind is access, erasure, rectification, portability,
-- restriction or objection; requester says who asked (an email address or a
-- name). A request about a record names it with subject_type and subject_id,
-- which an access, portability or restriction request needs to be fulfilled.
-- The due date is one calendar month after receipt (Art. 12(3)).
create or replace function "better_supabase"."open_data_subject_request"(tenant uuid, kind text, requester text, subject_type text default null, subject_id text default null, details text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_data_subject_request.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if open_data_subject_request.kind is null or open_data_subject_request.kind not in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection') then
    raise exception 'kind must be access, erasure, rectification, portability, restriction or objection' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if open_data_subject_request.requester is null or length(trim(open_data_subject_request.requester)) = 0 then
    raise exception 'requester is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if (open_data_subject_request.subject_type is null) <> (open_data_subject_request.subject_id is null) then
    raise exception 'subject_type and subject_id go together' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  insert into "better_supabase"."data_subject_requests" ("tenant_id", "kind", "requester", "subject_type", "subject_id", "details", "received_by", "received_at", "due_at")
  values (open_data_subject_request.tenant, open_data_subject_request.kind, trim(open_data_subject_request.requester), open_data_subject_request.subject_type, open_data_subject_request.subject_id, open_data_subject_request.details, auth.uid(), now(), now() + interval '1 month')
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Records that the requester's identity was checked (Art. 12(6)); method says
-- how, for example "signed in" or "ID document".
-- @bsb-human-only
create or replace function "better_supabase"."verify_data_subject_request"(id uuid, method text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = verify_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if verify_data_subject_request.method is null or length(trim(verify_data_subject_request.method)) = 0 then
    raise exception 'method is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'verified', "verified_at" = now(), "verified_by" = auth.uid(), "verification_method" = trim(verify_data_subject_request.method)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Extends the due date by two further months, once, when the request is
-- complex or there are many of them (Art. 12(3)): three calendar months after
-- receipt. The reason is kept for the requester.
create or replace function "better_supabase"."extend_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = extend_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."extended_at" is not null then
    raise exception 'the due date was already extended once' using errcode = 'PT409', hint = 'DSAR_EXTENDED';
  end if;
  if extend_data_subject_request.reason is null or length(trim(extend_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "due_at" = x."received_at" + interval '3 months', "extended_at" = now(), "extension_reason" = trim(extend_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Fulfils a verified request. Access and portability start the NDJSON export
-- of the named record (request_subject_export) and keep its id; the export job
-- writes the files. Erasure refuses while a legal hold covers every kind of
-- record and otherwise records that the app deleted or anonymized the data;
-- rectification records what changed; restriction marks the named record
-- restricted until lift_data_subject_restriction; objection records whether
-- processing stopped or which compelling grounds override it (Art. 21(1)).
-- resolution is required for all four.
-- @bsb-human-only
create or replace function "better_supabase"."fulfil_data_subject_request"(id uuid, resolution text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
  v_export jsonb;
  v_export_id uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = fulfil_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."kind" in ('access', 'portability') then
    if v_row."subject_type" is null then
      raise exception 'an access or portability request names the record to export' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    v_export := "better_supabase"."request_subject_export"(v_row."subject_type", v_row."subject_id", 'ndjson');
    v_export_id := (v_export ->> 'id')::uuid;
  else
    if fulfil_data_subject_request.resolution is null or length(trim(fulfil_data_subject_request.resolution)) = 0 then
      raise exception 'resolution is required' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    if v_row."kind" = 'erasure' and "better_supabase"."is_held"('data_subject_request', v_row."tenant_id"::text) then
      raise exception 'a legal hold stops the erasure; refuse the request with its reason' using errcode = '55000', hint = 'DSAR_HELD';
    end if;
    if v_row."kind" = 'erasure' and v_row."subject_type" is not null and "better_supabase"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id") then
      raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
    end if;
    if v_row."kind" = 'restriction' and v_row."subject_type" is null then
      raise exception 'a restriction request names the record to restrict' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'fulfilled', "closed_at" = now(), "closed_by" = auth.uid(), "export_id" = v_export_id, "resolution" = nullif(trim(fulfil_data_subject_request.resolution), ''),
    "restricted_at" = case when x."kind" = 'restriction' then now() end
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Refuses a request with its reason (Art. 12(4)): the requester gets it with
-- the right to complain to the supervisory authority.
-- @bsb-human-only
create or replace function "better_supabase"."refuse_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = refuse_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if refuse_data_subject_request.reason is null or length(trim(refuse_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'refused', "closed_at" = now(), "closed_by" = auth.uid(), "resolution" = trim(refuse_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Lifts the restriction a fulfilled restriction request placed (Art. 18(3)).
-- notified_at is when the subject was told that the restriction ends; it must
-- not be in the future, so the subject always hears first. The reason says
-- which ground ended (the accuracy was verified, the objection was decided).
create or replace function "better_supabase"."lift_data_subject_restriction"(id uuid, notified_at timestamptz, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = lift_data_subject_restriction.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'restriction' or v_row."restricted_at" is null then
    raise exception 'only a fulfilled restriction request is lifted' using errcode = 'PT409', hint = 'DSAR_NOT_RESTRICTED';
  end if;
  if v_row."lifted_at" is not null then
    raise exception 'the restriction was already lifted' using errcode = 'PT409', hint = 'DSAR_LIFTED';
  end if;
  if lift_data_subject_restriction.notified_at is null or lift_data_subject_restriction.notified_at > now() then
    raise exception 'tell the subject before the restriction is lifted (Art. 18(3)) and pass when' using errcode = '22023', hint = 'DSAR_NOT_NOTIFIED';
  end if;
  if lift_data_subject_restriction.reason is null or length(trim(lift_data_subject_restriction.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "lifted_at" = now(), "lifted_by" = auth.uid(), "subject_notified_at" = lift_data_subject_restriction.notified_at, "lift_reason" = trim(lift_data_subject_restriction.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Whether the subject has an active restriction of processing in the tenant:
-- a fulfilled restriction request that was not lifted. Erasure and the purges
-- of the data-lifecycle module skip the subject's rows while it holds.
create or replace function "better_supabase"."is_subject_restricted"(tenant text, subject_type text, subject_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."data_subject_requests" x
    where x."tenant_id" = better_supabase.try_column_type(is_subject_restricted.tenant, (null::"better_supabase"."data_subject_requests")."tenant_id")
      and x."subject_type" = is_subject_restricted.subject_type
      and x."subject_id" = is_subject_restricted.subject_id
      and x."restricted_at" is not null
      and x."lifted_at" is null
  )
$$;

-- The organization's requests, the nearest due date first. status filters by
-- status; open_only leaves out fulfilled and refused ones. overdue is true for
-- an open request past its due date.
create or replace function "better_supabase"."list_data_subject_requests"(tenant uuid, status text default null, open_only boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) order by x."due_at", x."id")
    from "better_supabase"."data_subject_requests" x
    where x."tenant_id" = list_data_subject_requests.tenant
      and (list_data_subject_requests.status is null or x."status" = list_data_subject_requests.status)
      and (not list_data_subject_requests.open_only or x."closed_at" is null)
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) from public, anon;
revoke execute on function "better_supabase"."verify_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."extend_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."fulfil_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."refuse_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."lift_data_subject_restriction"(uuid, timestamptz, text) from public, anon;
revoke execute on function "better_supabase"."is_subject_restricted"(text, text, text) from public, anon, authenticated;
-- The organization's data subject requests as a keyset page, the nearest due date first (ADR 1077). filters is { status, kind (each a value or a list), open (true leaves out fulfilled and refused ones), overdue (true keeps the open ones past their due date), search (subject id and requester), sort (dueAt, receivedAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_data_subject_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_data_subject_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'kind' then (x."kind"::text)::text end) as v
      from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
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
      select 1 from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueAt', 'receivedAt') then
    raise exception 'sort is one of dueAt, receivedAt' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."received_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at" <= (v_after ->> 0)::timestamptz and ((x."received_at" < (v_after ->> 0)::timestamptz) or (x."received_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."received_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_data_subject_requests"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_data_subject_requests"(uuid, jsonb) to authenticated, service_role;

-- One data subject request, or a not-found error. Needs the export permission.
create or replace function "better_supabase"."get_data_subject_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."data_subject_requests"%rowtype;
begin
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = get_data_subject_request.request_id;
  if not found then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  return to_jsonb(v_row) || jsonb_build_object('overdue', v_row."closed_at" is null and v_row."due_at" < now());
end;
$$;
revoke execute on function "better_supabase"."get_data_subject_request"(uuid) from public, anon;
grant execute on function "better_supabase"."get_data_subject_request"(uuid) to authenticated, service_role;

revoke execute on function "better_supabase"."list_data_subject_requests"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) to authenticated, service_role;
grant execute on function "better_supabase"."verify_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."extend_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."fulfil_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."refuse_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."lift_data_subject_restriction"(uuid, timestamptz, text) to authenticated, service_role;
grant execute on function "better_supabase"."is_subject_restricted"(text, text, text) to service_role;
grant execute on function "better_supabase"."list_data_subject_requests"(uuid, text, boolean) to authenticated, service_role;

-- Erases the data of the request's person across the modules' tables that
-- declare a lifecycle erase mode (ADR 0903). delete removes the rows, anonymize
-- sets the personal columns to null and keeps the row, keep leaves it. A table
-- under an active legal hold is untouched and listed under held. The request
-- must be a verified, open erasure of a record whose processing is not
-- restricted (Art. 18); fulfil_data_subject_request closes it.
create or replace function "better_supabase"."erase_data_subject"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
  v_count bigint;
  v_removed jsonb := '{}'::jsonb;
  v_blanked jsonb := '{}'::jsonb;
  v_kept jsonb := '{}'::jsonb;
  v_held jsonb := '{}'::jsonb;
begin
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = erase_data_subject.request_id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'erasure' then
    raise exception 'only an erasure request is executed' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = 'PT409', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."subject_type" is null then
    raise exception 'an erasure request names the record to erase' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if "better_supabase"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id") then
    raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
  end if;

  if "better_supabase"."is_held"('audit', v_row."tenant_id"::text) then
    select count(*) into v_count from "better_supabase"."data_subject_requests" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('better_supabase.data_subject_requests', v_count);
  else
    select count(*) into v_count from "better_supabase"."data_subject_requests" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
      v_kept := v_kept || jsonb_build_object('better_supabase.data_subject_requests', v_count);
  end if;
  return jsonb_build_object('removed', v_removed, 'blanked', v_blanked, 'kept', v_kept, 'held', v_held);
end;
$$;

revoke execute on function "better_supabase"."erase_data_subject"(uuid) from public, anon;
grant execute on function "better_supabase"."erase_data_subject"(uuid) to authenticated, service_role;



-- The tables a restore may write, from the same list an export reads. Each
-- entry: name, tenantColumn, columns (writable and not omitted from exports),
-- keyColumns (the primary key without the tenant column) and references (the
-- listed tables its foreign keys point at).
create or replace function "better_supabase"."data_restore_tables"()
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  return (
  with listed as (
    select t.name, t.tbl, t.col, t.omit, to_regclass(t.tbl) as oid
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = 'organization' and t.exported and to_regclass(t.tbl) is not null
      and t.name not in (
        select b.value ->> 'name'
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') b
        where b.value ->> 'restore' = 'false'
      )
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', l.name,
    'tenantColumn', l.col,
    'columns', (
      select coalesce(jsonb_agg(a.attname order by a.attnum), '[]'::jsonb)
      from pg_catalog.pg_attribute a
      where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped
        and a.attgenerated = '' and a.attidentity <> 'a'
        and a.attname <> all (coalesce(l.omit, '{}'))
    ),
    'keyColumns', (
      select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
      join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
      where c.conrelid = l.oid and c.contype = 'p' and a.attname <> l.col
    ),
    'references', (
      select coalesce(jsonb_agg(distinct o.name), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      join listed o on o.oid = c.confrelid
      where c.conrelid = l.oid and c.contype = 'f' and c.confrelid <> c.conrelid
    )
  ) order by l.name), '[]'::jsonb)
  from listed l
  );
end
$$;
revoke execute on function "better_supabase"."data_restore_tables"() from public, anon, authenticated;
grant execute on function "better_supabase"."data_restore_tables"() to service_role;

-- The write function of the data_lifecycle_row import target: item.data is
-- { table, row }. The row goes into the importing organization (its tenant
-- column is replaced) and updates the row with the same primary key, unless
-- that row belongs to another organization.
create or replace function "better_supabase"."restore_data_row"(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text := item #>> '{data,table}';
  v_row jsonb := item #> '{data,row}';
  v_tenant text := item ->> 'tenant';
  v_table jsonb;
  v_tbl text;
  v_tenant_col text;
  v_columns text[];
  v_keys text[];
  v_given text[];
  v_cols text[];
  v_pk text[];
  v_sets text[];
  v_sql text;
  v_count bigint;
  v_creator uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role restores data' using errcode = '42501', hint = 'DATA_RESTORE_FORBIDDEN';
  end if;
  if v_name is null or jsonb_typeof(v_row) is distinct from 'object' then
    raise exception 'an item needs data.table and a data.row object' using errcode = '22023', hint = 'DATA_RESTORE_ROW_INVALID';
  end if;
  select x.value into v_table
  from jsonb_array_elements("better_supabase"."data_restore_tables"()) x
  where x.value ->> 'name' = v_name;
  if v_table is null then
    raise exception 'The restore has no table %', v_name using errcode = '22023', hint = 'DATA_RESTORE_TABLE';
  end if;
  select t.tbl into v_tbl from "better_supabase"."data_lifecycle_tables"() t
  where t.subject = 'organization' and t.name = v_name and t.exported;
  v_tenant_col := v_table ->> 'tenantColumn';
  select coalesce(array_agg(c.value), '{}') into v_columns from jsonb_array_elements_text(v_table -> 'columns') c;
  select coalesce(array_agg(c.value), '{}') into v_keys from jsonb_array_elements_text(v_table -> 'keyColumns') c;
  select coalesce(array_agg(k.key), '{}') into v_given from jsonb_object_keys(v_row) k(key);
  if exists (select 1 from unnest(v_given) g where g <> all (v_columns)) then
    raise exception 'The table % has no column %', v_name, (select g from unnest(v_given) g where g <> all (v_columns) limit 1) using errcode = '22023', hint = 'DATA_RESTORE_COLUMN';
  end if;

  select array_agg(distinct c) into v_cols from unnest(v_given || array[v_tenant_col]) c;
  v_row := v_row || pg_catalog.jsonb_build_object(v_tenant_col, v_tenant);
  v_pk := v_keys || case when v_tenant_col = any (
    select a.attname from pg_catalog.pg_constraint c
    cross join lateral unnest(c.conkey) k(attnum)
    join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
    where c.conrelid = to_regclass(v_tbl) and c.contype = 'p'
  ) then array[v_tenant_col] else '{}'::text[] end;

  v_sql := pg_catalog.format(
    'insert into %s as t (%s) select %s from jsonb_populate_record(null::%s, $1) r',
    v_tbl,
    (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_cols) c),
    (select string_agg(pg_catalog.format('r.%I', c), ', ') from unnest(v_cols) c),
    v_tbl
  );
  if cardinality(v_pk) > 0 then
    select array_agg(pg_catalog.format('%I = excluded.%I', c, c)) into v_sets
    from unnest(v_cols) c where c <> all (v_pk);
    v_sql := v_sql || pg_catalog.format(
      ' on conflict ' || '(%s) do update set %s where t.%I::text = excluded.%I::text',
      (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_pk) c),
      coalesce(array_to_string(v_sets, ', '), pg_catalog.format('%I = excluded.%I', v_pk[1], v_pk[1])),
      v_tenant_col, v_tenant_col
    );
  end if;
  execute v_sql using v_row;
  get diagnostics v_count = row_count;
  if v_count = 0 then
    raise exception 'The row of % belongs to another organization', v_name using errcode = '23505', hint = 'DATA_RESTORE_ROW_CONFLICT';
  end if;
  return pg_catalog.jsonb_build_object('subjectId', item ->> 'key', 'subjectType', 'data_lifecycle_row');
end;
$$;
revoke execute on function "better_supabase"."restore_data_row"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."restore_data_row"(uuid, jsonb, text) to service_role;



-- Every installed block's manifest (block_manifest_<block>), the blocks others
-- reference first. A block adds or drops its own function, so this one never
-- changes with the installed blocks.
create or replace function better_supabase.block_manifests()
returns table (block text, manifest jsonb)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_fn record;
  v_manifest jsonb;
  v_manifests jsonb[] := '{}';
begin
  for v_fn in
    select p.proname as name, p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure('better_supabase.block_manifests()')) as own
    from pg_catalog.pg_proc p
    where p.pronamespace = 'better_supabase'::regnamespace
      and p.proname like 'block\_manifest\_%'
      and p.pronargs = 0
  loop
    -- Leaving one out would leave its tables out of an export or the purge.
    if not v_fn.own then
      raise exception 'better_supabase.% has another owner than block_manifests', v_fn.name
        using errcode = '42501', hint = 'LIFECYCLE_MANIFEST_OWNER';
    end if;
    execute pg_catalog.format('select better_supabase.%I()', v_fn.name) into v_manifest;
    -- An array grows in place; one jsonb document is copied on every append.
    v_manifests := v_manifests || v_manifest;
  end loop;
  return query
    select s.value ->> 'block', s.value
    from unnest(v_manifests) as s(value)
    order by (s.value ->> 'level')::integer, s.value ->> 'block';
end;
$$;
revoke execute on function better_supabase.block_manifests() from public, anon, authenticated;
grant execute on function better_supabase.block_manifests() to service_role;

-- What an export reads and the purge clears: subject, display name,
-- quoted table, column and whether the purge deletes it.

create or replace function "better_supabase"."data_lifecycle_tables"()
returns table (subject text, name text, tbl text, col text, purge boolean, omit text[], exported boolean)
language sql
stable
set search_path = ''
as $$
  select m.* from (
    select k.subject, t.value ->> 'name', t.value ->> 'table', t.value ->> k.key,
      coalesce((t.value ->> 'purge')::boolean, true),
      array(select jsonb_array_elements_text(t.value -> 'omit')),
      coalesce((t.value ->> 'export')::boolean, true)
    from (values (1, 'user', 'user'), (2, 'organization', 'tenant')) as k(n, subject, key)
    cross join better_supabase.block_manifests() with ordinality as s(block, manifest, n)
    cross join lateral jsonb_array_elements(s.manifest -> 'tables') with ordinality as t(value, n)
    where t.value ? k.key
    order by k.n, s.n, t.n
  ) as m(subject, name, tbl, col, purge, omit, exported)
$$;

-- The credential_ref columns of module tables: display name, quoted table,
-- column and the user column a ref is revoked for (null for the app).

create or replace function "better_supabase"."data_lifecycle_credentials"()
returns table (name text, tbl text, col text, user_col text)
language sql
stable
set search_path = ''
as $$
  select t.value ->> 'name', t.value ->> 'table', c.value ->> 'column', c.value ->> 'user'
  from better_supabase.block_manifests() s,
    jsonb_array_elements(s.manifest -> 'tables') t,
    jsonb_array_elements(t.value -> 'credentials') c
$$;

-- The credential_refs in the rows a due purge deletes (service role), for
-- the purger to revoke through its CredentialProvider first. in_tenant is
-- false for a ref that doesn't carry the organization; those stay unrevoked.
create or replace function "better_supabase"."organization_credential_refs"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_entry record;
  v_type text;
  v_refs jsonb;
  v_all jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."organization_deletions" x
    where x."tenant_id" = organization_credential_refs.tenant and x."cancelled_at" is null
      and x."purged_at" is null and x."purge_at" <= now()
  ) then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = organization_credential_refs.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  for v_entry in
    select c.name, c.tbl, c.col, c.user_col, t.col as tenant_col
    from "better_supabase"."data_lifecycle_credentials"() c
    join "better_supabase"."data_lifecycle_tables"() t on t.subject = 'organization' and t.name = c.name and t.purge
    -- A text column (payment_accounts) holds the name of a credential, not a ref.
    join pg_catalog.pg_attribute r on r.attrelid = to_regclass(c.tbl) and r.attname = c.col
      and r.atttypid = 'pg_catalog.jsonb'::regtype and not r.attisdropped
    order by c.name, c.col
  loop
    select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
    from pg_catalog.pg_attribute a
    where a.attrelid = to_regclass(v_entry.tbl) and a.attname = v_entry.tenant_col and not a.attisdropped;
    execute format(
      'select coalesce(jsonb_agg(jsonb_build_object(''table'', $2, ''column'', $3, ''ref'', r.ref, ''user_id'', r.user_id, ''in_tenant'', not (jsonb_typeof(r.ref -> ''tenant'') is distinct from ''string'' or (r.ref ->> ''tenant'') is distinct from ($1)::text))), ''[]''::jsonb)
       from (select t.%I as ref, %s as user_id from %s t where t.%I = $1::%s) r
       where jsonb_typeof(r.ref) = ''object''',
      v_entry.col,
      case when v_entry.user_col is null then 'null::text' else format('t.%I::text', v_entry.user_col) end,
      v_entry.tbl, v_entry.tenant_col, v_type
    ) into v_refs
    using organization_credential_refs.tenant::text, v_entry.name, v_entry.col;
    v_all := v_all || v_refs;
  end loop;
  return v_all;
end;
$$;
revoke execute on function "better_supabase"."data_lifecycle_credentials"() from public, anon, authenticated;
revoke execute on function "better_supabase"."organization_credential_refs"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_lifecycle_credentials"() to service_role;
grant execute on function "better_supabase"."organization_credential_refs"(uuid) to service_role;

create or replace function "better_supabase"."data_export_object_allowed"(path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  -- Files sit under <export id>/, so the primary key finds the one export.
  select exists (
    select 1 from "better_supabase"."data_exports" x
    where x."id" = case when split_part(path, '/', 1) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then split_part(path, '/', 1)::uuid end
      and x."bucket" = 'data-exports'
      and x."status" = 'ready'
      and (x."expires_at" is null or x."expires_at" > now())
      and path = any (x."files")
      and (x."requested_by" = auth.uid() or (x."tenant_id" is not null and coalesce(better_supabase.can('tenant', x."tenant_id", 'data_lifecycle.export'), false)))
  )
$$;
revoke execute on function "better_supabase"."data_export_object_allowed"(text) from public, anon;
grant execute on function "better_supabase"."data_export_object_allowed"(text) to authenticated, service_role;

create policy bsb_data_exports_select on storage.objects
  for select to authenticated
  using (bucket_id = 'data-exports' and "better_supabase"."data_export_object_allowed"(name));

-- The caller's own data (subject 'user') or a tenant's (needs the export
-- permission). An open export for the same subject is returned instead
-- of a second one.
create or replace function "better_supabase"."request_data_export"(subject text default 'user', tenant uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_data_export.subject = 'organization' then
    if request_data_export.tenant is null or not coalesce(better_supabase.can('tenant', request_data_export.tenant, 'data_lifecycle.export'), false) then
      raise exception 'You may not export this organization''s data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
    end if;
    select * into v_row from "better_supabase"."data_exports" x where x."tenant_id" = request_data_export.tenant and x."subject" = 'organization' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "better_supabase"."data_exports" ("subject", "tenant_id") values ('organization', request_data_export.tenant) returning * into v_row;
      null;
    end if;
  elsif request_data_export.subject = 'user' then
    select * into v_row from "better_supabase"."data_exports" x where x."user_id" = auth.uid() and x."subject" = 'user' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "better_supabase"."data_exports" ("subject", "user_id") values ('user', auth.uid()) returning * into v_row;
      null;
    end if;
  else
    raise exception 'subject must be user or organization' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- A record export's rows, from request_subject_export until the export job
-- writes them: parts maps each file name to its rows.
create table "better_supabase"."data_export_contents" (
  "export_id" uuid primary key references "better_supabase"."data_exports" ("id") on delete cascade,
  "parts" jsonb not null default '{}'::jsonb
);
alter table "better_supabase"."data_export_contents" enable row level security;
revoke all on "better_supabase"."data_export_contents" from public, anon, authenticated;
grant all on "better_supabase"."data_export_contents" to service_role;

-- One record's data (subject 'record'): its own row, decrypted through its
-- table's reveal function as the caller, and every installed module's rows
-- attached to it. A record type with an export action needs it; any other
-- needs the export permission in the record's tenant or the record's manage
-- action, and the record's read action when the type has one. Columns the
-- exports leave out and credential columns stay out of the record's row. An
-- open export of the record by the caller is returned instead of a second one.
create or replace function "better_supabase"."request_subject_export"(subject_type text, subject_id text, format text default 'ndjson')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
  v_tenant uuid;
  v_record jsonb;
  v_name text;
  v_reveal text;
  v_reveal_schema text;
  v_proc text;
  v_arg text;
  v_sealed text[];
  v_plain jsonb;
  v_entry record;
  v_rows jsonb;
  v_parts jsonb := '{}'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_subject_export.format is null or request_subject_export.format not in ('ndjson', 'csv') then
    raise exception 'format must be ndjson or csv' using errcode = '22023', hint = 'DATA_EXPORT_FORMAT';
  end if;
  raise exception 'No record type can be exported' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  if v_record is null or not ((v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'data_lifecycle.export'), false))) then
    raise exception 'You may not export this record' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x
  where x."subject" = 'record' and x."subject_type" = request_subject_export.subject_type
    and x."subject_id" = request_subject_export.subject_id and x."requested_by" = auth.uid()
    and x."status" in ('pending', 'running');
  if v_row."id" is not null then
    return to_jsonb(v_row);
  end if;
  -- Only the owner's reveal function, so one another role created never runs
  -- with this function's rights.
  select pg_catalog.format('%I.%I', n.nspname, p.proname), pg_catalog.format_type(p.proargtypes[0], null),
    array(select a.name from unnest(p.proargnames, p.proargmodes::text[]) with ordinality a(name, mode, n)
      where a.mode = 't' order by a.n offset 1)
  into v_proc, v_arg, v_sealed
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = v_reveal_schema and p.proname = v_reveal and p.pronargs = 1
    and p.proowner = (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user)
  limit 1;
  -- The stored ciphertext never leaves: a caller the reveal returns no row
  -- for gets the record without its encrypted columns.
  if v_proc is not null then
    execute format('select to_jsonb(r.*) from %s(array[$1]::%s) r', v_proc, v_arg) into v_plain
    using request_subject_export.subject_id;
    v_record := (v_record - coalesce(v_sealed, '{}'::text[])) || coalesce(v_plain, '{}'::jsonb);
  end if;
  v_record := v_record
    - array(select o from "better_supabase"."data_lifecycle_tables"() t, unnest(t.omit) o where t.name = v_name)
    - array(select jsonb_array_elements_text(t.value -> 'omit')
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
        where t.value ->> 'name' = v_name)
    - array(select k from jsonb_object_keys(v_record) k where k ~* 'token|secret|_hash|password|api_key|license_key');
  v_parts := jsonb_build_object(v_name, jsonb_build_array(v_record));
  for v_entry in
    select t.value ->> 'name' as name, t.value ->> 'table' as tbl, t.value -> 'record' as rec,
      array(select jsonb_array_elements_text(t.value -> 'omit')) as omit
    from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
    where t.value ? 'record' and to_regclass(t.value ->> 'table') is not null
  loop
    execute pg_catalog.format(
      'select coalesce(jsonb_agg((to_jsonb(t.*) - $1) order by t.ctid), ''[]''::jsonb) from %s t where t.%I::text = $2 and t.%I::text = $3%s',
      v_entry.tbl, v_entry.rec ->> 'type', v_entry.rec ->> 'id',
      case when v_entry.rec ? 'tenant' then pg_catalog.format(' and ($4 is null or t.%I::text = $4)', v_entry.rec ->> 'tenant') else '' end
    ) into v_rows
    using v_entry.omit, request_subject_export.subject_type, request_subject_export.subject_id, v_tenant::text;
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object(v_entry.name, v_rows);
    end if;
  end loop;
  insert into "better_supabase"."data_exports" ("subject", "tenant_id", "subject_type", "subject_id", "format")
  values ('record', v_tenant, request_subject_export.subject_type, request_subject_export.subject_id, request_subject_export.format)
  returning * into v_row;
  insert into "better_supabase"."data_export_contents" ("export_id", "parts") values (v_row."id", v_parts);
  null;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."request_subject_export"(text, text, text) from public, anon;
grant execute on function "better_supabase"."request_subject_export"(text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_data_exports"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."requested_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."data_exports" x
  where case when list_data_exports.tenant is null
    then (x."subject" = 'user' and x."user_id" = auth.uid()) or (x."subject" = 'record' and x."tenant_id" is null and x."requested_by" = auth.uid())
    else x."tenant_id" = list_data_exports.tenant
  end
$$;

create or replace function "better_supabase"."get_data_export"(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x.*) from "better_supabase"."data_exports" x where x."id" = get_data_export.id
$$;

-- Starts a pending (or failed) export and returns it with the tables to
-- read (service role).
create or replace function "better_supabase"."claim_data_export"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'running', "error" = null
  where x."id" = claim_data_export.id and x."status" in ('pending', 'failed')
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  return to_jsonb(v_row) || jsonb_build_object('tables', case when v_row."subject"::text = 'record' then (select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb)
      from "better_supabase"."data_export_contents" c, jsonb_object_keys(c."parts") k(key)
      where c."export_id" = v_row."id") else (
    select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb)
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
  ) end);
end;
$$;

-- A page of the subject's rows in one table, after the ctid `after`
-- (service role): { rows, after }, with after null on the last page.
create or replace function "better_supabase"."data_export_rows"(id uuid, table_name text, after text default null, page_size integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
  v_table record;
  v_type text;
  v_rows jsonb;
  v_after text;
  v_offset integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_rows.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  if v_row."subject"::text = 'record' then
    select c."parts" -> data_export_rows.table_name into v_rows
    from "better_supabase"."data_export_contents" c where c."export_id" = v_row."id";
    if v_rows is null or jsonb_typeof(v_rows) <> 'array' then
      raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
    end if;
    v_offset := coalesce(nullif(data_export_rows.after, '')::integer, 0);
    return jsonb_build_object(
      'rows', (select coalesce(jsonb_agg(r.value order by r.n), '[]'::jsonb)
        from jsonb_array_elements(v_rows) with ordinality r(value, n)
        where r.n > v_offset and r.n <= v_offset + greatest(1, least(data_export_rows.page_size, 10000))),
      'after', case when v_offset + greatest(1, least(data_export_rows.page_size, 10000)) < jsonb_array_length(v_rows) then (v_offset + greatest(1, least(data_export_rows.page_size, 10000)))::text end
    );
  end if;
  select * into v_table from "better_supabase"."data_lifecycle_tables"() t
  where t.subject = v_row."subject" and t.name = data_export_rows.table_name and t.exported;
  if v_table.tbl is null or to_regclass(v_table.tbl) is null then
    raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
  end if;
  select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
  from pg_catalog.pg_attribute a
  where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
  execute format(
    'select coalesce(jsonb_agg((to_jsonb(p.*) - ''_ctid'') - $4::text[] order by p._ctid), ''[]''::jsonb), max(p._ctid)::text, count(*)
     from (select t.ctid as _ctid, t.* from %s t where t.%I = $1::%s and ($2::tid is null or t.ctid > $2::tid) order by t.ctid limit $3) p',
    v_table.tbl, v_table.col, v_type
  ) into v_rows, v_after
  using case when v_row."subject" = 'user' then v_row."user_id"::text else v_row."tenant_id"::text end,
    data_export_rows.after, greatest(1, least(data_export_rows.page_size, 10000)), coalesce(v_table.omit, '{}');
  return jsonb_build_object(
    'rows', v_rows,
    'after', case when jsonb_array_length(v_rows) < greatest(1, least(data_export_rows.page_size, 10000)) then null else v_after end
  );
end;
$$;


-- The columns of a running export's tables (service role). Each entry: name,
-- columns (name, type, nullable and the labels of an enum, without the omitted
-- ones), keyColumns (the primary key) and references (its foreign keys to other
-- exported tables). A record export has no tables of its own, so its list is
-- empty.
create or replace function "better_supabase"."data_export_columns"(id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_columns.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  return (
    with listed as (
      select t.name, coalesce(t.omit, '{}') as omit, to_regclass(t.tbl) as oid
      from "better_supabase"."data_lifecycle_tables"() t
      where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'name', l.name,
      'columns', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'name', a.attname,
          'type', pg_catalog.format_type(b.oid, null),
          'nullable', not (a.attnotnull or t.typnotnull),
          'values', (
            select jsonb_agg(v.enumlabel order by v.enumsortorder)
            from pg_catalog.pg_enum v where v.enumtypid in (b.oid, b.typelem)
          )
        ) order by a.attnum), '[]'::jsonb)
        from pg_catalog.pg_attribute a
        join pg_catalog.pg_type t on t.oid = a.atttypid
        join pg_catalog.pg_type b on b.oid = case when t.typtype = 'd' then t.typbasetype else t.oid end
        where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped and a.attname <> all (l.omit)
      ),
      'keyColumns', (
        select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
        join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
        where c.conrelid = l.oid and c.contype = 'p'
      ),
      'references', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'table', o.name,
          'columns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.conkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
          ),
          'targetColumns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.confkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.confrelid and a.attnum = k.attnum
          )
        ) order by c.conname), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        join listed o on o.oid = c.confrelid
        where c.conrelid = l.oid and c.contype = 'f' and c.conparentid = 0
      )
    ) order by l.name), '[]'::jsonb)
    from listed l
  );
end;
$$;
revoke execute on function "better_supabase"."data_export_columns"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_export_columns"(uuid) to service_role;

create or replace function "better_supabase"."complete_data_export"(id uuid, files text[])
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'ready', "files" = complete_data_export.files,
    "completed_at" = now(), "expires_at" = now() + '7 days'::interval
  where x."id" = complete_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  delete from "better_supabase"."data_export_contents" c where c."export_id" = v_row."id";
  null;
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."fail_data_export"(id uuid, error text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'failed', "error" = fail_data_export.error, "completed_at" = now()
  where x."id" = fail_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Schedules the purge after the grace period and disables the tenant.
-- Needs the delete permission; requesting again moves the purge date.
create or replace function "better_supabase"."request_organization_deletion"(tenant uuid, grace interval default '30 days'::interval)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
  v_disabled boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', request_organization_deletion.tenant, 'organization.delete'), false) then
    raise exception 'You may not delete this organization' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if request_organization_deletion.grace < interval '0' then
    raise exception 'grace must not be negative' using errcode = '22023', hint = 'ORGANIZATION_DELETION_GRACE';
  end if;
  if exists (select 1 from "better_supabase"."organization_deletions" x where x."tenant_id" = request_organization_deletion.tenant and x."purged_at" is not null) then
    raise exception 'The organization was already purged' using errcode = 'P0002', hint = 'ORGANIZATION_PURGED';
  end if;
  v_disabled := false;
  insert into "better_supabase"."organization_deletions" as x ("tenant_id", "requested_by", "purge_at", "previously_disabled")
  values (request_organization_deletion.tenant, auth.uid(), now() + request_organization_deletion.grace, coalesce(v_disabled, false))
  on conflict ("tenant_id") do update set
    "requested_by" = excluded."requested_by",
    "requested_at" = now(),
    "purge_at" = excluded."purge_at",
    "previously_disabled" = case when x."cancelled_at" is null then x."previously_disabled" else excluded."previously_disabled" end,
    "cancelled_at" = null
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- The requester, a member holding the cancelDelete permission or the service
-- role cancels a pending purge. The tenant is disabled meanwhile, so this
-- asks member_can_while_deleting, which skips the disabled-tenant check.
create or replace function "better_supabase"."cancel_organization_deletion"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."tenant_id" = cancel_organization_deletion.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."requested_by" = auth.uid(), false) or coalesce(better_supabase.member_can_while_deleting(auth.uid(), cancel_organization_deletion.tenant, 'organization.delete'), false)) then
    raise exception 'You may not cancel this deletion' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  update "better_supabase"."organization_deletions" x set "cancelled_at" = now()
  where x."tenant_id" = v_row."tenant_id"
  returning * into v_row;
  
  null;
  return to_jsonb(v_row);
end;
$$;

-- The pending deletion, for the organization's members.
create or replace function "better_supabase"."organization_deletion"(tenant uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select to_jsonb(x.*) from "better_supabase"."organization_deletions" x
  where x."tenant_id" = organization_deletion.tenant
    and x."cancelled_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = organization_deletion.tenant and mm."user_id" = auth.uid()))
$$;

-- The pending deletions of several organizations in one call, for their
-- members. A list page reads every organization the caller belongs to without
-- one round trip per organization. At most 1000 organizations per call. It runs
-- as the caller and asks organization_deletion for each one, which keeps that
-- function's membership check.
create or replace function "better_supabase"."organization_deletions_of"(tenants uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.deletion), '[]'::jsonb)
  from unnest(organization_deletions_of.tenants[1:1000]) as t(tenant)
  cross join lateral (select "better_supabase"."organization_deletion"(t.tenant) as deletion) x
  where x.deletion is not null
$$;

create or replace function "better_supabase"."due_organization_deletions"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."purge_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."organization_deletions" y
    where y."purge_at" <= now() and y."cancelled_at" is null and y."purged_at" is null
    order by y."purge_at"
    limit greatest(1, least(due_organization_deletions.max_rows, 1000))
  ) x
$$;

-- Deletes a due organization's rows (service role): the app's
-- on_organization_purge(tenant) hook first, then each purged table, then
-- the organization. Returns { organizationId, deleted: { table: rows } }.
create or replace function "better_supabase"."purge_organization"(tenant uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
  v_table record;
  v_type text;
  v_count bigint;
  v_deleted jsonb := '{}'::jsonb;
  v_pending text[];
  v_tables jsonb;
  v_left text[];
  v_name text;
  v_pass integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."tenant_id" = purge_organization.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null or v_row."purge_at" > now() then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = purge_organization.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  -- Held fiscal rows move to the archive before anything is deleted.
  perform "better_supabase"."archive_fiscal_rows"(purge_organization.tenant::text);
  declare
    v_hook regprocedure := to_regprocedure('"public"."on_organization_purge"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using purge_organization.tenant;
    end if;
  end;
  -- Tables go in reverse order; a table whose rows another table still
  -- references (a restricting foreign key) waits for a later pass.
  select coalesce(array_agg(t.name order by t.n desc), '{}'),
    coalesce(jsonb_object_agg(t.name, jsonb_build_object('tbl', t.tbl, 'col', t.col) order by t.n desc), '{}'::jsonb)
  into v_pending, v_tables
  from "better_supabase"."data_lifecycle_tables"() with ordinality as t(subject, name, tbl, col, purge, omit, exported, n)
  where t.subject = 'organization' and t.purge and to_regclass(t.tbl) is not null
      and to_regclass(t.tbl) <> to_regclass('"better_supabase"."organization_deletions"');
  perform set_config('better_supabase.purge_tenant', purge_organization.tenant::text, true);
  for v_pass in 1..10 loop
    exit when cardinality(v_pending) = 0;
    v_left := '{}';
    foreach v_name in array v_pending loop
      select x.tbl, x.col into v_table from jsonb_to_record(v_tables -> v_name) as x(tbl text, col text);
      select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
      begin
        execute format('delete from %s t where t.%I = $1::%s', v_table.tbl, v_table.col, v_type)
          using purge_organization.tenant::text;
        get diagnostics v_count = row_count;
        v_deleted := v_deleted || jsonb_build_object(v_name, coalesce((v_deleted ->> v_name)::bigint, 0) + v_count);
      exception when foreign_key_violation or restrict_violation or check_violation then
        -- Another table's rows still point here (or a set null action breaks
        -- a check on them): try again after the other tables.
        v_left := v_left || v_name;
      end;
    end loop;
    if v_left = v_pending then
      raise exception 'Rows in % still have references the purge does not delete', array_to_string(v_left, ', ')
        using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
    end if;
    v_pending := v_left;
  end loop;
  perform set_config('better_supabase.purge_tenant', '', true);
  update "better_supabase"."organization_deletions" x set "purged_at" = now() where x."tenant_id" = v_row."tenant_id" returning * into v_row;
  
  null;
  return jsonb_build_object('organizationId', v_row."tenant_id"::text, 'deleted', v_deleted);
end;
$$;

-- Exports past expires_at, oldest first, with their files, for the purger to
-- remove from Storage before forget_data_exports drops the rows.
create or replace function "better_supabase"."expired_data_exports"(max_rows integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'bucket', x."bucket", 'files', to_jsonb(x."files")) order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."data_exports" y
    where y."expires_at" < now()
    order by y."expires_at"
    limit greatest(1, least(coalesce(max_rows, 100), 1000))
  ) x
$$;

-- Deletes the export rows (their files are already gone); returns how many.
create or replace function "better_supabase"."forget_data_exports"(ids uuid[])
returns integer
language sql
security definer
set search_path = ''
as $$
  with removed as (
    delete from "better_supabase"."data_exports" x where x."id" = any (forget_data_exports.ids) and x."expires_at" < now() returning 1
  )
  select count(*)::integer from removed
$$;

revoke execute on function "better_supabase"."expired_data_exports"(integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."forget_data_exports"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."expired_data_exports"(integer) to service_role;

-- Anonymizes the rows blocks.data-lifecycle.options.anonymize names once
-- their time is up (service role): at most max_rows per rule, each row once,
-- marked with the time. Returns { table: rows }.
create or replace function "better_supabase"."anonymize_due"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role anonymizes rows' using errcode = '42501', hint = 'DATA_ANONYMIZE_FORBIDDEN';
  end if;
  return v_done;
end;
$$;
revoke execute on function "better_supabase"."anonymize_due"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."anonymize_due"(integer) to service_role;

grant execute on function "better_supabase"."forget_data_exports"(uuid[]) to service_role;
revoke execute on function "better_supabase"."data_lifecycle_tables"() from public, anon, authenticated;
revoke execute on function "better_supabase"."request_data_export"(text, uuid) from public, anon;
revoke execute on function "better_supabase"."list_data_exports"(uuid) from public, anon;
revoke execute on function "better_supabase"."get_data_export"(uuid) from public, anon;
revoke execute on function "better_supabase"."claim_data_export"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."data_export_rows"(uuid, text, text, integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."complete_data_export"(uuid, text[]) from public, anon, authenticated;
revoke execute on function "better_supabase"."fail_data_export"(uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."request_organization_deletion"(uuid, interval) from public, anon;
revoke execute on function "better_supabase"."cancel_organization_deletion"(uuid) from public, anon;
revoke execute on function "better_supabase"."organization_deletion"(uuid) from public, anon;
revoke execute on function "better_supabase"."organization_deletions_of"(uuid[]) from public, anon;
revoke execute on function "better_supabase"."due_organization_deletions"(integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."purge_organization"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_lifecycle_tables"() to service_role;
grant execute on function "better_supabase"."request_data_export"(text, uuid) to authenticated, service_role;
grant execute on function "better_supabase"."list_data_exports"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."get_data_export"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."claim_data_export"(uuid) to service_role;
grant execute on function "better_supabase"."data_export_rows"(uuid, text, text, integer) to service_role;
grant execute on function "better_supabase"."complete_data_export"(uuid, text[]) to service_role;
grant execute on function "better_supabase"."fail_data_export"(uuid, text) to service_role;
grant execute on function "better_supabase"."request_organization_deletion"(uuid, interval) to authenticated, service_role;
grant execute on function "better_supabase"."cancel_organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."organization_deletions_of"(uuid[]) to authenticated, service_role;
grant execute on function "better_supabase"."due_organization_deletions"(integer) to service_role;
grant execute on function "better_supabase"."purge_organization"(uuid) to service_role;

-- Evidence of retention bound to a record type: one row per record a rule of
-- blocks.data-lifecycle.options.recordRetention anonymized or deleted, with
-- the reference date, the period it kept the record for and what changed.
-- A record with a row here is never processed again for the same kind.
create table "better_supabase"."retention_log" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_retention_log_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "subject_type" text not null,
  "subject_id" text not null,
  "action" text not null constraint bsb_retention_log_action_check check ("action" in ('anonymized', 'deleted')),
  "reference_at" timestamptz not null,
  "keep" interval not null,
  "details" jsonb not null default '{}'::jsonb,
  "applied_at" timestamptz not null default now()
);
create unique index retention_log_subject_idx on "better_supabase"."retention_log" ("tenant_id", "subject_type", "subject_id", "kind");
alter table "better_supabase"."retention_log" enable row level security;
revoke all on "better_supabase"."retention_log" from public, anon, authenticated;
grant all on "better_supabase"."retention_log" to service_role;

-- Applies blocks.data-lifecycle.options.recordRetention (service role): per
-- rule, at most batch records whose reference date is older than the tenant's
-- retention policy for the rule's kind (or the rule's keep). A legal hold on
-- the kind, the record type's held column and a restriction of processing keep
-- a record. Writes one retention_log row per record. Returns { applied: { type:
-- records }, skipped: { type: records a constraint stopped } }.
create or replace function "better_supabase"."apply_record_retention"(batch integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
  v_skipped jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role applies record retention' using errcode = '42501', hint = 'DATA_RETENTION_FORBIDDEN';
  end if;
  return jsonb_build_object('applied', v_done, 'skipped', v_skipped);
end;
$$;
revoke execute on function "better_supabase"."apply_record_retention"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."apply_record_retention"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."fiscal_archive" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."fiscal_archive" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."fiscal_archive" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."fiscal_archive" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "data_exports_tenant_idx" on "better_supabase"."data_exports" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."retention_policies"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."fiscal_retention_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What data-lifecycle declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_data_lifecycle"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"data-lifecycle","level":3,"operations":{"export":"data_lifecycle.export","delete":"organization.delete","cancelDelete":"organization.delete"},"tables":[
  {"name":"better_supabase.retention_policies","table":"\"better_supabase\".\"retention_policies\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.retention_log","table":"\"better_supabase\".\"retention_log\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.data_subject_requests","table":"\"better_supabase\".\"data_subject_requests\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_retention_settings","table":"\"better_supabase\".\"fiscal_retention_settings\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_retained","table":"\"better_supabase\".\"fiscal_retained\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_archive","table":"\"better_supabase\".\"fiscal_archive\"","tenant":"tenant_id","purge":false,"export":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_data_lifecycle"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_data_lifecycle"() to service_role;

-- blocks.data-lifecycle.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."retention_for"(kind text, tenant text default null)
returns interval
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."retention_for"($1, $2) $$;
revoke execute on function "api"."retention_for"(text, text) from public, anon, authenticated;
grant execute on function "api"."retention_for"(text, text) to service_role;

create or replace function "api"."retention_floor"(kind text)
returns interval
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."retention_floor"($1) $$;
revoke execute on function "api"."retention_floor"(text) from public, anon, authenticated;
grant execute on function "api"."retention_floor"(text) to service_role;

create or replace function "api"."is_held"(kind text, tenant text default null)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."is_held"($1, $2) $$;
revoke execute on function "api"."is_held"(text, text) from public, anon, authenticated;
grant execute on function "api"."is_held"(text, text) to service_role;

create or replace function "api"."retention_for_memo"(kind text, tenant text default null)
returns interval
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."retention_for_memo"($1, $2) $$;
revoke execute on function "api"."retention_for_memo"(text, text) from public, anon, authenticated;
grant execute on function "api"."retention_for_memo"(text, text) to service_role;

create or replace function "api"."is_held_memo"(kind text, tenant text default null)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."is_held_memo"($1, $2) $$;
revoke execute on function "api"."is_held_memo"(text, text) from public, anon, authenticated;
grant execute on function "api"."is_held_memo"(text, text) to service_role;

create or replace function "api"."retention_cutoff"(kind text, fallback interval)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."retention_cutoff"($1, $2) $$;
revoke execute on function "api"."retention_cutoff"(text, interval) from public, anon, authenticated;
grant execute on function "api"."retention_cutoff"(text, interval) to service_role;

create or replace function "api"."set_retention_policy"(kind text, keep interval, tenant uuid default null, plan text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_retention_policy"($1, $2, $3, $4) $$;
revoke execute on function "api"."set_retention_policy"(text, interval, uuid, text) from public, anon, authenticated;
grant execute on function "api"."set_retention_policy"(text, interval, uuid, text) to service_role;

create or replace function "api"."delete_retention_policy"(kind text, tenant uuid default null, plan text default null)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_retention_policy"($1, $2, $3) $$;
revoke execute on function "api"."delete_retention_policy"(text, uuid, text) from public, anon, authenticated;
grant execute on function "api"."delete_retention_policy"(text, uuid, text) to service_role;

create or replace function "api"."list_retention_policies"(kind text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_retention_policies"($1) $$;
revoke execute on function "api"."list_retention_policies"(text) from public, anon, authenticated;
grant execute on function "api"."list_retention_policies"(text) to service_role;

create or replace function "api"."place_legal_hold"(reason text, tenant uuid default null, kind text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."place_legal_hold"($1, $2, $3) $$;
revoke execute on function "api"."place_legal_hold"(text, uuid, text) from public, anon, authenticated;
grant execute on function "api"."place_legal_hold"(text, uuid, text) to service_role;

create or replace function "api"."release_legal_hold"(id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."release_legal_hold"($1) $$;
revoke execute on function "api"."release_legal_hold"(uuid) from public, anon, authenticated;
grant execute on function "api"."release_legal_hold"(uuid) to service_role;

create or replace function "api"."list_legal_holds"(include_released boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_legal_holds"($1) $$;
revoke execute on function "api"."list_legal_holds"(boolean) from public, anon, authenticated;
grant execute on function "api"."list_legal_holds"(boolean) to service_role;

create or replace function "api"."purge_expired_records"(batch integer default 1000)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."purge_expired_records"($1) $$;
revoke execute on function "api"."purge_expired_records"(integer) from public, anon, authenticated;
grant execute on function "api"."purge_expired_records"(integer) to service_role;

create or replace function "api"."fiscal_retain_until"(tenant text, on_date date)
returns date
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."fiscal_retain_until"($1, $2) $$;
revoke execute on function "api"."fiscal_retain_until"(text, date) from public, anon, authenticated;
grant execute on function "api"."fiscal_retain_until"(text, date) to service_role;

create or replace function "api"."set_fiscal_retention"(tenant uuid, extended boolean)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_fiscal_retention"($1, $2) $$;
revoke execute on function "api"."set_fiscal_retention"(uuid, boolean) from public, anon, authenticated;
grant execute on function "api"."set_fiscal_retention"(uuid, boolean) to service_role;

create or replace function "api"."get_fiscal_retention"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_fiscal_retention"($1) $$;
revoke execute on function "api"."get_fiscal_retention"(uuid) from public, anon, authenticated;
grant execute on function "api"."get_fiscal_retention"(uuid) to service_role;

create or replace function "api"."stamp_fiscal_retention"(tenant text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."stamp_fiscal_retention"($1) $$;
revoke execute on function "api"."stamp_fiscal_retention"(text) from public, anon, authenticated;
grant execute on function "api"."stamp_fiscal_retention"(text) to service_role;

create or replace function "api"."archive_fiscal_rows"(tenant text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_fiscal_rows"($1) $$;
revoke execute on function "api"."archive_fiscal_rows"(text) from public, anon, authenticated;
grant execute on function "api"."archive_fiscal_rows"(text) to service_role;

create or replace function "api"."list_fiscal_archive"(tenant text, table_name text default null, after uuid default null, page_size integer default 1000)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_fiscal_archive"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_fiscal_archive"(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function "api"."list_fiscal_archive"(text, text, uuid, integer) to service_role;

create or replace function "api"."purge_fiscal_archive"(max_rows integer default 1000)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."purge_fiscal_archive"($1) $$;
revoke execute on function "api"."purge_fiscal_archive"(integer) from public, anon, authenticated;
grant execute on function "api"."purge_fiscal_archive"(integer) to service_role;

create or replace function "api"."page_data_subject_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_data_subject_requests"($1, $2) $$;
revoke execute on function "api"."page_data_subject_requests"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_data_subject_requests"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_data_subject_request"(request_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_data_subject_request"($1) $$;
revoke execute on function "api"."get_data_subject_request"(uuid) from public, anon;
grant execute on function "api"."get_data_subject_request"(uuid) to authenticated, service_role;

create or replace function "api"."open_data_subject_request"(tenant uuid, kind text, requester text, subject_type text default null, subject_id text default null, details text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."open_data_subject_request"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."open_data_subject_request"(uuid, text, text, text, text, text) from public, anon;
grant execute on function "api"."open_data_subject_request"(uuid, text, text, text, text, text) to authenticated, service_role;

create or replace function "api"."verify_data_subject_request"(id uuid, method text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."verify_data_subject_request"($1, $2) $$;
revoke execute on function "api"."verify_data_subject_request"(uuid, text) from public, anon;
grant execute on function "api"."verify_data_subject_request"(uuid, text) to authenticated, service_role;

create or replace function "api"."extend_data_subject_request"(id uuid, reason text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."extend_data_subject_request"($1, $2) $$;
revoke execute on function "api"."extend_data_subject_request"(uuid, text) from public, anon;
grant execute on function "api"."extend_data_subject_request"(uuid, text) to authenticated, service_role;

create or replace function "api"."fulfil_data_subject_request"(id uuid, resolution text default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."fulfil_data_subject_request"($1, $2) $$;
revoke execute on function "api"."fulfil_data_subject_request"(uuid, text) from public, anon;
grant execute on function "api"."fulfil_data_subject_request"(uuid, text) to authenticated, service_role;

create or replace function "api"."refuse_data_subject_request"(id uuid, reason text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."refuse_data_subject_request"($1, $2) $$;
revoke execute on function "api"."refuse_data_subject_request"(uuid, text) from public, anon;
grant execute on function "api"."refuse_data_subject_request"(uuid, text) to authenticated, service_role;

create or replace function "api"."lift_data_subject_restriction"(id uuid, notified_at timestamptz, reason text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."lift_data_subject_restriction"($1, $2, $3) $$;
revoke execute on function "api"."lift_data_subject_restriction"(uuid, timestamptz, text) from public, anon;
grant execute on function "api"."lift_data_subject_restriction"(uuid, timestamptz, text) to authenticated, service_role;

create or replace function "api"."is_subject_restricted"(tenant text, subject_type text, subject_id text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."is_subject_restricted"($1, $2, $3) $$;
revoke execute on function "api"."is_subject_restricted"(text, text, text) from public, anon, authenticated;
grant execute on function "api"."is_subject_restricted"(text, text, text) to service_role;

create or replace function "api"."list_data_subject_requests"(tenant uuid, status text default null, open_only boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_data_subject_requests"($1, $2, $3) $$;
revoke execute on function "api"."list_data_subject_requests"(uuid, text, boolean) from public, anon;
grant execute on function "api"."list_data_subject_requests"(uuid, text, boolean) to authenticated, service_role;

create or replace function "api"."erase_data_subject"(request_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."erase_data_subject"($1) $$;
revoke execute on function "api"."erase_data_subject"(uuid) from public, anon;
grant execute on function "api"."erase_data_subject"(uuid) to authenticated, service_role;

create or replace function "api"."data_restore_tables"()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."data_restore_tables"() $$;
revoke execute on function "api"."data_restore_tables"() from public, anon, authenticated;
grant execute on function "api"."data_restore_tables"() to service_role;

create or replace function "api"."restore_data_row"(run uuid, item jsonb, subject_id text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_data_row"($1, $2, $3) $$;
revoke execute on function "api"."restore_data_row"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "api"."restore_data_row"(uuid, jsonb, text) to service_role;

create or replace function "api"."data_lifecycle_credentials"()
returns table (name text, tbl text, col text, user_col text)
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."data_lifecycle_credentials"() $$;
revoke execute on function "api"."data_lifecycle_credentials"() from public, anon, authenticated;
grant execute on function "api"."data_lifecycle_credentials"() to service_role;

create or replace function "api"."organization_credential_refs"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."organization_credential_refs"($1) $$;
revoke execute on function "api"."organization_credential_refs"(uuid) from public, anon, authenticated;
grant execute on function "api"."organization_credential_refs"(uuid) to service_role;

create or replace function "api"."request_subject_export"(subject_type text, subject_id text, format text default 'ndjson')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."request_subject_export"($1, $2, $3) $$;
revoke execute on function "api"."request_subject_export"(text, text, text) from public, anon;
grant execute on function "api"."request_subject_export"(text, text, text) to authenticated, service_role;

create or replace function "api"."data_export_columns"(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."data_export_columns"($1) $$;
revoke execute on function "api"."data_export_columns"(uuid) from public, anon, authenticated;
grant execute on function "api"."data_export_columns"(uuid) to service_role;

create or replace function "api"."expired_data_exports"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."expired_data_exports"($1) $$;
revoke execute on function "api"."expired_data_exports"(integer) from public, anon, authenticated;
grant execute on function "api"."expired_data_exports"(integer) to service_role;

create or replace function "api"."anonymize_due"(max_rows integer default 1000)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."anonymize_due"($1) $$;
revoke execute on function "api"."anonymize_due"(integer) from public, anon, authenticated;
grant execute on function "api"."anonymize_due"(integer) to service_role;

create or replace function "api"."forget_data_exports"(ids uuid[])
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."forget_data_exports"($1) $$;
revoke execute on function "api"."forget_data_exports"(uuid[]) from public, anon, authenticated;
grant execute on function "api"."forget_data_exports"(uuid[]) to service_role;

create or replace function "api"."data_lifecycle_tables"()
returns table (subject text, name text, tbl text, col text, purge boolean, omit text[], exported boolean)
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."data_lifecycle_tables"() $$;
revoke execute on function "api"."data_lifecycle_tables"() from public, anon, authenticated;
grant execute on function "api"."data_lifecycle_tables"() to service_role;

create or replace function "api"."request_data_export"(subject text default 'user', tenant uuid default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."request_data_export"($1, $2) $$;
revoke execute on function "api"."request_data_export"(text, uuid) from public, anon;
grant execute on function "api"."request_data_export"(text, uuid) to authenticated, service_role;

create or replace function "api"."list_data_exports"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_data_exports"($1) $$;
revoke execute on function "api"."list_data_exports"(uuid) from public, anon;
grant execute on function "api"."list_data_exports"(uuid) to authenticated, service_role;

create or replace function "api"."get_data_export"(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_data_export"($1) $$;
revoke execute on function "api"."get_data_export"(uuid) from public, anon;
grant execute on function "api"."get_data_export"(uuid) to authenticated, service_role;

create or replace function "api"."claim_data_export"(id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."claim_data_export"($1) $$;
revoke execute on function "api"."claim_data_export"(uuid) from public, anon, authenticated;
grant execute on function "api"."claim_data_export"(uuid) to service_role;

create or replace function "api"."data_export_rows"(id uuid, table_name text, after text default null, page_size integer default 1000)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."data_export_rows"($1, $2, $3, $4) $$;
revoke execute on function "api"."data_export_rows"(uuid, text, text, integer) from public, anon, authenticated;
grant execute on function "api"."data_export_rows"(uuid, text, text, integer) to service_role;

create or replace function "api"."complete_data_export"(id uuid, files text[])
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_data_export"($1, $2) $$;
revoke execute on function "api"."complete_data_export"(uuid, text[]) from public, anon, authenticated;
grant execute on function "api"."complete_data_export"(uuid, text[]) to service_role;

create or replace function "api"."fail_data_export"(id uuid, error text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."fail_data_export"($1, $2) $$;
revoke execute on function "api"."fail_data_export"(uuid, text) from public, anon, authenticated;
grant execute on function "api"."fail_data_export"(uuid, text) to service_role;

create or replace function "api"."request_organization_deletion"(tenant uuid, grace interval default '30 days'::interval)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."request_organization_deletion"($1, $2) $$;
revoke execute on function "api"."request_organization_deletion"(uuid, interval) from public, anon;
grant execute on function "api"."request_organization_deletion"(uuid, interval) to authenticated, service_role;

create or replace function "api"."cancel_organization_deletion"(tenant uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."cancel_organization_deletion"($1) $$;
revoke execute on function "api"."cancel_organization_deletion"(uuid) from public, anon;
grant execute on function "api"."cancel_organization_deletion"(uuid) to authenticated, service_role;

create or replace function "api"."organization_deletion"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."organization_deletion"($1) $$;
revoke execute on function "api"."organization_deletion"(uuid) from public, anon;
grant execute on function "api"."organization_deletion"(uuid) to authenticated, service_role;

create or replace function "api"."organization_deletions_of"(tenants uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."organization_deletions_of"($1) $$;
revoke execute on function "api"."organization_deletions_of"(uuid[]) from public, anon;
grant execute on function "api"."organization_deletions_of"(uuid[]) to authenticated, service_role;

create or replace function "api"."due_organization_deletions"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."due_organization_deletions"($1) $$;
revoke execute on function "api"."due_organization_deletions"(integer) from public, anon, authenticated;
grant execute on function "api"."due_organization_deletions"(integer) to service_role;

create or replace function "api"."purge_organization"(tenant uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."purge_organization"($1) $$;
revoke execute on function "api"."purge_organization"(uuid) from public, anon, authenticated;
grant execute on function "api"."purge_organization"(uuid) to service_role;

create or replace function "api"."apply_record_retention"(batch integer default 1000)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."apply_record_retention"($1) $$;
revoke execute on function "api"."apply_record_retention"(integer) from public, anon, authenticated;
grant execute on function "api"."apply_record_retention"(integer) to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block-data data-lifecycle
-- @bsb-hash sha256:4be7b562b329fb1dcc8c097c69ed02653d72ed28de7977837395eae08871c466
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into storage.buckets (id, name, public)
values ('data-exports', 'data-exports', false)
on conflict (id) do nothing;

insert into better_supabase.blocks (name, version, mode)
values ('data-lifecycle', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block data-lifecycle@11 managed
-- @bsb-hash sha256:ddd15ab6c1c08f7690b551c57970c939aa89858db337b1c071ced6acc335f6da
-- Data exports per user or organization from every installed module's tables and the app's, written to a private bucket by the app's export job, and organization deletion with a grace period that disables the tenant before a purge job deletes its rows.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Exports of a user's or an organization's data, written by the app's
-- export job as one NDJSON file per table under {id}/ in the data-exports bucket.
-- better_supabase.data_exports is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."data_exports" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."data_exports" add column if not exists "subject" text;
alter table "better_supabase"."data_exports" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."data_exports" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."data_exports" add column if not exists "status" text not null default 'pending' constraint bsb_data_exports_status_check check ("status" in ('pending', 'running', 'ready', 'failed'));
alter table "better_supabase"."data_exports" add column if not exists "bucket" text not null default 'data-exports';
alter table "better_supabase"."data_exports" add column if not exists "files" text[] not null default '{}';
alter table "better_supabase"."data_exports" add column if not exists "error" text;
alter table "better_supabase"."data_exports" add column if not exists "requested_by" uuid references auth.users (id) on delete set null default auth.uid();
alter table "better_supabase"."data_exports" add column if not exists "requested_at" timestamptz not null default now();
alter table "better_supabase"."data_exports" add column if not exists "completed_at" timestamptz;
alter table "better_supabase"."data_exports" add column if not exists "expires_at" timestamptz;
create index if not exists "data_exports_id_idx" on "better_supabase"."data_exports" ("id");
create unique index if not exists data_exports_open_user_idx on "better_supabase"."data_exports" ("user_id") where "status" in ('pending', 'running') and "subject" = 'user';
create unique index if not exists data_exports_open_tenant_idx on "better_supabase"."data_exports" ("tenant_id") where "status" in ('pending', 'running') and "subject" = 'organization';
create index if not exists data_exports_requested_by_idx on "better_supabase"."data_exports" ("requested_by");
create index if not exists data_exports_user_idx on "better_supabase"."data_exports" ("user_id") where "user_id" is not null;
alter table "better_supabase"."data_exports" enable row level security;
grant select on "better_supabase"."data_exports" to authenticated;
grant all on "better_supabase"."data_exports" to service_role;
create policy bsb_data_exports_select on "better_supabase"."data_exports"
  for select to authenticated
  using ("requested_by" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('data_lifecycle.export'))));

-- Organizations waiting for their purge. Requesting disables the tenant
-- through the access contract; cancelling enables it again unless it was
-- disabled before.
-- better_supabase.organization_deletions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."organization_deletions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."organization_deletions" add column if not exists "requested_by" uuid references auth.users (id) on delete set null default auth.uid();
alter table "better_supabase"."organization_deletions" add column if not exists "requested_at" timestamptz not null default now();
alter table "better_supabase"."organization_deletions" add column if not exists "purge_at" timestamptz;
alter table "better_supabase"."organization_deletions" add column if not exists "cancelled_at" timestamptz;
alter table "better_supabase"."organization_deletions" add column if not exists "purged_at" timestamptz;
alter table "better_supabase"."organization_deletions" add column if not exists "previously_disabled" boolean not null default false;
alter table "better_supabase"."organization_deletions" add column if not exists "disabled_at" timestamptz;
create index if not exists organization_deletions_due_idx on "better_supabase"."organization_deletions" ("purge_at") where "cancelled_at" is null and "purged_at" is null;
create index if not exists organization_deletions_requested_by_idx on "better_supabase"."organization_deletions" ("requested_by") where "requested_by" is not null;
create unique index if not exists "bsb_organization_deletions_tenant_key" on "better_supabase"."organization_deletions" ("tenant_id");
alter table "better_supabase"."organization_deletions" enable row level security;
grant all on "better_supabase"."organization_deletions" to service_role;

-- How long each kind of record is kept: for one tenant, for the tenants
-- on a plan, or for every tenant (both null). A purge keeps a row while
-- retention_for says so, whatever its own older_than argument.
-- better_supabase.retention_policies is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."retention_policies" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."retention_policies" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."retention_policies" add column if not exists "plan" text;
alter table "better_supabase"."retention_policies" add column if not exists "kind" text constraint bsb_retention_policies_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$');
alter table "better_supabase"."retention_policies" add column if not exists "keep" interval constraint bsb_retention_policies_keep_check check ("keep" > interval '0');
alter table "better_supabase"."retention_policies" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "retention_policies_id_idx" on "better_supabase"."retention_policies" ("id");
create unique index if not exists "bsb_retention_policies_kind_key" on "better_supabase"."retention_policies" ("kind", "tenant_id", "plan") nulls not distinct;
create index if not exists retention_policies_tenant_idx on "better_supabase"."retention_policies" ("tenant_id");
alter table "better_supabase"."retention_policies" enable row level security;
grant all on "better_supabase"."retention_policies" to service_role;

-- Legal holds: while one is active (released_at null), no purge deletes
-- the records it covers. A null tenant holds every tenant, a null kind
-- every kind.
-- better_supabase.legal_holds is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."legal_holds" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."legal_holds" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."legal_holds" add column if not exists "kind" text constraint bsb_legal_holds_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$');
alter table "better_supabase"."legal_holds" add column if not exists "reason" text constraint bsb_legal_holds_reason_check check (length("reason") >= 1 and length("reason") <= 1000);
alter table "better_supabase"."legal_holds" add column if not exists "placed_by" uuid references auth.users (id) on delete set null default auth.uid();
alter table "better_supabase"."legal_holds" add column if not exists "placed_at" timestamptz not null default now();
alter table "better_supabase"."legal_holds" add column if not exists "released_by" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."legal_holds" add column if not exists "released_at" timestamptz;
create index if not exists "legal_holds_id_idx" on "better_supabase"."legal_holds" ("id");
create index if not exists legal_holds_tenant_idx on "better_supabase"."legal_holds" ("tenant_id");
create index if not exists legal_holds_active_idx on "better_supabase"."legal_holds" ("tenant_id", "kind") where "released_at" is null;
create index if not exists legal_holds_placed_by_idx on "better_supabase"."legal_holds" ("placed_by") where "placed_by" is not null;
create index if not exists legal_holds_released_by_idx on "better_supabase"."legal_holds" ("released_by") where "released_by" is not null;
alter table "better_supabase"."legal_holds" enable row level security;
grant all on "better_supabase"."legal_holds" to service_role;

-- The tenant's policy for a kind, else its plan's (the shortest when it has
-- several plans), else the policy for every tenant; null without one.
create or replace function "better_supabase"."retention_for"(kind text, tenant text default null)
returns interval
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_keep interval;
begin
  if retention_for.tenant is not null then
    select x."keep" into v_keep from "better_supabase"."retention_policies" x
    where x."kind"::text = retention_for.kind and x."tenant_id"::text = retention_for.tenant;
    if v_keep is not null then
      return v_keep;
    end if;
    
  end if;
  select x."keep" into v_keep from "better_supabase"."retention_policies" x
  where x."kind"::text = retention_for.kind and x."tenant_id" is null and x."plan" is null;
  return v_keep;
end;
$$;

-- The shortest time any policy keeps a kind, so a purge can bound its scan
-- on the timestamp index before it asks retention_for per row.
create or replace function "better_supabase"."retention_floor"(kind text)
returns interval
language sql
stable
security definer
set search_path = ''
as $$
  select min(x."keep") from "better_supabase"."retention_policies" x where x."kind"::text = retention_floor.kind
$$;

-- Whether an active hold covers the kind for the tenant. A null tenant (a
-- row that belongs to no tenant) is covered only by a hold on every tenant.
create or replace function "better_supabase"."is_held"(kind text, tenant text default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind"::text = is_held.kind)
      and (x."tenant_id" is null or x."tenant_id"::text = is_held.tenant)
  )
$$;

-- retention_for and is_held for a purge's where clause: answered once per
-- tenant and statement, kept in a transaction-local setting under the
-- statement's timestamp, so a purge of a million rows asks the policy tables once
-- per tenant instead of once per row. A later statement in the same transaction
-- reads the tables again.
create or replace function "better_supabase"."retention_for_memo"(kind text, tenant text default null)
returns interval
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'rf' || md5(statement_timestamp()::text || retention_for_memo.kind || coalesce(retention_for_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_keep interval;
begin
  if v_memo is not null then
    return nullif(v_memo, '-')::interval;
  end if;
  v_keep := "better_supabase"."retention_for"(retention_for_memo.kind, retention_for_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, coalesce(v_keep::text, '-'));
  return v_keep;
end;
$$;

create or replace function "better_supabase"."is_held_memo"(kind text, tenant text default null)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'ih' || md5(statement_timestamp()::text || is_held_memo.kind || coalesce(is_held_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_held boolean;
begin
  if v_memo is not null then
    return v_memo = 't';
  end if;
  v_held := "better_supabase"."is_held"(is_held_memo.kind, is_held_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, case when v_held then 't' else 'f' end);
  return v_held;
end;
$$;

-- Before when every tenant's rows of a kind may go, so a purge can drop a
-- whole partition: null while any hold covers the kind, else the longest
-- policy or the fallback, whichever keeps more.
create or replace function "better_supabase"."retention_cutoff"(kind text, fallback interval)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select case when exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind"::text = retention_cutoff.kind)
  ) then null else now() - greatest(
    fallback,
    (select max(x."keep") from "better_supabase"."retention_policies" x where x."kind"::text = retention_cutoff.kind)
  ) end
$$;

create or replace function "better_supabase"."set_retention_policy"(kind text, keep interval, tenant uuid default null, plan text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."retention_policies";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  insert into "better_supabase"."retention_policies" as x ("kind", "keep", "tenant_id", "plan")
  values (better_supabase.as_column_type(set_retention_policy.kind, (null::"better_supabase"."retention_policies")."kind"), set_retention_policy.keep, set_retention_policy.tenant, set_retention_policy.plan)
  on conflict ("kind", "tenant_id", "plan") do update set
    "keep" = excluded."keep",
    "updated_at" = now()
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'plan', v_row."plan", 'kind', v_row."kind", 'keep', v_row."keep", 'updated_at', v_row."updated_at");
end;
$$;

create or replace function "better_supabase"."delete_retention_policy"(kind text, tenant uuid default null, plan text default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role removes retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  delete from "better_supabase"."retention_policies" x
  where x."kind"::text = delete_retention_policy.kind
    and x."tenant_id" is not distinct from delete_retention_policy.tenant
    and x."plan" is not distinct from delete_retention_policy.plan;
  return found;
end;
$$;

create or replace function "better_supabase"."list_retention_policies"(kind text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'plan', x."plan", 'kind', x."kind", 'keep', x."keep", 'updated_at', x."updated_at") order by x."kind", x."tenant_id" nulls first, x."plan" nulls first), '[]'::jsonb)
  from "better_supabase"."retention_policies" x
  where list_retention_policies.kind is null or x."kind"::text = list_retention_policies.kind
$$;

create or replace function "better_supabase"."place_legal_hold"(reason text, tenant uuid default null, kind text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role places legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  insert into "better_supabase"."legal_holds" ("reason", "tenant_id", "kind", "placed_by")
  values (place_legal_hold.reason, place_legal_hold.tenant, better_supabase.as_column_type(place_legal_hold.kind, (null::"better_supabase"."legal_holds")."kind"), auth.uid())
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'kind', v_row."kind", 'reason', v_row."reason", 'placed_by', v_row."placed_by", 'placed_at', v_row."placed_at", 'released_by', v_row."released_by", 'released_at', v_row."released_at");
end;
$$;

-- Releasing keeps the row, so the holds stay on record.
create or replace function "better_supabase"."release_legal_hold"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role releases legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  update "better_supabase"."legal_holds" x set "released_at" = now(), "released_by" = auth.uid()
  where x."id" = release_legal_hold.id and x."released_at" is null
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'kind', v_row."kind", 'reason', v_row."reason", 'placed_by', v_row."placed_by", 'placed_at', v_row."placed_at", 'released_by', v_row."released_by", 'released_at', v_row."released_at");
end;
$$;

create or replace function "better_supabase"."list_legal_holds"(include_released boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'kind', x."kind", 'reason', x."reason", 'placed_by', x."placed_by", 'placed_at', x."placed_at", 'released_by', x."released_by", 'released_at', x."released_at") order by x."placed_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."legal_holds" x
  where list_legal_holds.include_released or x."released_at" is null
$$;

revoke execute on function "better_supabase"."retention_for"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_floor"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."is_held"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_for_memo"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."is_held_memo"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_cutoff"(text, interval) from public, anon, authenticated;
revoke execute on function "better_supabase"."set_retention_policy"(text, interval, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."delete_retention_policy"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_retention_policies"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."place_legal_hold"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."release_legal_hold"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_legal_holds"(boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."retention_for"(text, text) to service_role;
grant execute on function "better_supabase"."retention_floor"(text) to service_role;
grant execute on function "better_supabase"."is_held"(text, text) to service_role;
grant execute on function "better_supabase"."retention_for_memo"(text, text) to service_role;
grant execute on function "better_supabase"."is_held_memo"(text, text) to service_role;
grant execute on function "better_supabase"."retention_cutoff"(text, interval) to service_role;
grant execute on function "better_supabase"."set_retention_policy"(text, interval, uuid, text) to service_role;
grant execute on function "better_supabase"."delete_retention_policy"(text, uuid, text) to service_role;
grant execute on function "better_supabase"."list_retention_policies"(text) to service_role;
grant execute on function "better_supabase"."place_legal_hold"(text, uuid, text) to service_role;
grant execute on function "better_supabase"."release_legal_hold"(uuid) to service_role;
grant execute on function "better_supabase"."list_legal_holds"(boolean) to service_role;

-- Deletes the rows of the storage limitation kinds whose retention policy has
-- run out (service role): rejected and withdrawn job applications, mail opens
-- and clicks, call recordings and enrichment data, each only when its module is
-- installed. At most batch rows per kind and call. A legal hold on the kind or a
-- restriction of processing on the row's record keeps it. Returns { kind: rows,
-- objects: [{ bucket, path }] }, the Storage objects of deleted recordings for
-- the caller to remove.
create or replace function "better_supabase"."purge_expired_records"(batch integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_objects jsonb := '[]'::jsonb;
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges expired records' using errcode = '42501', hint = 'DATA_PURGE_FORBIDDEN';
  end if;
  return v_done || jsonb_build_object('objects', v_objects);
end;
$$;
revoke execute on function "better_supabase"."purge_expired_records"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."purge_expired_records"(integer) to service_role;

-- Fiscal retention: how long each organization keeps its invoices, entries
-- and payments, counted from the end of their fiscal year. extended is the
-- 10-year flag (real estate, OSS supplies); the default is 7 years.
-- better_supabase.fiscal_retention_settings is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."fiscal_retention_settings" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."fiscal_retention_settings" add column if not exists "extended" boolean not null default false;
alter table "better_supabase"."fiscal_retention_settings" add column if not exists "updated_at" timestamptz not null default now();
create unique index if not exists "bsb_fiscal_retention_settings_tenant_key" on "better_supabase"."fiscal_retention_settings" ("tenant_id");
alter table "better_supabase"."fiscal_retention_settings" enable row level security;
grant all on "better_supabase"."fiscal_retention_settings" to service_role;

-- The date until which each held row must stay, by table and row key. An
-- authorization layer compares retain_until with the clock before it lets a
-- caller delete the row. stamp_fiscal_retention keeps it current and only ever
-- extends it.
-- better_supabase.fiscal_retained is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."fiscal_retained" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."fiscal_retained" add column if not exists "table_name" text;
alter table "better_supabase"."fiscal_retained" add column if not exists "row_key" text;
alter table "better_supabase"."fiscal_retained" add column if not exists "retain_until" date;
alter table "better_supabase"."fiscal_retained" add column if not exists "stamped_at" timestamptz not null default now();
create index if not exists fiscal_retained_tenant_idx on "better_supabase"."fiscal_retained" ("tenant_id");
create unique index if not exists "bsb_fiscal_retained_row_key" on "better_supabase"."fiscal_retained" ("table_name", "row_key");
alter table "better_supabase"."fiscal_retained" enable row level security;
grant all on "better_supabase"."fiscal_retained" to service_role;

-- The held rows of a purged organization, kept as JSON until retain_until.
-- Only the service role and platform staff read it.
-- better_supabase.fiscal_archive is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."fiscal_archive" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."fiscal_archive" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."fiscal_archive" add column if not exists "table_name" text;
alter table "better_supabase"."fiscal_archive" add column if not exists "row_key" text;
alter table "better_supabase"."fiscal_archive" add column if not exists "row_data" jsonb;
alter table "better_supabase"."fiscal_archive" add column if not exists "retain_until" date;
alter table "better_supabase"."fiscal_archive" add column if not exists "archived_at" timestamptz not null default now();
create index if not exists "fiscal_archive_id_idx" on "better_supabase"."fiscal_archive" ("id");
create index if not exists fiscal_archive_tenant_idx on "better_supabase"."fiscal_archive" ("tenant_id", "id");
create index if not exists fiscal_archive_retain_idx on "better_supabase"."fiscal_archive" ("retain_until");
create unique index if not exists "bsb_fiscal_archive_row_key" on "better_supabase"."fiscal_archive" ("table_name", "row_key");
alter table "better_supabase"."fiscal_archive" enable row level security;
grant select on "better_supabase"."fiscal_archive" to authenticated;
grant all on "better_supabase"."fiscal_archive" to service_role;

-- The last day a row dated on_date must be kept: the end of its fiscal year
-- (the month fiscalYearEnd closes it) plus the organization's retention years.
create or replace function "better_supabase"."fiscal_retain_until"(tenant text, on_date date)
returns date
language sql
stable
security invoker
set search_path = ''
as $$
  select (
    make_date(
      extract(year from fiscal_retain_until.on_date)::integer
        + case when extract(month from fiscal_retain_until.on_date) > 12 then 1 else 0 end,
      12, 1
    ) + interval '1 month - 1 day'
    + make_interval(years => case when exists (
      select 1 from "better_supabase"."fiscal_retention_settings" x where x."tenant_id"::text = fiscal_retain_until.tenant and x."extended"
    ) then 10 else 7 end)
  )::date
$$;

-- Sets the 10-year flag for an organization (service role). Restamping extends
-- the rows already held; it never shortens a period.
create or replace function "better_supabase"."set_fiscal_retention"(tenant uuid, extended boolean)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."fiscal_retention_settings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  insert into "better_supabase"."fiscal_retention_settings" as x ("tenant_id", "extended")
  values (set_fiscal_retention.tenant, set_fiscal_retention.extended)
  on conflict ("tenant_id") do update set "extended" = excluded."extended", "updated_at" = now()
  returning * into v_row;
  perform "better_supabase"."fiscal_stamp"(set_fiscal_retention.tenant::text);
  return jsonb_build_object('tenant_id', v_row."tenant_id", 'extended', v_row."extended", 'updated_at', v_row."updated_at");
end;
$$;

-- An organization's fiscal retention: the flag, the years, the rows held and
-- archived, and the last day any of them must be kept.
create or replace function "better_supabase"."get_fiscal_retention"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'extended', coalesce((select x."extended" from "better_supabase"."fiscal_retention_settings" x where x."tenant_id" = get_fiscal_retention.tenant), false),
    'years', case when coalesce((select x."extended" from "better_supabase"."fiscal_retention_settings" x where x."tenant_id" = get_fiscal_retention.tenant), false) then 10 else 7 end,
    'held', (select count(*) from "better_supabase"."fiscal_retained" k where k."tenant_id" = get_fiscal_retention.tenant),
    'archived', (select count(*) from "better_supabase"."fiscal_archive" k where k."tenant_id" = get_fiscal_retention.tenant),
    'retainUntil', (select max(m) from (
      select max(k."retain_until") as m from "better_supabase"."fiscal_retained" k where k."tenant_id" = get_fiscal_retention.tenant
      union all
      select max(k."retain_until") from "better_supabase"."fiscal_archive" k where k."tenant_id" = get_fiscal_retention.tenant
    ) u)
  )
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare. No caller check: only erase_data_subject
-- and the service-role functions below run it.
create or replace function "better_supabase"."fiscal_stamp"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  return v_done;
end;
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare (service role). Run it after rows are
-- issued or posted; deleting an organization and erasing a person stamp first.
-- Returns { table: rows stamped }.
create or replace function "better_supabase"."stamp_fiscal_retention"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role stamps fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  return "better_supabase"."fiscal_stamp"(stamp_fiscal_retention.tenant);
end;
$$;

-- Copies the held rows of a tenant to the archive, stamping them first
-- (service role). purge_organization calls it before it deletes anything, and
-- the purger calls it before the archive export. Returns { table: rows copied }.
create or replace function "better_supabase"."archive_fiscal_rows"(tenant text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role archives fiscal rows' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  perform "better_supabase"."fiscal_stamp"(archive_fiscal_rows.tenant);
  return v_done;
end;
$$;

-- A page of the archived rows of a tenant, after the row id `after` (service
-- role): { rows: [{ id, table, key, data, retainUntil, archivedAt }], after }.
create or replace function "better_supabase"."list_fiscal_archive"(tenant text, table_name text default null, after uuid default null, page_size integer default 1000)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_size integer := greatest(1, least(coalesce(page_size, 1000), 10000));
  v_rows jsonb;
  v_last uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role reads the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'table', p."table_name", 'key', p."row_key", 'data', p."row_data", 'retainUntil', p."retain_until", 'archivedAt', p."archived_at") order by p."id"), '[]'::jsonb), (array_agg(p."id" order by p."id" desc))[1]
  into v_rows, v_last
  from (
    select * from "better_supabase"."fiscal_archive" x
    where x."tenant_id"::text = list_fiscal_archive.tenant
      and (list_fiscal_archive.table_name is null or x."table_name" = list_fiscal_archive.table_name)
      and (list_fiscal_archive.after is null or x."id" > list_fiscal_archive.after)
    order by x."id"
    limit v_size
  ) p;
  return jsonb_build_object('rows', v_rows, 'after', case when jsonb_array_length(v_rows) < v_size then null else v_last end);
end;
$$;

-- Deletes archived rows whose period is over (service role); returns how many.
create or replace function "better_supabase"."purge_fiscal_archive"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  with due as (
    select x."id" from "better_supabase"."fiscal_archive" x
    where x."retain_until" < current_date
    order by x."retain_until"
    limit greatest(1, least(coalesce(max_rows, 1000), 10000))
    for update skip locked
  ), gone as (
    delete from "better_supabase"."fiscal_archive" x using due where x."id" = due."id" returning 1
  )
  select count(*) into v_count from gone;
  return jsonb_build_object('deleted', v_count);
end;
$$;

revoke execute on function "better_supabase"."fiscal_retain_until"(text, date) from public, anon, authenticated;
revoke execute on function "better_supabase"."set_fiscal_retention"(uuid, boolean) from public, anon, authenticated;
revoke execute on function "better_supabase"."get_fiscal_retention"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."fiscal_stamp"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."stamp_fiscal_retention"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."archive_fiscal_rows"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_fiscal_archive"(text, text, uuid, integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."purge_fiscal_archive"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."fiscal_retain_until"(text, date) to service_role;
grant execute on function "better_supabase"."set_fiscal_retention"(uuid, boolean) to service_role;
grant execute on function "better_supabase"."get_fiscal_retention"(uuid) to service_role;
grant execute on function "better_supabase"."fiscal_stamp"(text) to service_role;
grant execute on function "better_supabase"."stamp_fiscal_retention"(text) to service_role;
grant execute on function "better_supabase"."archive_fiscal_rows"(text) to service_role;
grant execute on function "better_supabase"."list_fiscal_archive"(text, text, uuid, integer) to service_role;
grant execute on function "better_supabase"."purge_fiscal_archive"(integer) to service_role;


-- One row per data subject request (GDPR Arts. 15 to 18, 20 and 21). due_at
-- is one month after receipt; extended_at records the single extension of two
-- further months. restricted_at marks a fulfilled restriction request (Art.
-- 18): erasure and purges leave the record alone until lifted_at, which needs
-- subject_notified_at, the time the subject was told (Art. 18(3)).
-- better_supabase.data_subject_requests is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."data_subject_requests" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."data_subject_requests" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."data_subject_requests" add column if not exists "kind" text constraint bsb_data_subject_requests_kind_check check ("kind" in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection'));
alter table "better_supabase"."data_subject_requests" add column if not exists "requester" text constraint bsb_data_subject_requests_requester_check check (length("requester") >= 1 and length("requester") <= 320);
alter table "better_supabase"."data_subject_requests" add column if not exists "subject_type" text;
alter table "better_supabase"."data_subject_requests" add column if not exists "subject_id" text;
alter table "better_supabase"."data_subject_requests" add column if not exists "details" text constraint bsb_data_subject_requests_details_check check ("details" is null or length("details") <= 5000);
alter table "better_supabase"."data_subject_requests" add column if not exists "status" text not null default 'received' constraint bsb_data_subject_requests_status_check check ("status" in ('received', 'verified', 'fulfilled', 'refused'));
alter table "better_supabase"."data_subject_requests" add column if not exists "received_at" timestamptz not null default now();
alter table "better_supabase"."data_subject_requests" add column if not exists "received_by" uuid;
alter table "better_supabase"."data_subject_requests" add column if not exists "due_at" timestamptz;
alter table "better_supabase"."data_subject_requests" add column if not exists "extended_at" timestamptz;
alter table "better_supabase"."data_subject_requests" add column if not exists "extension_reason" text;
alter table "better_supabase"."data_subject_requests" add column if not exists "verified_at" timestamptz;
alter table "better_supabase"."data_subject_requests" add column if not exists "verified_by" uuid;
alter table "better_supabase"."data_subject_requests" add column if not exists "verification_method" text;
alter table "better_supabase"."data_subject_requests" add column if not exists "export_id" uuid;
alter table "better_supabase"."data_subject_requests" add column if not exists "resolution" text;
alter table "better_supabase"."data_subject_requests" add column if not exists "closed_at" timestamptz;
alter table "better_supabase"."data_subject_requests" add column if not exists "closed_by" uuid;
alter table "better_supabase"."data_subject_requests" add column if not exists "restricted_at" timestamptz;
alter table "better_supabase"."data_subject_requests" add column if not exists "lifted_at" timestamptz;
alter table "better_supabase"."data_subject_requests" add column if not exists "lifted_by" uuid;
alter table "better_supabase"."data_subject_requests" add column if not exists "subject_notified_at" timestamptz;
alter table "better_supabase"."data_subject_requests" add column if not exists "lift_reason" text constraint bsb_data_subject_requests_lift_reason_check check ("lift_reason" is null or length("lift_reason") <= 2000);
create index if not exists "data_subject_requests_id_idx" on "better_supabase"."data_subject_requests" ("id");
create index if not exists data_subject_requests_tenant_idx on "better_supabase"."data_subject_requests" ("tenant_id");
create index if not exists data_subject_requests_open_idx on "better_supabase"."data_subject_requests" ("tenant_id", "due_at") where "closed_at" is null;
create index if not exists data_subject_requests_restricted_idx on "better_supabase"."data_subject_requests" ("tenant_id", "subject_type", "subject_id") where "restricted_at" is not null and "lifted_at" is null;
alter table "better_supabase"."data_subject_requests" enable row level security;
grant all on "better_supabase"."data_subject_requests" to service_role;

-- Opens a request: kind is access, erasure, rectification, portability,
-- restriction or objection; requester says who asked (an email address or a
-- name). A request about a record names it with subject_type and subject_id,
-- which an access, portability or restriction request needs to be fulfilled.
-- The due date is one calendar month after receipt (Art. 12(3)).
create or replace function "better_supabase"."open_data_subject_request"(tenant uuid, kind text, requester text, subject_type text default null, subject_id text default null, details text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_data_subject_request.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if open_data_subject_request.kind is null or open_data_subject_request.kind not in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection') then
    raise exception 'kind must be access, erasure, rectification, portability, restriction or objection' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if open_data_subject_request.requester is null or length(trim(open_data_subject_request.requester)) = 0 then
    raise exception 'requester is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if (open_data_subject_request.subject_type is null) <> (open_data_subject_request.subject_id is null) then
    raise exception 'subject_type and subject_id go together' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  insert into "better_supabase"."data_subject_requests" ("tenant_id", "kind", "requester", "subject_type", "subject_id", "details", "received_by", "received_at", "due_at")
  values (open_data_subject_request.tenant, open_data_subject_request.kind, trim(open_data_subject_request.requester), open_data_subject_request.subject_type, open_data_subject_request.subject_id, open_data_subject_request.details, auth.uid(), now(), now() + interval '1 month')
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'kind', v_row."kind", 'requester', v_row."requester", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'details', v_row."details", 'status', v_row."status", 'received_at', v_row."received_at", 'received_by', v_row."received_by", 'due_at', v_row."due_at", 'extended_at', v_row."extended_at", 'extension_reason', v_row."extension_reason", 'verified_at', v_row."verified_at", 'verified_by', v_row."verified_by", 'verification_method', v_row."verification_method", 'export_id', v_row."export_id", 'resolution', v_row."resolution", 'closed_at', v_row."closed_at", 'closed_by', v_row."closed_by", 'restricted_at', v_row."restricted_at", 'lifted_at', v_row."lifted_at", 'lifted_by', v_row."lifted_by", 'subject_notified_at', v_row."subject_notified_at", 'lift_reason', v_row."lift_reason");
end;
$$;

-- Records that the requester's identity was checked (Art. 12(6)); method says
-- how, for example "signed in" or "ID document".
-- @bsb-human-only
create or replace function "better_supabase"."verify_data_subject_request"(id uuid, method text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = verify_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if verify_data_subject_request.method is null or length(trim(verify_data_subject_request.method)) = 0 then
    raise exception 'method is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'verified', "verified_at" = now(), "verified_by" = auth.uid(), "verification_method" = trim(verify_data_subject_request.method)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'kind', v_row."kind", 'requester', v_row."requester", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'details', v_row."details", 'status', v_row."status", 'received_at', v_row."received_at", 'received_by', v_row."received_by", 'due_at', v_row."due_at", 'extended_at', v_row."extended_at", 'extension_reason', v_row."extension_reason", 'verified_at', v_row."verified_at", 'verified_by', v_row."verified_by", 'verification_method', v_row."verification_method", 'export_id', v_row."export_id", 'resolution', v_row."resolution", 'closed_at', v_row."closed_at", 'closed_by', v_row."closed_by", 'restricted_at', v_row."restricted_at", 'lifted_at', v_row."lifted_at", 'lifted_by', v_row."lifted_by", 'subject_notified_at', v_row."subject_notified_at", 'lift_reason', v_row."lift_reason");
end;
$$;

-- Extends the due date by two further months, once, when the request is
-- complex or there are many of them (Art. 12(3)): three calendar months after
-- receipt. The reason is kept for the requester.
create or replace function "better_supabase"."extend_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = extend_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."extended_at" is not null then
    raise exception 'the due date was already extended once' using errcode = 'PT409', hint = 'DSAR_EXTENDED';
  end if;
  if extend_data_subject_request.reason is null or length(trim(extend_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "due_at" = x."received_at" + interval '3 months', "extended_at" = now(), "extension_reason" = trim(extend_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'kind', v_row."kind", 'requester', v_row."requester", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'details', v_row."details", 'status', v_row."status", 'received_at', v_row."received_at", 'received_by', v_row."received_by", 'due_at', v_row."due_at", 'extended_at', v_row."extended_at", 'extension_reason', v_row."extension_reason", 'verified_at', v_row."verified_at", 'verified_by', v_row."verified_by", 'verification_method', v_row."verification_method", 'export_id', v_row."export_id", 'resolution', v_row."resolution", 'closed_at', v_row."closed_at", 'closed_by', v_row."closed_by", 'restricted_at', v_row."restricted_at", 'lifted_at', v_row."lifted_at", 'lifted_by', v_row."lifted_by", 'subject_notified_at', v_row."subject_notified_at", 'lift_reason', v_row."lift_reason");
end;
$$;

-- Fulfils a verified request. Access and portability start the NDJSON export
-- of the named record (request_subject_export) and keep its id; the export job
-- writes the files. Erasure refuses while a legal hold covers every kind of
-- record and otherwise records that the app deleted or anonymized the data;
-- rectification records what changed; restriction marks the named record
-- restricted until lift_data_subject_restriction; objection records whether
-- processing stopped or which compelling grounds override it (Art. 21(1)).
-- resolution is required for all four.
-- @bsb-human-only
create or replace function "better_supabase"."fulfil_data_subject_request"(id uuid, resolution text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
  v_export jsonb;
  v_export_id uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = fulfil_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."kind" in ('access', 'portability') then
    if v_row."subject_type" is null then
      raise exception 'an access or portability request names the record to export' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    v_export := "better_supabase"."request_subject_export"(v_row."subject_type", v_row."subject_id", 'ndjson');
    v_export_id := (v_export ->> 'id')::uuid;
  else
    if fulfil_data_subject_request.resolution is null or length(trim(fulfil_data_subject_request.resolution)) = 0 then
      raise exception 'resolution is required' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    if v_row."kind" = 'erasure' and "better_supabase"."is_held"('data_subject_request', v_row."tenant_id"::text) then
      raise exception 'a legal hold stops the erasure; refuse the request with its reason' using errcode = '55000', hint = 'DSAR_HELD';
    end if;
    if v_row."kind" = 'erasure' and v_row."subject_type" is not null and "better_supabase"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id") then
      raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
    end if;
    if v_row."kind" = 'restriction' and v_row."subject_type" is null then
      raise exception 'a restriction request names the record to restrict' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'fulfilled', "closed_at" = now(), "closed_by" = auth.uid(), "export_id" = v_export_id, "resolution" = nullif(trim(fulfil_data_subject_request.resolution), ''),
    "restricted_at" = case when x."kind" = 'restriction' then now() end
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'kind', v_row."kind", 'requester', v_row."requester", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'details', v_row."details", 'status', v_row."status", 'received_at', v_row."received_at", 'received_by', v_row."received_by", 'due_at', v_row."due_at", 'extended_at', v_row."extended_at", 'extension_reason', v_row."extension_reason", 'verified_at', v_row."verified_at", 'verified_by', v_row."verified_by", 'verification_method', v_row."verification_method", 'export_id', v_row."export_id", 'resolution', v_row."resolution", 'closed_at', v_row."closed_at", 'closed_by', v_row."closed_by", 'restricted_at', v_row."restricted_at", 'lifted_at', v_row."lifted_at", 'lifted_by', v_row."lifted_by", 'subject_notified_at', v_row."subject_notified_at", 'lift_reason', v_row."lift_reason");
end;
$$;

-- Refuses a request with its reason (Art. 12(4)): the requester gets it with
-- the right to complain to the supervisory authority.
-- @bsb-human-only
create or replace function "better_supabase"."refuse_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = refuse_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if refuse_data_subject_request.reason is null or length(trim(refuse_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'refused', "closed_at" = now(), "closed_by" = auth.uid(), "resolution" = trim(refuse_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'kind', v_row."kind", 'requester', v_row."requester", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'details', v_row."details", 'status', v_row."status", 'received_at', v_row."received_at", 'received_by', v_row."received_by", 'due_at', v_row."due_at", 'extended_at', v_row."extended_at", 'extension_reason', v_row."extension_reason", 'verified_at', v_row."verified_at", 'verified_by', v_row."verified_by", 'verification_method', v_row."verification_method", 'export_id', v_row."export_id", 'resolution', v_row."resolution", 'closed_at', v_row."closed_at", 'closed_by', v_row."closed_by", 'restricted_at', v_row."restricted_at", 'lifted_at', v_row."lifted_at", 'lifted_by', v_row."lifted_by", 'subject_notified_at', v_row."subject_notified_at", 'lift_reason', v_row."lift_reason");
end;
$$;

-- Lifts the restriction a fulfilled restriction request placed (Art. 18(3)).
-- notified_at is when the subject was told that the restriction ends; it must
-- not be in the future, so the subject always hears first. The reason says
-- which ground ended (the accuracy was verified, the objection was decided).
create or replace function "better_supabase"."lift_data_subject_restriction"(id uuid, notified_at timestamptz, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = lift_data_subject_restriction.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'restriction' or v_row."restricted_at" is null then
    raise exception 'only a fulfilled restriction request is lifted' using errcode = 'PT409', hint = 'DSAR_NOT_RESTRICTED';
  end if;
  if v_row."lifted_at" is not null then
    raise exception 'the restriction was already lifted' using errcode = 'PT409', hint = 'DSAR_LIFTED';
  end if;
  if lift_data_subject_restriction.notified_at is null or lift_data_subject_restriction.notified_at > now() then
    raise exception 'tell the subject before the restriction is lifted (Art. 18(3)) and pass when' using errcode = '22023', hint = 'DSAR_NOT_NOTIFIED';
  end if;
  if lift_data_subject_restriction.reason is null or length(trim(lift_data_subject_restriction.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "lifted_at" = now(), "lifted_by" = auth.uid(), "subject_notified_at" = lift_data_subject_restriction.notified_at, "lift_reason" = trim(lift_data_subject_restriction.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'kind', v_row."kind", 'requester', v_row."requester", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'details', v_row."details", 'status', v_row."status", 'received_at', v_row."received_at", 'received_by', v_row."received_by", 'due_at', v_row."due_at", 'extended_at', v_row."extended_at", 'extension_reason', v_row."extension_reason", 'verified_at', v_row."verified_at", 'verified_by', v_row."verified_by", 'verification_method', v_row."verification_method", 'export_id', v_row."export_id", 'resolution', v_row."resolution", 'closed_at', v_row."closed_at", 'closed_by', v_row."closed_by", 'restricted_at', v_row."restricted_at", 'lifted_at', v_row."lifted_at", 'lifted_by', v_row."lifted_by", 'subject_notified_at', v_row."subject_notified_at", 'lift_reason', v_row."lift_reason");
end;
$$;

-- Whether the subject has an active restriction of processing in the tenant:
-- a fulfilled restriction request that was not lifted. Erasure and the purges
-- of the data-lifecycle module skip the subject's rows while it holds.
create or replace function "better_supabase"."is_subject_restricted"(tenant text, subject_type text, subject_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."data_subject_requests" x
    where x."tenant_id" = better_supabase.try_column_type(is_subject_restricted.tenant, (null::"better_supabase"."data_subject_requests")."tenant_id")
      and x."subject_type" = is_subject_restricted.subject_type
      and x."subject_id" = is_subject_restricted.subject_id
      and x."restricted_at" is not null
      and x."lifted_at" is null
  )
$$;

-- The organization's requests, the nearest due date first. status filters by
-- status; open_only leaves out fulfilled and refused ones. overdue is true for
-- an open request past its due date.
create or replace function "better_supabase"."list_data_subject_requests"(tenant uuid, status text default null, open_only boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'kind', x."kind", 'requester', x."requester", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'details', x."details", 'status', x."status", 'received_at', x."received_at", 'received_by', x."received_by", 'due_at', x."due_at", 'extended_at', x."extended_at", 'extension_reason', x."extension_reason", 'verified_at', x."verified_at", 'verified_by', x."verified_by", 'verification_method', x."verification_method", 'export_id', x."export_id", 'resolution', x."resolution", 'closed_at', x."closed_at", 'closed_by', x."closed_by", 'restricted_at', x."restricted_at", 'lifted_at', x."lifted_at", 'lifted_by', x."lifted_by", 'subject_notified_at', x."subject_notified_at", 'lift_reason', x."lift_reason") || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) order by x."due_at", x."id")
    from "better_supabase"."data_subject_requests" x
    where x."tenant_id" = list_data_subject_requests.tenant
      and (list_data_subject_requests.status is null or x."status" = list_data_subject_requests.status)
      and (not list_data_subject_requests.open_only or x."closed_at" is null)
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) from public, anon;
revoke execute on function "better_supabase"."verify_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."extend_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."fulfil_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."refuse_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."lift_data_subject_restriction"(uuid, timestamptz, text) from public, anon;
revoke execute on function "better_supabase"."is_subject_restricted"(text, text, text) from public, anon, authenticated;
-- The organization's data subject requests as a keyset page, the nearest due date first (ADR 1077). filters is { status, kind (each a value or a list), open (true leaves out fulfilled and refused ones), overdue (true keeps the open ones past their due date), search (subject id and requester), sort (dueAt, receivedAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_data_subject_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_data_subject_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'kind' then (x."kind"::text)::text end) as v
      from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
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
      select 1 from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueAt', 'receivedAt') then
    raise exception 'sort is one of dueAt, receivedAt' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'kind', x."kind", 'requester', x."requester", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'details', x."details", 'status', x."status", 'received_at', x."received_at", 'received_by', x."received_by", 'due_at', x."due_at", 'extended_at', x."extended_at", 'extension_reason', x."extension_reason", 'verified_at', x."verified_at", 'verified_by', x."verified_by", 'verification_method', x."verification_method", 'export_id', x."export_id", 'resolution', x."resolution", 'closed_at', x."closed_at", 'closed_by', x."closed_by", 'restricted_at', x."restricted_at", 'lifted_at', x."lifted_at", 'lifted_by', x."lifted_by", 'subject_notified_at', x."subject_notified_at", 'lift_reason', x."lift_reason") || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'kind', x."kind", 'requester', x."requester", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'details', x."details", 'status', x."status", 'received_at', x."received_at", 'received_by', x."received_by", 'due_at', x."due_at", 'extended_at', x."extended_at", 'extension_reason', x."extension_reason", 'verified_at', x."verified_at", 'verified_by', x."verified_by", 'verification_method', x."verification_method", 'export_id', x."export_id", 'resolution', x."resolution", 'closed_at', x."closed_at", 'closed_by', x."closed_by", 'restricted_at', x."restricted_at", 'lifted_at', x."lifted_at", 'lifted_by', x."lifted_by", 'subject_notified_at', x."subject_notified_at", 'lift_reason', x."lift_reason") || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'kind', x."kind", 'requester', x."requester", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'details', x."details", 'status', x."status", 'received_at', x."received_at", 'received_by', x."received_by", 'due_at', x."due_at", 'extended_at', x."extended_at", 'extension_reason', x."extension_reason", 'verified_at', x."verified_at", 'verified_by', x."verified_by", 'verification_method', x."verification_method", 'export_id', x."export_id", 'resolution', x."resolution", 'closed_at', x."closed_at", 'closed_by', x."closed_by", 'restricted_at', x."restricted_at", 'lifted_at', x."lifted_at", 'lifted_by', x."lifted_by", 'subject_notified_at', x."subject_notified_at", 'lift_reason', x."lift_reason") || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'kind', x."kind", 'requester', x."requester", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'details', x."details", 'status', x."status", 'received_at', x."received_at", 'received_by', x."received_by", 'due_at', x."due_at", 'extended_at', x."extended_at", 'extension_reason', x."extension_reason", 'verified_at', x."verified_at", 'verified_by', x."verified_by", 'verification_method', x."verification_method", 'export_id', x."export_id", 'resolution', x."resolution", 'closed_at', x."closed_at", 'closed_by', x."closed_by", 'restricted_at', x."restricted_at", 'lifted_at', x."lifted_at", 'lifted_by', x."lifted_by", 'subject_notified_at', x."subject_notified_at", 'lift_reason', x."lift_reason") || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'kind', x."kind", 'requester', x."requester", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'details', x."details", 'status', x."status", 'received_at', x."received_at", 'received_by', x."received_by", 'due_at', x."due_at", 'extended_at', x."extended_at", 'extension_reason', x."extension_reason", 'verified_at', x."verified_at", 'verified_by', x."verified_by", 'verification_method', x."verification_method", 'export_id', x."export_id", 'resolution', x."resolution", 'closed_at', x."closed_at", 'closed_by', x."closed_by", 'restricted_at', x."restricted_at", 'lifted_at', x."lifted_at", 'lifted_by', x."lifted_by", 'subject_notified_at', x."subject_notified_at", 'lift_reason', x."lift_reason") || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."received_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'kind', x."kind", 'requester', x."requester", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'details', x."details", 'status', x."status", 'received_at', x."received_at", 'received_by', x."received_by", 'due_at', x."due_at", 'extended_at', x."extended_at", 'extension_reason', x."extension_reason", 'verified_at', x."verified_at", 'verified_by', x."verified_by", 'verification_method', x."verification_method", 'export_id', x."export_id", 'resolution', x."resolution", 'closed_at', x."closed_at", 'closed_by', x."closed_by", 'restricted_at', x."restricted_at", 'lifted_at', x."lifted_at", 'lifted_by', x."lifted_by", 'subject_notified_at', x."subject_notified_at", 'lift_reason', x."lift_reason") || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at" <= (v_after ->> 0)::timestamptz and ((x."received_at" < (v_after ->> 0)::timestamptz) or (x."received_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."received_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."data_subject_requests" x
      where x."tenant_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_data_subject_requests"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_data_subject_requests"(uuid, jsonb) to authenticated, service_role;

-- One data subject request, or a not-found error. Needs the export permission.
create or replace function "better_supabase"."get_data_subject_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."data_subject_requests"%rowtype;
begin
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = get_data_subject_request.request_id;
  if not found then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'kind', v_row."kind", 'requester', v_row."requester", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'details', v_row."details", 'status', v_row."status", 'received_at', v_row."received_at", 'received_by', v_row."received_by", 'due_at', v_row."due_at", 'extended_at', v_row."extended_at", 'extension_reason', v_row."extension_reason", 'verified_at', v_row."verified_at", 'verified_by', v_row."verified_by", 'verification_method', v_row."verification_method", 'export_id', v_row."export_id", 'resolution', v_row."resolution", 'closed_at', v_row."closed_at", 'closed_by', v_row."closed_by", 'restricted_at', v_row."restricted_at", 'lifted_at', v_row."lifted_at", 'lifted_by', v_row."lifted_by", 'subject_notified_at', v_row."subject_notified_at", 'lift_reason', v_row."lift_reason") || jsonb_build_object('overdue', v_row."closed_at" is null and v_row."due_at" < now());
end;
$$;
revoke execute on function "better_supabase"."get_data_subject_request"(uuid) from public, anon;
grant execute on function "better_supabase"."get_data_subject_request"(uuid) to authenticated, service_role;

revoke execute on function "better_supabase"."list_data_subject_requests"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) to authenticated, service_role;
grant execute on function "better_supabase"."verify_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."extend_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."fulfil_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."refuse_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."lift_data_subject_restriction"(uuid, timestamptz, text) to authenticated, service_role;
grant execute on function "better_supabase"."is_subject_restricted"(text, text, text) to service_role;
grant execute on function "better_supabase"."list_data_subject_requests"(uuid, text, boolean) to authenticated, service_role;

-- Erases the data of the request's person across the modules' tables that
-- declare a lifecycle erase mode (ADR 0903). delete removes the rows, anonymize
-- sets the personal columns to null and keeps the row, keep leaves it. A table
-- under an active legal hold is untouched and listed under held. The request
-- must be a verified, open erasure of a record whose processing is not
-- restricted (Art. 18); fulfil_data_subject_request closes it.
create or replace function "better_supabase"."erase_data_subject"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
  v_count bigint;
  v_removed jsonb := '{}'::jsonb;
  v_blanked jsonb := '{}'::jsonb;
  v_kept jsonb := '{}'::jsonb;
  v_held jsonb := '{}'::jsonb;
begin
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = erase_data_subject.request_id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'erasure' then
    raise exception 'only an erasure request is executed' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = 'PT409', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."subject_type" is null then
    raise exception 'an erasure request names the record to erase' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if "better_supabase"."is_subject_restricted"(v_row."tenant_id"::text, v_row."subject_type", v_row."subject_id") then
    raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
  end if;

  if "better_supabase"."is_held"('audit', v_row."tenant_id"::text) then
    select count(*) into v_count from "better_supabase"."data_subject_requests" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('better_supabase.data_subject_requests', v_count);
  else
    select count(*) into v_count from "better_supabase"."data_subject_requests" x where x."tenant_id"::text = v_row."tenant_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
      v_kept := v_kept || jsonb_build_object('better_supabase.data_subject_requests', v_count);
  end if;
  return jsonb_build_object('removed', v_removed, 'blanked', v_blanked, 'kept', v_kept, 'held', v_held);
end;
$$;

revoke execute on function "better_supabase"."erase_data_subject"(uuid) from public, anon;
grant execute on function "better_supabase"."erase_data_subject"(uuid) to authenticated, service_role;



-- The tables a restore may write, from the same list an export reads. Each
-- entry: name, tenantColumn, columns (writable and not omitted from exports),
-- keyColumns (the primary key without the tenant column) and references (the
-- listed tables its foreign keys point at).
create or replace function "better_supabase"."data_restore_tables"()
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  return (
  with listed as (
    select t.name, t.tbl, t.col, t.omit, to_regclass(t.tbl) as oid
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = 'organization' and t.exported and to_regclass(t.tbl) is not null
      and t.name not in (
        select b.value ->> 'name'
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') b
        where b.value ->> 'restore' = 'false'
      )
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', l.name,
    'tenantColumn', l.col,
    'columns', (
      select coalesce(jsonb_agg(a.attname order by a.attnum), '[]'::jsonb)
      from pg_catalog.pg_attribute a
      where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped
        and a.attgenerated = '' and a.attidentity <> 'a'
        and a.attname <> all (coalesce(l.omit, '{}'))
    ),
    'keyColumns', (
      select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
      join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
      where c.conrelid = l.oid and c.contype = 'p' and a.attname <> l.col
    ),
    'references', (
      select coalesce(jsonb_agg(distinct o.name), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      join listed o on o.oid = c.confrelid
      where c.conrelid = l.oid and c.contype = 'f' and c.confrelid <> c.conrelid
    )
  ) order by l.name), '[]'::jsonb)
  from listed l
  );
end
$$;
revoke execute on function "better_supabase"."data_restore_tables"() from public, anon, authenticated;
grant execute on function "better_supabase"."data_restore_tables"() to service_role;

-- The write function of the data_lifecycle_row import target: item.data is
-- { table, row }. The row goes into the importing organization (its tenant
-- column is replaced) and updates the row with the same primary key, unless
-- that row belongs to another organization.
create or replace function "better_supabase"."restore_data_row"(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text := item #>> '{data,table}';
  v_row jsonb := item #> '{data,row}';
  v_tenant text := item ->> 'tenant';
  v_table jsonb;
  v_tbl text;
  v_tenant_col text;
  v_columns text[];
  v_keys text[];
  v_given text[];
  v_cols text[];
  v_pk text[];
  v_sets text[];
  v_sql text;
  v_count bigint;
  v_creator uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role restores data' using errcode = '42501', hint = 'DATA_RESTORE_FORBIDDEN';
  end if;
  if v_name is null or jsonb_typeof(v_row) is distinct from 'object' then
    raise exception 'an item needs data.table and a data.row object' using errcode = '22023', hint = 'DATA_RESTORE_ROW_INVALID';
  end if;
  select x.value into v_table
  from jsonb_array_elements("better_supabase"."data_restore_tables"()) x
  where x.value ->> 'name' = v_name;
  if v_table is null then
    raise exception 'The restore has no table %', v_name using errcode = '22023', hint = 'DATA_RESTORE_TABLE';
  end if;
  select t.tbl into v_tbl from "better_supabase"."data_lifecycle_tables"() t
  where t.subject = 'organization' and t.name = v_name and t.exported;
  v_tenant_col := v_table ->> 'tenantColumn';
  select coalesce(array_agg(c.value), '{}') into v_columns from jsonb_array_elements_text(v_table -> 'columns') c;
  select coalesce(array_agg(c.value), '{}') into v_keys from jsonb_array_elements_text(v_table -> 'keyColumns') c;
  select coalesce(array_agg(k.key), '{}') into v_given from jsonb_object_keys(v_row) k(key);
  if exists (select 1 from unnest(v_given) g where g <> all (v_columns)) then
    raise exception 'The table % has no column %', v_name, (select g from unnest(v_given) g where g <> all (v_columns) limit 1) using errcode = '22023', hint = 'DATA_RESTORE_COLUMN';
  end if;

  select array_agg(distinct c) into v_cols from unnest(v_given || array[v_tenant_col]) c;
  v_row := v_row || pg_catalog.jsonb_build_object(v_tenant_col, v_tenant);
  v_pk := v_keys || case when v_tenant_col = any (
    select a.attname from pg_catalog.pg_constraint c
    cross join lateral unnest(c.conkey) k(attnum)
    join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
    where c.conrelid = to_regclass(v_tbl) and c.contype = 'p'
  ) then array[v_tenant_col] else '{}'::text[] end;

  v_sql := pg_catalog.format(
    'insert into %s as t (%s) select %s from jsonb_populate_record(null::%s, $1) r',
    v_tbl,
    (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_cols) c),
    (select string_agg(pg_catalog.format('r.%I', c), ', ') from unnest(v_cols) c),
    v_tbl
  );
  if cardinality(v_pk) > 0 then
    select array_agg(pg_catalog.format('%I = excluded.%I', c, c)) into v_sets
    from unnest(v_cols) c where c <> all (v_pk);
    v_sql := v_sql || pg_catalog.format(
      ' on conflict ' || '(%s) do update set %s where t.%I::text = excluded.%I::text',
      (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_pk) c),
      coalesce(array_to_string(v_sets, ', '), pg_catalog.format('%I = excluded.%I', v_pk[1], v_pk[1])),
      v_tenant_col, v_tenant_col
    );
  end if;
  execute v_sql using v_row;
  get diagnostics v_count = row_count;
  if v_count = 0 then
    raise exception 'The row of % belongs to another organization', v_name using errcode = '23505', hint = 'DATA_RESTORE_ROW_CONFLICT';
  end if;
  return pg_catalog.jsonb_build_object('subjectId', item ->> 'key', 'subjectType', 'data_lifecycle_row');
end;
$$;
revoke execute on function "better_supabase"."restore_data_row"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."restore_data_row"(uuid, jsonb, text) to service_role;



-- Every installed block's manifest (block_manifest_<block>), the blocks others
-- reference first. A block adds or drops its own function, so this one never
-- changes with the installed blocks.
create or replace function better_supabase.block_manifests()
returns table (block text, manifest jsonb)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_fn record;
  v_manifest jsonb;
  v_manifests jsonb[] := '{}';
begin
  for v_fn in
    select p.proname as name, p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure('better_supabase.block_manifests()')) as own
    from pg_catalog.pg_proc p
    where p.pronamespace = 'better_supabase'::regnamespace
      and p.proname like 'block\_manifest\_%'
      and p.pronargs = 0
  loop
    -- Leaving one out would leave its tables out of an export or the purge.
    if not v_fn.own then
      raise exception 'better_supabase.% has another owner than block_manifests', v_fn.name
        using errcode = '42501', hint = 'LIFECYCLE_MANIFEST_OWNER';
    end if;
    execute pg_catalog.format('select better_supabase.%I()', v_fn.name) into v_manifest;
    -- An array grows in place; one jsonb document is copied on every append.
    v_manifests := v_manifests || v_manifest;
  end loop;
  return query
    select s.value ->> 'block', s.value
    from unnest(v_manifests) as s(value)
    order by (s.value ->> 'level')::integer, s.value ->> 'block';
end;
$$;
revoke execute on function better_supabase.block_manifests() from public, anon, authenticated;
grant execute on function better_supabase.block_manifests() to service_role;

-- What an export reads and the purge clears: subject, display name,
-- quoted table, column and whether the purge deletes it.

create or replace function "better_supabase"."data_lifecycle_tables"()
returns table (subject text, name text, tbl text, col text, purge boolean, omit text[], exported boolean)
language sql
stable
set search_path = ''
as $$
  select m.* from (
    select k.subject, t.value ->> 'name', t.value ->> 'table', t.value ->> k.key,
      coalesce((t.value ->> 'purge')::boolean, true),
      array(select jsonb_array_elements_text(t.value -> 'omit')),
      coalesce((t.value ->> 'export')::boolean, true)
    from (values (1, 'user', 'user'), (2, 'organization', 'tenant')) as k(n, subject, key)
    cross join better_supabase.block_manifests() with ordinality as s(block, manifest, n)
    cross join lateral jsonb_array_elements(s.manifest -> 'tables') with ordinality as t(value, n)
    where t.value ? k.key
    order by k.n, s.n, t.n
  ) as m(subject, name, tbl, col, purge, omit, exported)
$$;

-- The credential_ref columns of module tables: display name, quoted table,
-- column and the user column a ref is revoked for (null for the app).

create or replace function "better_supabase"."data_lifecycle_credentials"()
returns table (name text, tbl text, col text, user_col text)
language sql
stable
set search_path = ''
as $$
  select t.value ->> 'name', t.value ->> 'table', c.value ->> 'column', c.value ->> 'user'
  from better_supabase.block_manifests() s,
    jsonb_array_elements(s.manifest -> 'tables') t,
    jsonb_array_elements(t.value -> 'credentials') c
$$;

-- The credential_refs in the rows a due purge deletes (service role), for
-- the purger to revoke through its CredentialProvider first. in_tenant is
-- false for a ref that doesn't carry the organization; those stay unrevoked.
create or replace function "better_supabase"."organization_credential_refs"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_entry record;
  v_type text;
  v_refs jsonb;
  v_all jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."organization_deletions" x
    where x."tenant_id" = organization_credential_refs.tenant and x."cancelled_at" is null
      and x."purged_at" is null and x."purge_at" <= now()
  ) then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = organization_credential_refs.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  for v_entry in
    select c.name, c.tbl, c.col, c.user_col, t.col as tenant_col
    from "better_supabase"."data_lifecycle_credentials"() c
    join "better_supabase"."data_lifecycle_tables"() t on t.subject = 'organization' and t.name = c.name and t.purge
    -- A text column (payment_accounts) holds the name of a credential, not a ref.
    join pg_catalog.pg_attribute r on r.attrelid = to_regclass(c.tbl) and r.attname = c.col
      and r.atttypid = 'pg_catalog.jsonb'::regtype and not r.attisdropped
    order by c.name, c.col
  loop
    select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
    from pg_catalog.pg_attribute a
    where a.attrelid = to_regclass(v_entry.tbl) and a.attname = v_entry.tenant_col and not a.attisdropped;
    execute format(
      'select coalesce(jsonb_agg(jsonb_build_object(''table'', $2, ''column'', $3, ''ref'', r.ref, ''user_id'', r.user_id, ''in_tenant'', not (jsonb_typeof(r.ref -> ''tenant'') is distinct from ''string'' or (r.ref ->> ''tenant'') is distinct from ($1)::text))), ''[]''::jsonb)
       from (select t.%I as ref, %s as user_id from %s t where t.%I = $1::%s) r
       where jsonb_typeof(r.ref) = ''object''',
      v_entry.col,
      case when v_entry.user_col is null then 'null::text' else format('t.%I::text', v_entry.user_col) end,
      v_entry.tbl, v_entry.tenant_col, v_type
    ) into v_refs
    using organization_credential_refs.tenant::text, v_entry.name, v_entry.col;
    v_all := v_all || v_refs;
  end loop;
  return v_all;
end;
$$;
revoke execute on function "better_supabase"."data_lifecycle_credentials"() from public, anon, authenticated;
revoke execute on function "better_supabase"."organization_credential_refs"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_lifecycle_credentials"() to service_role;
grant execute on function "better_supabase"."organization_credential_refs"(uuid) to service_role;

create or replace function "better_supabase"."data_export_object_allowed"(path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  -- Files sit under <export id>/, so the primary key finds the one export.
  select exists (
    select 1 from "better_supabase"."data_exports" x
    where x."id" = case when split_part(path, '/', 1) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then split_part(path, '/', 1)::uuid end
      and x."bucket" = 'data-exports'
      and x."status" = 'ready'
      and (x."expires_at" is null or x."expires_at" > now())
      and path = any (x."files")
      and (x."requested_by" = auth.uid() or (x."tenant_id" is not null and coalesce(better_supabase.can('tenant', x."tenant_id", 'data_lifecycle.export'), false)))
  )
$$;
revoke execute on function "better_supabase"."data_export_object_allowed"(text) from public, anon;
grant execute on function "better_supabase"."data_export_object_allowed"(text) to authenticated, service_role;

create policy bsb_data_exports_select on storage.objects
  for select to authenticated
  using (bucket_id = 'data-exports' and "better_supabase"."data_export_object_allowed"(name));

-- The caller's own data (subject 'user') or a tenant's (needs the export
-- permission). An open export for the same subject is returned instead
-- of a second one.
create or replace function "better_supabase"."request_data_export"(subject text default 'user', tenant uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_data_export.subject = 'organization' then
    if request_data_export.tenant is null or not coalesce(better_supabase.can('tenant', request_data_export.tenant, 'data_lifecycle.export'), false) then
      raise exception 'You may not export this organization''s data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
    end if;
    select * into v_row from "better_supabase"."data_exports" x where x."tenant_id" = request_data_export.tenant and x."subject" = 'organization' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "better_supabase"."data_exports" ("subject", "tenant_id") values ('organization', request_data_export.tenant) returning * into v_row;
      null;
    end if;
  elsif request_data_export.subject = 'user' then
    select * into v_row from "better_supabase"."data_exports" x where x."user_id" = auth.uid() and x."subject" = 'user' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "better_supabase"."data_exports" ("subject", "user_id") values ('user', auth.uid()) returning * into v_row;
      null;
    end if;
  else
    raise exception 'subject must be user or organization' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  end if;
  return jsonb_build_object('id', v_row."id", 'subject', v_row."subject", 'user_id', v_row."user_id", 'tenant_id', v_row."tenant_id", 'status', v_row."status", 'bucket', v_row."bucket", 'files', v_row."files", 'error', v_row."error", 'requested_by', v_row."requested_by", 'requested_at', v_row."requested_at", 'completed_at', v_row."completed_at", 'expires_at', v_row."expires_at", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'format', v_row."format");
end;
$$;

-- A record export's rows, from request_subject_export until the export job
-- writes them: parts maps each file name to its rows.
-- better_supabase.data_export_contents is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."data_export_contents" add column if not exists "export_id" uuid references "better_supabase"."data_exports" ("id") on delete cascade;
alter table "better_supabase"."data_export_contents" add column if not exists "parts" jsonb not null default '{}'::jsonb;
create index if not exists "data_export_contents_export_id_idx" on "better_supabase"."data_export_contents" ("export_id");
alter table "better_supabase"."data_export_contents" enable row level security;
grant all on "better_supabase"."data_export_contents" to service_role;

-- One record's data (subject 'record'): its own row, decrypted through its
-- table's reveal function as the caller, and every installed module's rows
-- attached to it. A record type with an export action needs it; any other
-- needs the export permission in the record's tenant or the record's manage
-- action, and the record's read action when the type has one. Columns the
-- exports leave out and credential columns stay out of the record's row. An
-- open export of the record by the caller is returned instead of a second one.
create or replace function "better_supabase"."request_subject_export"(subject_type text, subject_id text, format text default 'ndjson')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
  v_tenant uuid;
  v_record jsonb;
  v_name text;
  v_reveal text;
  v_reveal_schema text;
  v_proc text;
  v_arg text;
  v_sealed text[];
  v_plain jsonb;
  v_entry record;
  v_rows jsonb;
  v_parts jsonb := '{}'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_subject_export.format is null or request_subject_export.format not in ('ndjson', 'csv') then
    raise exception 'format must be ndjson or csv' using errcode = '22023', hint = 'DATA_EXPORT_FORMAT';
  end if;
  raise exception 'No record type can be exported' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  if v_record is null or not ((v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'data_lifecycle.export'), false))) then
    raise exception 'You may not export this record' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x
  where x."subject" = 'record' and x."subject_type" = request_subject_export.subject_type
    and x."subject_id" = request_subject_export.subject_id and x."requested_by" = auth.uid()
    and x."status" in ('pending', 'running');
  if v_row."id" is not null then
    return jsonb_build_object('id', v_row."id", 'subject', v_row."subject", 'user_id', v_row."user_id", 'tenant_id', v_row."tenant_id", 'status', v_row."status", 'bucket', v_row."bucket", 'files', v_row."files", 'error', v_row."error", 'requested_by', v_row."requested_by", 'requested_at', v_row."requested_at", 'completed_at', v_row."completed_at", 'expires_at', v_row."expires_at", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'format', v_row."format");
  end if;
  -- Only the owner's reveal function, so one another role created never runs
  -- with this function's rights.
  select pg_catalog.format('%I.%I', n.nspname, p.proname), pg_catalog.format_type(p.proargtypes[0], null),
    array(select a.name from unnest(p.proargnames, p.proargmodes::text[]) with ordinality a(name, mode, n)
      where a.mode = 't' order by a.n offset 1)
  into v_proc, v_arg, v_sealed
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = v_reveal_schema and p.proname = v_reveal and p.pronargs = 1
    and p.proowner = (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user)
  limit 1;
  -- The stored ciphertext never leaves: a caller the reveal returns no row
  -- for gets the record without its encrypted columns.
  if v_proc is not null then
    execute format('select to_jsonb(r.*) from %s(array[$1]::%s) r', v_proc, v_arg) into v_plain
    using request_subject_export.subject_id;
    v_record := (v_record - coalesce(v_sealed, '{}'::text[])) || coalesce(v_plain, '{}'::jsonb);
  end if;
  v_record := v_record
    - array(select o from "better_supabase"."data_lifecycle_tables"() t, unnest(t.omit) o where t.name = v_name)
    - array(select jsonb_array_elements_text(t.value -> 'omit')
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
        where t.value ->> 'name' = v_name)
    - array(select k from jsonb_object_keys(v_record) k where k ~* 'token|secret|_hash|password|api_key|license_key');
  v_parts := jsonb_build_object(v_name, jsonb_build_array(v_record));
  for v_entry in
    select t.value ->> 'name' as name, t.value ->> 'table' as tbl, t.value -> 'record' as rec,
      array(select jsonb_array_elements_text(t.value -> 'omit')) as omit
    from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
    where t.value ? 'record' and to_regclass(t.value ->> 'table') is not null
  loop
    execute pg_catalog.format(
      'select coalesce(jsonb_agg((to_jsonb(t.*) - $1) order by t.ctid), ''[]''::jsonb) from %s t where t.%I::text = $2 and t.%I::text = $3%s',
      v_entry.tbl, v_entry.rec ->> 'type', v_entry.rec ->> 'id',
      case when v_entry.rec ? 'tenant' then pg_catalog.format(' and ($4 is null or t.%I::text = $4)', v_entry.rec ->> 'tenant') else '' end
    ) into v_rows
    using v_entry.omit, request_subject_export.subject_type, request_subject_export.subject_id, v_tenant::text;
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object(v_entry.name, v_rows);
    end if;
  end loop;
  insert into "better_supabase"."data_exports" ("subject", "tenant_id", "subject_type", "subject_id", "format")
  values ('record', v_tenant, request_subject_export.subject_type, request_subject_export.subject_id, request_subject_export.format)
  returning * into v_row;
  insert into "better_supabase"."data_export_contents" ("export_id", "parts") values (v_row."id", v_parts);
  null;
  return jsonb_build_object('id', v_row."id", 'subject', v_row."subject", 'user_id', v_row."user_id", 'tenant_id', v_row."tenant_id", 'status', v_row."status", 'bucket', v_row."bucket", 'files', v_row."files", 'error', v_row."error", 'requested_by', v_row."requested_by", 'requested_at', v_row."requested_at", 'completed_at', v_row."completed_at", 'expires_at', v_row."expires_at", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'format', v_row."format");
end;
$$;
revoke execute on function "better_supabase"."request_subject_export"(text, text, text) from public, anon;
grant execute on function "better_supabase"."request_subject_export"(text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_data_exports"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'subject', x."subject", 'user_id', x."user_id", 'tenant_id', x."tenant_id", 'status', x."status", 'bucket', x."bucket", 'files', x."files", 'error', x."error", 'requested_by', x."requested_by", 'requested_at', x."requested_at", 'completed_at', x."completed_at", 'expires_at', x."expires_at", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'format', x."format") order by x."requested_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."data_exports" x
  where case when list_data_exports.tenant is null
    then (x."subject" = 'user' and x."user_id" = auth.uid()) or (x."subject" = 'record' and x."tenant_id" is null and x."requested_by" = auth.uid())
    else x."tenant_id" = list_data_exports.tenant
  end
$$;

create or replace function "better_supabase"."get_data_export"(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'subject', x."subject", 'user_id', x."user_id", 'tenant_id', x."tenant_id", 'status', x."status", 'bucket', x."bucket", 'files', x."files", 'error', x."error", 'requested_by', x."requested_by", 'requested_at', x."requested_at", 'completed_at', x."completed_at", 'expires_at', x."expires_at", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'format', x."format") from "better_supabase"."data_exports" x where x."id" = get_data_export.id
$$;

-- Starts a pending (or failed) export and returns it with the tables to
-- read (service role).
create or replace function "better_supabase"."claim_data_export"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'running', "error" = null
  where x."id" = claim_data_export.id and x."status" in ('pending', 'failed')
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'subject', v_row."subject", 'user_id', v_row."user_id", 'tenant_id', v_row."tenant_id", 'status', v_row."status", 'bucket', v_row."bucket", 'files', v_row."files", 'error', v_row."error", 'requested_by', v_row."requested_by", 'requested_at', v_row."requested_at", 'completed_at', v_row."completed_at", 'expires_at', v_row."expires_at", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'format', v_row."format") || jsonb_build_object('tables', case when v_row."subject"::text = 'record' then (select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb)
      from "better_supabase"."data_export_contents" c, jsonb_object_keys(c."parts") k(key)
      where c."export_id" = v_row."id") else (
    select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb)
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = v_row."subject"::text and t.exported and to_regclass(t.tbl) is not null
  ) end);
end;
$$;

-- A page of the subject's rows in one table, after the ctid `after`
-- (service role): { rows, after }, with after null on the last page.
create or replace function "better_supabase"."data_export_rows"(id uuid, table_name text, after text default null, page_size integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
  v_table record;
  v_type text;
  v_rows jsonb;
  v_after text;
  v_offset integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_rows.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  if v_row."subject"::text = 'record' then
    select c."parts" -> data_export_rows.table_name into v_rows
    from "better_supabase"."data_export_contents" c where c."export_id" = v_row."id";
    if v_rows is null or jsonb_typeof(v_rows) <> 'array' then
      raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
    end if;
    v_offset := coalesce(nullif(data_export_rows.after, '')::integer, 0);
    return jsonb_build_object(
      'rows', (select coalesce(jsonb_agg(r.value order by r.n), '[]'::jsonb)
        from jsonb_array_elements(v_rows) with ordinality r(value, n)
        where r.n > v_offset and r.n <= v_offset + greatest(1, least(data_export_rows.page_size, 10000))),
      'after', case when v_offset + greatest(1, least(data_export_rows.page_size, 10000)) < jsonb_array_length(v_rows) then (v_offset + greatest(1, least(data_export_rows.page_size, 10000)))::text end
    );
  end if;
  select * into v_table from "better_supabase"."data_lifecycle_tables"() t
  where t.subject = v_row."subject"::text and t.name = data_export_rows.table_name and t.exported;
  if v_table.tbl is null or to_regclass(v_table.tbl) is null then
    raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
  end if;
  select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
  from pg_catalog.pg_attribute a
  where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
  execute format(
    'select coalesce(jsonb_agg((to_jsonb(p.*) - ''_ctid'') - $4::text[] order by p._ctid), ''[]''::jsonb), max(p._ctid)::text, count(*)
     from (select t.ctid as _ctid, t.* from %s t where t.%I = $1::%s and ($2::tid is null or t.ctid > $2::tid) order by t.ctid limit $3) p',
    v_table.tbl, v_table.col, v_type
  ) into v_rows, v_after
  using case when v_row."subject" = 'user' then v_row."user_id"::text else v_row."tenant_id"::text end,
    data_export_rows.after, greatest(1, least(data_export_rows.page_size, 10000)), coalesce(v_table.omit, '{}');
  return jsonb_build_object(
    'rows', v_rows,
    'after', case when jsonb_array_length(v_rows) < greatest(1, least(data_export_rows.page_size, 10000)) then null else v_after end
  );
end;
$$;


-- The columns of a running export's tables (service role). Each entry: name,
-- columns (name, type, nullable and the labels of an enum, without the omitted
-- ones), keyColumns (the primary key) and references (its foreign keys to other
-- exported tables). A record export has no tables of its own, so its list is
-- empty.
create or replace function "better_supabase"."data_export_columns"(id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_columns.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  return (
    with listed as (
      select t.name, coalesce(t.omit, '{}') as omit, to_regclass(t.tbl) as oid
      from "better_supabase"."data_lifecycle_tables"() t
      where t.subject = v_row."subject"::text and t.exported and to_regclass(t.tbl) is not null
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'name', l.name,
      'columns', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'name', a.attname,
          'type', pg_catalog.format_type(b.oid, null),
          'nullable', not (a.attnotnull or t.typnotnull),
          'values', (
            select jsonb_agg(v.enumlabel order by v.enumsortorder)
            from pg_catalog.pg_enum v where v.enumtypid in (b.oid, b.typelem)
          )
        ) order by a.attnum), '[]'::jsonb)
        from pg_catalog.pg_attribute a
        join pg_catalog.pg_type t on t.oid = a.atttypid
        join pg_catalog.pg_type b on b.oid = case when t.typtype = 'd' then t.typbasetype else t.oid end
        where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped and a.attname <> all (l.omit)
      ),
      'keyColumns', (
        select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
        join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
        where c.conrelid = l.oid and c.contype = 'p'
      ),
      'references', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'table', o.name,
          'columns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.conkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
          ),
          'targetColumns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.confkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.confrelid and a.attnum = k.attnum
          )
        ) order by c.conname), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        join listed o on o.oid = c.confrelid
        where c.conrelid = l.oid and c.contype = 'f' and c.conparentid = 0
      )
    ) order by l.name), '[]'::jsonb)
    from listed l
  );
end;
$$;
revoke execute on function "better_supabase"."data_export_columns"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_export_columns"(uuid) to service_role;

create or replace function "better_supabase"."complete_data_export"(id uuid, files text[])
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'ready', "files" = complete_data_export.files,
    "completed_at" = now(), "expires_at" = now() + '7 days'::interval
  where x."id" = complete_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  delete from "better_supabase"."data_export_contents" c where c."export_id" = v_row."id";
  null;
  return jsonb_build_object('id', v_row."id", 'subject', v_row."subject", 'user_id', v_row."user_id", 'tenant_id', v_row."tenant_id", 'status', v_row."status", 'bucket', v_row."bucket", 'files', v_row."files", 'error', v_row."error", 'requested_by', v_row."requested_by", 'requested_at', v_row."requested_at", 'completed_at', v_row."completed_at", 'expires_at', v_row."expires_at", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'format', v_row."format");
end;
$$;

create or replace function "better_supabase"."fail_data_export"(id uuid, error text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'failed', "error" = fail_data_export.error, "completed_at" = now()
  where x."id" = fail_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  null;
  return jsonb_build_object('id', v_row."id", 'subject', v_row."subject", 'user_id', v_row."user_id", 'tenant_id', v_row."tenant_id", 'status', v_row."status", 'bucket', v_row."bucket", 'files', v_row."files", 'error', v_row."error", 'requested_by', v_row."requested_by", 'requested_at', v_row."requested_at", 'completed_at', v_row."completed_at", 'expires_at', v_row."expires_at", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'format', v_row."format");
end;
$$;

-- Schedules the purge after the grace period and disables the tenant.
-- Needs the delete permission; requesting again moves the purge date.
create or replace function "better_supabase"."request_organization_deletion"(tenant uuid, grace interval default '30 days'::interval)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
  v_disabled boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', request_organization_deletion.tenant, 'organization.delete'), false) then
    raise exception 'You may not delete this organization' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if request_organization_deletion.grace < interval '0' then
    raise exception 'grace must not be negative' using errcode = '22023', hint = 'ORGANIZATION_DELETION_GRACE';
  end if;
  if exists (select 1 from "better_supabase"."organization_deletions" x where x."tenant_id" = request_organization_deletion.tenant and x."purged_at" is not null) then
    raise exception 'The organization was already purged' using errcode = 'P0002', hint = 'ORGANIZATION_PURGED';
  end if;
  v_disabled := false;
  insert into "better_supabase"."organization_deletions" as x ("tenant_id", "requested_by", "purge_at", "previously_disabled")
  values (request_organization_deletion.tenant, auth.uid(), now() + request_organization_deletion.grace, coalesce(v_disabled, false))
  on conflict ("tenant_id") do update set
    "requested_by" = excluded."requested_by",
    "requested_at" = now(),
    "purge_at" = excluded."purge_at",
    "previously_disabled" = case when x."cancelled_at" is null then x."previously_disabled" else excluded."previously_disabled" end,
    "cancelled_at" = null
  returning * into v_row;
  null;
  return jsonb_build_object('tenant_id', v_row."tenant_id", 'requested_by', v_row."requested_by", 'requested_at', v_row."requested_at", 'purge_at', v_row."purge_at", 'cancelled_at', v_row."cancelled_at", 'purged_at', v_row."purged_at", 'previously_disabled', v_row."previously_disabled", 'disabled_at', v_row."disabled_at");
end;
$$;

-- The requester, a member holding the cancelDelete permission or the service
-- role cancels a pending purge. The tenant is disabled meanwhile, so this
-- asks member_can_while_deleting, which skips the disabled-tenant check.
create or replace function "better_supabase"."cancel_organization_deletion"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."tenant_id" = cancel_organization_deletion.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."requested_by" = auth.uid(), false) or coalesce(better_supabase.member_can_while_deleting(auth.uid(), cancel_organization_deletion.tenant, 'organization.delete'), false)) then
    raise exception 'You may not cancel this deletion' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  update "better_supabase"."organization_deletions" x set "cancelled_at" = now()
  where x."tenant_id" = v_row."tenant_id"
  returning * into v_row;
  
  null;
  return jsonb_build_object('tenant_id', v_row."tenant_id", 'requested_by', v_row."requested_by", 'requested_at', v_row."requested_at", 'purge_at', v_row."purge_at", 'cancelled_at', v_row."cancelled_at", 'purged_at', v_row."purged_at", 'previously_disabled', v_row."previously_disabled", 'disabled_at', v_row."disabled_at");
end;
$$;

-- The pending deletion, for the organization's members.
create or replace function "better_supabase"."organization_deletion"(tenant uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('tenant_id', x."tenant_id", 'requested_by', x."requested_by", 'requested_at', x."requested_at", 'purge_at', x."purge_at", 'cancelled_at', x."cancelled_at", 'purged_at', x."purged_at", 'previously_disabled', x."previously_disabled", 'disabled_at', x."disabled_at") from "better_supabase"."organization_deletions" x
  where x."tenant_id" = organization_deletion.tenant
    and x."cancelled_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or exists (select 1 from "better_supabase"."memberships" mm where mm."organization_id" = organization_deletion.tenant and mm."user_id" = auth.uid()))
$$;

-- The pending deletions of several organizations in one call, for their
-- members. A list page reads every organization the caller belongs to without
-- one round trip per organization. At most 1000 organizations per call. It runs
-- as the caller and asks organization_deletion for each one, which keeps that
-- function's membership check.
create or replace function "better_supabase"."organization_deletions_of"(tenants uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.deletion), '[]'::jsonb)
  from unnest(organization_deletions_of.tenants[1:1000]) as t(tenant)
  cross join lateral (select "better_supabase"."organization_deletion"(t.tenant) as deletion) x
  where x.deletion is not null
$$;

create or replace function "better_supabase"."due_organization_deletions"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('tenant_id', x."tenant_id", 'requested_by', x."requested_by", 'requested_at', x."requested_at", 'purge_at', x."purge_at", 'cancelled_at', x."cancelled_at", 'purged_at', x."purged_at", 'previously_disabled', x."previously_disabled", 'disabled_at', x."disabled_at") order by x."purge_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."organization_deletions" y
    where y."purge_at" <= now() and y."cancelled_at" is null and y."purged_at" is null
    order by y."purge_at"
    limit greatest(1, least(due_organization_deletions.max_rows, 1000))
  ) x
$$;

-- Deletes a due organization's rows (service role): the app's
-- on_organization_purge(tenant) hook first, then each purged table, then
-- the organization. Returns { organizationId, deleted: { table: rows } }.
create or replace function "better_supabase"."purge_organization"(tenant uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
  v_table record;
  v_type text;
  v_count bigint;
  v_deleted jsonb := '{}'::jsonb;
  v_pending text[];
  v_tables jsonb;
  v_left text[];
  v_name text;
  v_pass integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."tenant_id" = purge_organization.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."tenant_id" is null or v_row."purge_at" > now() then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."tenant_id" is null or x."tenant_id" = purge_organization.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  -- Held fiscal rows move to the archive before anything is deleted.
  perform "better_supabase"."archive_fiscal_rows"(purge_organization.tenant::text);
  declare
    v_hook regprocedure := to_regprocedure('"public"."on_organization_purge"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using purge_organization.tenant;
    end if;
  end;
  -- Tables go in reverse order; a table whose rows another table still
  -- references (a restricting foreign key) waits for a later pass.
  select coalesce(array_agg(t.name order by t.n desc), '{}'),
    coalesce(jsonb_object_agg(t.name, jsonb_build_object('tbl', t.tbl, 'col', t.col) order by t.n desc), '{}'::jsonb)
  into v_pending, v_tables
  from "better_supabase"."data_lifecycle_tables"() with ordinality as t(subject, name, tbl, col, purge, omit, exported, n)
  where t.subject = 'organization' and t.purge and to_regclass(t.tbl) is not null
      and to_regclass(t.tbl) <> to_regclass('"better_supabase"."organization_deletions"');
  perform set_config('better_supabase.purge_tenant', purge_organization.tenant::text, true);
  for v_pass in 1..10 loop
    exit when cardinality(v_pending) = 0;
    v_left := '{}';
    foreach v_name in array v_pending loop
      select x.tbl, x.col into v_table from jsonb_to_record(v_tables -> v_name) as x(tbl text, col text);
      select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
      begin
        execute format('delete from %s t where t.%I = $1::%s', v_table.tbl, v_table.col, v_type)
          using purge_organization.tenant::text;
        get diagnostics v_count = row_count;
        v_deleted := v_deleted || jsonb_build_object(v_name, coalesce((v_deleted ->> v_name)::bigint, 0) + v_count);
      exception when foreign_key_violation or restrict_violation or check_violation then
        -- Another table's rows still point here (or a set null action breaks
        -- a check on them): try again after the other tables.
        v_left := v_left || v_name;
      end;
    end loop;
    if v_left = v_pending then
      raise exception 'Rows in % still have references the purge does not delete', array_to_string(v_left, ', ')
        using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
    end if;
    v_pending := v_left;
  end loop;
  perform set_config('better_supabase.purge_tenant', '', true);
  update "better_supabase"."organization_deletions" x set "purged_at" = now() where x."tenant_id" = v_row."tenant_id" returning * into v_row;
  
  null;
  return jsonb_build_object('organizationId', v_row."tenant_id"::text, 'deleted', v_deleted);
end;
$$;

-- Exports past expires_at, oldest first, with their files, for the purger to
-- remove from Storage before forget_data_exports drops the rows.
create or replace function "better_supabase"."expired_data_exports"(max_rows integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'bucket', x."bucket", 'files', to_jsonb(x."files")) order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."data_exports" y
    where y."expires_at" < now()
    order by y."expires_at"
    limit greatest(1, least(coalesce(max_rows, 100), 1000))
  ) x
$$;

-- Deletes the export rows (their files are already gone); returns how many.
create or replace function "better_supabase"."forget_data_exports"(ids uuid[])
returns integer
language sql
security definer
set search_path = ''
as $$
  with removed as (
    delete from "better_supabase"."data_exports" x where x."id" = any (forget_data_exports.ids) and x."expires_at" < now() returning 1
  )
  select count(*)::integer from removed
$$;

revoke execute on function "better_supabase"."expired_data_exports"(integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."forget_data_exports"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."expired_data_exports"(integer) to service_role;

-- Anonymizes the rows blocks.data-lifecycle.options.anonymize names once
-- their time is up (service role): at most max_rows per rule, each row once,
-- marked with the time. Returns { table: rows }.
create or replace function "better_supabase"."anonymize_due"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role anonymizes rows' using errcode = '42501', hint = 'DATA_ANONYMIZE_FORBIDDEN';
  end if;
  return v_done;
end;
$$;
revoke execute on function "better_supabase"."anonymize_due"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."anonymize_due"(integer) to service_role;

grant execute on function "better_supabase"."forget_data_exports"(uuid[]) to service_role;
revoke execute on function "better_supabase"."data_lifecycle_tables"() from public, anon, authenticated;
revoke execute on function "better_supabase"."request_data_export"(text, uuid) from public, anon;
revoke execute on function "better_supabase"."list_data_exports"(uuid) from public, anon;
revoke execute on function "better_supabase"."get_data_export"(uuid) from public, anon;
revoke execute on function "better_supabase"."claim_data_export"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."data_export_rows"(uuid, text, text, integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."complete_data_export"(uuid, text[]) from public, anon, authenticated;
revoke execute on function "better_supabase"."fail_data_export"(uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."request_organization_deletion"(uuid, interval) from public, anon;
revoke execute on function "better_supabase"."cancel_organization_deletion"(uuid) from public, anon;
revoke execute on function "better_supabase"."organization_deletion"(uuid) from public, anon;
revoke execute on function "better_supabase"."organization_deletions_of"(uuid[]) from public, anon;
revoke execute on function "better_supabase"."due_organization_deletions"(integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."purge_organization"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_lifecycle_tables"() to service_role;
grant execute on function "better_supabase"."request_data_export"(text, uuid) to authenticated, service_role;
grant execute on function "better_supabase"."list_data_exports"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."get_data_export"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."claim_data_export"(uuid) to service_role;
grant execute on function "better_supabase"."data_export_rows"(uuid, text, text, integer) to service_role;
grant execute on function "better_supabase"."complete_data_export"(uuid, text[]) to service_role;
grant execute on function "better_supabase"."fail_data_export"(uuid, text) to service_role;
grant execute on function "better_supabase"."request_organization_deletion"(uuid, interval) to authenticated, service_role;
grant execute on function "better_supabase"."cancel_organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."organization_deletions_of"(uuid[]) to authenticated, service_role;
grant execute on function "better_supabase"."due_organization_deletions"(integer) to service_role;
grant execute on function "better_supabase"."purge_organization"(uuid) to service_role;

-- Evidence of retention bound to a record type: one row per record a rule of
-- blocks.data-lifecycle.options.recordRetention anonymized or deleted, with
-- the reference date, the period it kept the record for and what changed.
-- A record with a row here is never processed again for the same kind.
-- better_supabase.retention_log is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."retention_log" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."retention_log" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."retention_log" add column if not exists "kind" text constraint bsb_retention_log_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$');
alter table "better_supabase"."retention_log" add column if not exists "subject_type" text;
alter table "better_supabase"."retention_log" add column if not exists "subject_id" text;
alter table "better_supabase"."retention_log" add column if not exists "action" text constraint bsb_retention_log_action_check check ("action" in ('anonymized', 'deleted'));
alter table "better_supabase"."retention_log" add column if not exists "reference_at" timestamptz;
alter table "better_supabase"."retention_log" add column if not exists "keep" interval;
alter table "better_supabase"."retention_log" add column if not exists "details" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."retention_log" add column if not exists "applied_at" timestamptz not null default now();
create index if not exists "retention_log_id_idx" on "better_supabase"."retention_log" ("id");
create unique index if not exists retention_log_subject_idx on "better_supabase"."retention_log" ("tenant_id", "subject_type", "subject_id", "kind");
alter table "better_supabase"."retention_log" enable row level security;
grant all on "better_supabase"."retention_log" to service_role;

-- Applies blocks.data-lifecycle.options.recordRetention (service role): per
-- rule, at most batch records whose reference date is older than the tenant's
-- retention policy for the rule's kind (or the rule's keep). A legal hold on
-- the kind, the record type's held column and a restriction of processing keep
-- a record. Writes one retention_log row per record. Returns { applied: { type:
-- records }, skipped: { type: records a constraint stopped } }.
create or replace function "better_supabase"."apply_record_retention"(batch integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
  v_skipped jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role applies record retention' using errcode = '42501', hint = 'DATA_RETENTION_FORBIDDEN';
  end if;
  return jsonb_build_object('applied', v_done, 'skipped', v_skipped);
end;
$$;
revoke execute on function "better_supabase"."apply_record_retention"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."apply_record_retention"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."fiscal_archive" as restrictive
  for select to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."fiscal_archive" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."fiscal_archive" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."fiscal_archive" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "data_exports_tenant_idx" on "better_supabase"."data_exports" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."retention_policies"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."fiscal_retention_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What data-lifecycle declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_data_lifecycle"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"data-lifecycle","level":3,"operations":{"export":"data_lifecycle.export","delete":"organization.delete","cancelDelete":"organization.delete"},"tables":[
  {"name":"better_supabase.retention_policies","table":"\"better_supabase\".\"retention_policies\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.retention_log","table":"\"better_supabase\".\"retention_log\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.data_subject_requests","table":"\"better_supabase\".\"data_subject_requests\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_retention_settings","table":"\"better_supabase\".\"fiscal_retention_settings\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_retained","table":"\"better_supabase\".\"fiscal_retained\"","tenant":"tenant_id","export":false},
  {"name":"better_supabase.fiscal_archive","table":"\"better_supabase\".\"fiscal_archive\"","tenant":"tenant_id","purge":false,"export":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_data_lifecycle"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_data_lifecycle"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block-data data-lifecycle
-- @bsb-hash sha256:4be7b562b329fb1dcc8c097c69ed02653d72ed28de7977837395eae08871c466
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into storage.buckets (id, name, public)
values ('data-exports', 'data-exports', false)
on conflict (id) do nothing;

insert into better_supabase.blocks (name, version, mode)
values ('data-lifecycle', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block data-lifecycle@11 managed
-- @bsb-hash sha256:3c8223b10ecbeb7e11a4b61b9740522ac0d6b5d0302adce5445ecf49c233352c
-- Data exports per user or organization from every installed module's tables and the app's, written to a private bucket by the app's export job, and organization deletion with a grace period that disables the tenant before a purge job deletes its rows.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Exports of a user's or an organization's data, written by the app's
-- export job as one NDJSON file per table under {id}/ in the data-exports bucket.
create table "better_supabase"."data_exports" (
  "id" uuid primary key default gen_random_uuid(),
  "subject" text not null,
  "user_id" uuid references auth.users (id) on delete cascade,
  "org_id" uuid,
  "status" text not null default 'pending' constraint bsb_data_exports_status_check check ("status" in ('pending', 'running', 'ready', 'failed')),
  "bucket" text not null default 'data-exports',
  "files" text[] not null default '{}',
  "error" text,
  "requested_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "requested_at" timestamptz not null default now(),
  "completed_at" timestamptz,
  "expires_at" timestamptz
);
alter table "better_supabase"."data_exports" add column "subject_type" text;
alter table "better_supabase"."data_exports" add column "subject_id" text;
alter table "better_supabase"."data_exports" add column "format" text;
alter table "better_supabase"."data_exports" add constraint "bsb_data_exports_subject" check (case "subject"
  when 'user' then "user_id" is not null and "org_id" is null and "subject_type" is null and "subject_id" is null
  when 'organization' then "org_id" is not null and "user_id" is null and "subject_type" is null and "subject_id" is null
  when 'record' then "subject_type" is not null and "subject_id" is not null and "user_id" is null
  else false
end);
alter table "better_supabase"."data_exports" add constraint "bsb_data_exports_format" check ("format" is null or "format" in ('ndjson', 'csv'));
create unique index "data_exports_open_record_idx" on "better_supabase"."data_exports" ("subject_type", "subject_id", "requested_by") where "status" in ('pending', 'running') and "subject" = 'record';
create unique index data_exports_open_user_idx on "better_supabase"."data_exports" ("user_id") where "status" in ('pending', 'running') and "subject" = 'user';
create unique index data_exports_open_tenant_idx on "better_supabase"."data_exports" ("org_id") where "status" in ('pending', 'running') and "subject" = 'organization';
create index data_exports_requested_by_idx on "better_supabase"."data_exports" ("requested_by");
create index data_exports_user_idx on "better_supabase"."data_exports" ("user_id") where "user_id" is not null;
alter table "better_supabase"."data_exports" enable row level security;
revoke all on "better_supabase"."data_exports" from public, anon, authenticated;
grant select on "better_supabase"."data_exports" to authenticated;
grant all on "better_supabase"."data_exports" to service_role;
create policy bsb_data_exports_read on "better_supabase"."data_exports"
  for select to authenticated
  using ("requested_by" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('data_lifecycle.export'))));

-- Organizations waiting for their purge. Requesting disables the tenant
-- through the access contract; cancelling enables it again unless it was
-- disabled before.
create table "better_supabase"."organization_deletions" (
  "org_id" uuid primary key,
  "requested_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "requested_at" timestamptz not null default now(),
  "purge_at" timestamptz not null,
  "cancelled_at" timestamptz,
  "purged_at" timestamptz,
  "previously_disabled" boolean not null default false,
  "disabled_at" timestamptz
);
create index organization_deletions_due_idx on "better_supabase"."organization_deletions" ("purge_at") where "cancelled_at" is null and "purged_at" is null;
create index organization_deletions_requested_by_idx on "better_supabase"."organization_deletions" ("requested_by") where "requested_by" is not null;
alter table "better_supabase"."organization_deletions" enable row level security;
revoke all on "better_supabase"."organization_deletions" from public, anon, authenticated;
grant all on "better_supabase"."organization_deletions" to service_role;

-- How long each kind of record is kept: for one tenant, for the tenants
-- on a plan, or for every tenant (both null). A purge keeps a row while
-- retention_for says so, whatever its own older_than argument.
create table "better_supabase"."retention_policies" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid,
  "plan" text,
  "kind" text not null constraint bsb_retention_policies_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "keep" interval not null constraint bsb_retention_policies_keep_check check ("keep" > interval '0'),
  "updated_at" timestamptz not null default now(),
  constraint bsb_retention_policies_check check ("org_id" is null or "plan" is null),
  unique nulls not distinct ("kind", "org_id", "plan")
);
create index retention_policies_tenant_idx on "better_supabase"."retention_policies" ("org_id");
alter table "better_supabase"."retention_policies" enable row level security;
revoke all on "better_supabase"."retention_policies" from public, anon, authenticated;
grant all on "better_supabase"."retention_policies" to service_role;

-- Legal holds: while one is active (released_at null), no purge deletes
-- the records it covers. A null tenant holds every tenant, a null kind
-- every kind.
create table "better_supabase"."legal_holds" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid,
  "kind" text constraint bsb_legal_holds_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "reason" text not null constraint bsb_legal_holds_reason_check check (length("reason") >= 1 and length("reason") <= 1000),
  "placed_by" uuid references auth.users (id) on delete set null default auth.uid(),
  "placed_at" timestamptz not null default now(),
  "released_by" uuid references auth.users (id) on delete set null,
  "released_at" timestamptz
);
create index legal_holds_tenant_idx on "better_supabase"."legal_holds" ("org_id");
create index legal_holds_active_idx on "better_supabase"."legal_holds" ("org_id", "kind") where "released_at" is null;
create index legal_holds_placed_by_idx on "better_supabase"."legal_holds" ("placed_by") where "placed_by" is not null;
create index legal_holds_released_by_idx on "better_supabase"."legal_holds" ("released_by") where "released_by" is not null;
alter table "better_supabase"."legal_holds" enable row level security;
revoke all on "better_supabase"."legal_holds" from public, anon, authenticated;
grant all on "better_supabase"."legal_holds" to service_role;

-- The tenant's policy for a kind, else its plan's (the shortest when it has
-- several plans), else the policy for every tenant; null without one.
create or replace function "better_supabase"."retention_for"(kind text, tenant text default null)
returns interval
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_keep interval;
begin
  if retention_for.tenant is not null then
    select x."keep" into v_keep from "better_supabase"."retention_policies" x
    where x."kind" = retention_for.kind and x."org_id"::text = retention_for.tenant;
    if v_keep is not null then
      return v_keep;
    end if;
    
  end if;
  select x."keep" into v_keep from "better_supabase"."retention_policies" x
  where x."kind" = retention_for.kind and x."org_id" is null and x."plan" is null;
  return v_keep;
end;
$$;

-- The shortest time any policy keeps a kind, so a purge can bound its scan
-- on the timestamp index before it asks retention_for per row.
create or replace function "better_supabase"."retention_floor"(kind text)
returns interval
language sql
stable
security definer
set search_path = ''
as $$
  select min(x."keep") from "better_supabase"."retention_policies" x where x."kind" = retention_floor.kind
$$;

-- Whether an active hold covers the kind for the tenant. A null tenant (a
-- row that belongs to no tenant) is covered only by a hold on every tenant.
create or replace function "better_supabase"."is_held"(kind text, tenant text default null)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind" = is_held.kind)
      and (x."org_id" is null or x."org_id"::text = is_held.tenant)
  )
$$;

-- retention_for and is_held for a purge's where clause: answered once per
-- tenant and statement, kept in a transaction-local setting under the
-- statement's timestamp, so a purge of a million rows asks the policy tables once
-- per tenant instead of once per row. A later statement in the same transaction
-- reads the tables again.
create or replace function "better_supabase"."retention_for_memo"(kind text, tenant text default null)
returns interval
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'rf' || md5(statement_timestamp()::text || retention_for_memo.kind || coalesce(retention_for_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_keep interval;
begin
  if v_memo is not null then
    return nullif(v_memo, '-')::interval;
  end if;
  v_keep := "better_supabase"."retention_for"(retention_for_memo.kind, retention_for_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, coalesce(v_keep::text, '-'));
  return v_keep;
end;
$$;

create or replace function "better_supabase"."is_held_memo"(kind text, tenant text default null)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_key text := 'ih' || md5(statement_timestamp()::text || is_held_memo.kind || coalesce(is_held_memo.tenant, ''));
  v_memo text := better_supabase.memo_slot_get(v_key);
  v_held boolean;
begin
  if v_memo is not null then
    return v_memo = 't';
  end if;
  v_held := "better_supabase"."is_held"(is_held_memo.kind, is_held_memo.tenant);
  perform better_supabase.memo_slot_set(v_key, case when v_held then 't' else 'f' end);
  return v_held;
end;
$$;

-- Before when every tenant's rows of a kind may go, so a purge can drop a
-- whole partition: null while any hold covers the kind, else the longest
-- policy or the fallback, whichever keeps more.
create or replace function "better_supabase"."retention_cutoff"(kind text, fallback interval)
returns timestamptz
language sql
stable
security definer
set search_path = ''
as $$
  select case when exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."kind" is null or x."kind" = retention_cutoff.kind)
  ) then null else now() - greatest(
    fallback,
    (select max(x."keep") from "better_supabase"."retention_policies" x where x."kind" = retention_cutoff.kind)
  ) end
$$;

create or replace function "better_supabase"."set_retention_policy"(kind text, keep interval, tenant uuid default null, plan text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."retention_policies";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  insert into "better_supabase"."retention_policies" as x ("kind", "keep", "org_id", "plan")
  values (set_retention_policy.kind, set_retention_policy.keep, set_retention_policy.tenant, set_retention_policy.plan)
  on conflict ("kind", "org_id", "plan") do update set
    "keep" = excluded."keep",
    "updated_at" = now()
  returning * into v_row;
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."delete_retention_policy"(kind text, tenant uuid default null, plan text default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role removes retention policies' using errcode = '42501', hint = 'RETENTION_FORBIDDEN';
  end if;
  delete from "better_supabase"."retention_policies" x
  where x."kind" = delete_retention_policy.kind
    and x."org_id" is not distinct from delete_retention_policy.tenant
    and x."plan" is not distinct from delete_retention_policy.plan;
  return found;
end;
$$;

create or replace function "better_supabase"."list_retention_policies"(kind text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."kind", x."org_id" nulls first, x."plan" nulls first), '[]'::jsonb)
  from "better_supabase"."retention_policies" x
  where list_retention_policies.kind is null or x."kind" = list_retention_policies.kind
$$;

create or replace function "better_supabase"."place_legal_hold"(reason text, tenant uuid default null, kind text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role places legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  insert into "better_supabase"."legal_holds" ("reason", "org_id", "kind", "placed_by")
  values (place_legal_hold.reason, place_legal_hold.tenant, place_legal_hold.kind, auth.uid())
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Releasing keeps the row, so the holds stay on record.
create or replace function "better_supabase"."release_legal_hold"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."legal_holds";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role releases legal holds' using errcode = '42501', hint = 'LEGAL_HOLD_FORBIDDEN';
  end if;
  update "better_supabase"."legal_holds" x set "released_at" = now(), "released_by" = auth.uid()
  where x."id" = release_legal_hold.id and x."released_at" is null
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  null;
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."list_legal_holds"(include_released boolean default false)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."placed_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."legal_holds" x
  where list_legal_holds.include_released or x."released_at" is null
$$;

revoke execute on function "better_supabase"."retention_for"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_floor"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."is_held"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_for_memo"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."is_held_memo"(text, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."retention_cutoff"(text, interval) from public, anon, authenticated;
revoke execute on function "better_supabase"."set_retention_policy"(text, interval, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."delete_retention_policy"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_retention_policies"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."place_legal_hold"(text, uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."release_legal_hold"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_legal_holds"(boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."retention_for"(text, text) to service_role;
grant execute on function "better_supabase"."retention_floor"(text) to service_role;
grant execute on function "better_supabase"."is_held"(text, text) to service_role;
grant execute on function "better_supabase"."retention_for_memo"(text, text) to service_role;
grant execute on function "better_supabase"."is_held_memo"(text, text) to service_role;
grant execute on function "better_supabase"."retention_cutoff"(text, interval) to service_role;
grant execute on function "better_supabase"."set_retention_policy"(text, interval, uuid, text) to service_role;
grant execute on function "better_supabase"."delete_retention_policy"(text, uuid, text) to service_role;
grant execute on function "better_supabase"."list_retention_policies"(text) to service_role;
grant execute on function "better_supabase"."place_legal_hold"(text, uuid, text) to service_role;
grant execute on function "better_supabase"."release_legal_hold"(uuid) to service_role;
grant execute on function "better_supabase"."list_legal_holds"(boolean) to service_role;

-- Deletes the rows of the storage limitation kinds whose retention policy has
-- run out (service role): rejected and withdrawn job applications, mail opens
-- and clicks, call recordings and enrichment data, each only when its module is
-- installed. At most batch rows per kind and call. A legal hold on the kind or a
-- restriction of processing on the row's record keeps it. Returns { kind: rows,
-- objects: [{ bucket, path }] }, the Storage objects of deleted recordings for
-- the caller to remove.
create or replace function "better_supabase"."purge_expired_records"(batch integer default 1000)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_objects jsonb := '[]'::jsonb;
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges expired records' using errcode = '42501', hint = 'DATA_PURGE_FORBIDDEN';
  end if;
  return v_done || jsonb_build_object('objects', v_objects);
end;
$$;
revoke execute on function "better_supabase"."purge_expired_records"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."purge_expired_records"(integer) to service_role;

-- Fiscal retention: how long each organization keeps its invoices, entries
-- and payments, counted from the end of their fiscal year. extended is the
-- 10-year flag (real estate, OSS supplies); the default is 7 years.
create table "better_supabase"."fiscal_retention_settings" (
  "org_id" uuid primary key,
  "extended" boolean not null default false,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."fiscal_retention_settings" enable row level security;
revoke all on "better_supabase"."fiscal_retention_settings" from public, anon, authenticated;
grant all on "better_supabase"."fiscal_retention_settings" to service_role;

-- The date until which each held row must stay, by table and row key. An
-- authorization layer compares retain_until with the clock before it lets a
-- caller delete the row. stamp_fiscal_retention keeps it current and only ever
-- extends it.
create table "better_supabase"."fiscal_retained" (
  "org_id" uuid not null,
  "table_name" text not null,
  "row_key" text not null,
  "retain_until" date not null,
  "stamped_at" timestamptz not null default now(),
  primary key ("table_name", "row_key")
);
create index fiscal_retained_tenant_idx on "better_supabase"."fiscal_retained" ("org_id");
alter table "better_supabase"."fiscal_retained" enable row level security;
revoke all on "better_supabase"."fiscal_retained" from public, anon, authenticated;
grant all on "better_supabase"."fiscal_retained" to service_role;

-- The held rows of a purged organization, kept as JSON until retain_until.
-- Only the service role and platform staff read it.
create table "better_supabase"."fiscal_archive" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "table_name" text not null,
  "row_key" text not null,
  "row_data" jsonb not null,
  "retain_until" date not null,
  "archived_at" timestamptz not null default now(),
  unique ("table_name", "row_key")
);
create index fiscal_archive_tenant_idx on "better_supabase"."fiscal_archive" ("org_id", "id");
create index fiscal_archive_retain_idx on "better_supabase"."fiscal_archive" ("retain_until");
alter table "better_supabase"."fiscal_archive" enable row level security;
revoke all on "better_supabase"."fiscal_archive" from public, anon, authenticated;
grant select on "better_supabase"."fiscal_archive" to authenticated;
grant all on "better_supabase"."fiscal_archive" to service_role;

-- The last day a row dated on_date must be kept: the end of its fiscal year
-- (the month fiscalYearEnd closes it) plus the organization's retention years.
create or replace function "better_supabase"."fiscal_retain_until"(tenant text, on_date date)
returns date
language sql
stable
security invoker
set search_path = ''
as $$
  select (
    make_date(
      extract(year from fiscal_retain_until.on_date)::integer
        + case when extract(month from fiscal_retain_until.on_date) > 12 then 1 else 0 end,
      12, 1
    ) + interval '1 month - 1 day'
    + make_interval(years => case when exists (
      select 1 from "better_supabase"."fiscal_retention_settings" x where x."org_id"::text = fiscal_retain_until.tenant and x."extended"
    ) then 10 else 7 end)
  )::date
$$;

-- Sets the 10-year flag for an organization (service role). Restamping extends
-- the rows already held; it never shortens a period.
create or replace function "better_supabase"."set_fiscal_retention"(tenant uuid, extended boolean)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."fiscal_retention_settings";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role sets fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  insert into "better_supabase"."fiscal_retention_settings" as x ("org_id", "extended")
  values (set_fiscal_retention.tenant, set_fiscal_retention.extended)
  on conflict ("org_id") do update set "extended" = excluded."extended", "updated_at" = now()
  returning * into v_row;
  perform "better_supabase"."fiscal_stamp"(set_fiscal_retention.tenant::text);
  return to_jsonb(v_row);
end;
$$;

-- An organization's fiscal retention: the flag, the years, the rows held and
-- archived, and the last day any of them must be kept.
create or replace function "better_supabase"."get_fiscal_retention"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'extended', coalesce((select x."extended" from "better_supabase"."fiscal_retention_settings" x where x."org_id" = get_fiscal_retention.tenant), false),
    'years', case when coalesce((select x."extended" from "better_supabase"."fiscal_retention_settings" x where x."org_id" = get_fiscal_retention.tenant), false) then 10 else 7 end,
    'held', (select count(*) from "better_supabase"."fiscal_retained" k where k."org_id" = get_fiscal_retention.tenant),
    'archived', (select count(*) from "better_supabase"."fiscal_archive" k where k."org_id" = get_fiscal_retention.tenant),
    'retainUntil', (select max(m) from (
      select max(k."retain_until") as m from "better_supabase"."fiscal_retained" k where k."org_id" = get_fiscal_retention.tenant
      union all
      select max(k."retain_until") from "better_supabase"."fiscal_archive" k where k."org_id" = get_fiscal_retention.tenant
    ) u)
  )
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare. No caller check: only erase_data_subject
-- and the service-role functions below run it.
create or replace function "better_supabase"."fiscal_stamp"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  return v_done;
end;
$$;

-- Stamps retain_until on every held row of the tenant (every tenant when null),
-- in every table the modules declare (service role). Run it after rows are
-- issued or posted; deleting an organization and erasing a person stamp first.
-- Returns { table: rows stamped }.
create or replace function "better_supabase"."stamp_fiscal_retention"(tenant text default null)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role stamps fiscal retention' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  return "better_supabase"."fiscal_stamp"(stamp_fiscal_retention.tenant);
end;
$$;

-- Copies the held rows of a tenant to the archive, stamping them first
-- (service role). purge_organization calls it before it deletes anything, and
-- the purger calls it before the archive export. Returns { table: rows copied }.
create or replace function "better_supabase"."archive_fiscal_rows"(tenant text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role archives fiscal rows' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  perform "better_supabase"."fiscal_stamp"(archive_fiscal_rows.tenant);
  return v_done;
end;
$$;

-- A page of the archived rows of a tenant, after the row id `after` (service
-- role): { rows: [{ id, table, key, data, retainUntil, archivedAt }], after }.
create or replace function "better_supabase"."list_fiscal_archive"(tenant text, table_name text default null, after uuid default null, page_size integer default 1000)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_size integer := greatest(1, least(coalesce(page_size, 1000), 10000));
  v_rows jsonb;
  v_last uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role reads the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'table', p."table_name", 'key', p."row_key", 'data', p."row_data", 'retainUntil', p."retain_until", 'archivedAt', p."archived_at") order by p."id"), '[]'::jsonb), (array_agg(p."id" order by p."id" desc))[1]
  into v_rows, v_last
  from (
    select * from "better_supabase"."fiscal_archive" x
    where x."org_id"::text = list_fiscal_archive.tenant
      and (list_fiscal_archive.table_name is null or x."table_name" = list_fiscal_archive.table_name)
      and (list_fiscal_archive.after is null or x."id" > list_fiscal_archive.after)
    order by x."id"
    limit v_size
  ) p;
  return jsonb_build_object('rows', v_rows, 'after', case when jsonb_array_length(v_rows) < v_size then null else v_last end);
end;
$$;

-- Deletes archived rows whose period is over (service role); returns how many.
create or replace function "better_supabase"."purge_fiscal_archive"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_count bigint;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges the fiscal archive' using errcode = '42501', hint = 'LIFECYCLE_FISCAL_FORBIDDEN';
  end if;
  with due as (
    select x."id" from "better_supabase"."fiscal_archive" x
    where x."retain_until" < current_date
    order by x."retain_until"
    limit greatest(1, least(coalesce(max_rows, 1000), 10000))
    for update skip locked
  ), gone as (
    delete from "better_supabase"."fiscal_archive" x using due where x."id" = due."id" returning 1
  )
  select count(*) into v_count from gone;
  return jsonb_build_object('deleted', v_count);
end;
$$;

revoke execute on function "better_supabase"."fiscal_retain_until"(text, date) from public, anon, authenticated;
revoke execute on function "better_supabase"."set_fiscal_retention"(uuid, boolean) from public, anon, authenticated;
revoke execute on function "better_supabase"."get_fiscal_retention"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."fiscal_stamp"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."stamp_fiscal_retention"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."archive_fiscal_rows"(text) from public, anon, authenticated;
revoke execute on function "better_supabase"."list_fiscal_archive"(text, text, uuid, integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."purge_fiscal_archive"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."fiscal_retain_until"(text, date) to service_role;
grant execute on function "better_supabase"."set_fiscal_retention"(uuid, boolean) to service_role;
grant execute on function "better_supabase"."get_fiscal_retention"(uuid) to service_role;
grant execute on function "better_supabase"."fiscal_stamp"(text) to service_role;
grant execute on function "better_supabase"."stamp_fiscal_retention"(text) to service_role;
grant execute on function "better_supabase"."archive_fiscal_rows"(text) to service_role;
grant execute on function "better_supabase"."list_fiscal_archive"(text, text, uuid, integer) to service_role;
grant execute on function "better_supabase"."purge_fiscal_archive"(integer) to service_role;


-- One row per data subject request (GDPR Arts. 15 to 18, 20 and 21). due_at
-- is one month after receipt; extended_at records the single extension of two
-- further months. restricted_at marks a fulfilled restriction request (Art.
-- 18): erasure and purges leave the record alone until lifted_at, which needs
-- subject_notified_at, the time the subject was told (Art. 18(3)).
create table "better_supabase"."data_subject_requests" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "kind" text not null constraint bsb_data_subject_requests_kind_check check ("kind" in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection')),
  "requester" text not null constraint bsb_data_subject_requests_requester_check check (length("requester") >= 1 and length("requester") <= 320),
  "subject_type" text,
  "subject_id" text,
  "details" text constraint bsb_data_subject_requests_details_check check ("details" is null or length("details") <= 5000),
  "status" text not null default 'received' constraint bsb_data_subject_requests_status_check check ("status" in ('received', 'verified', 'fulfilled', 'refused')),
  "received_at" timestamptz not null default now(),
  "received_by" uuid,
  "due_at" timestamptz not null,
  "extended_at" timestamptz,
  "extension_reason" text,
  "verified_at" timestamptz,
  "verified_by" uuid,
  "verification_method" text,
  "export_id" uuid,
  "resolution" text,
  "closed_at" timestamptz,
  "closed_by" uuid,
  "restricted_at" timestamptz,
  "lifted_at" timestamptz,
  "lifted_by" uuid,
  "subject_notified_at" timestamptz,
  "lift_reason" text constraint bsb_data_subject_requests_lift_reason_check check ("lift_reason" is null or length("lift_reason") <= 2000),
  constraint bsb_data_subject_requests_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_data_subject_requests_check1 check ("restricted_at" is null or "kind" = 'restriction'),
  constraint bsb_data_subject_requests_check2 check ("lifted_at" is null or ("restricted_at" is not null and "subject_notified_at" is not null and "subject_notified_at" <= "lifted_at"))
);
create index data_subject_requests_tenant_idx on "better_supabase"."data_subject_requests" ("org_id");
create index data_subject_requests_open_idx on "better_supabase"."data_subject_requests" ("org_id", "due_at") where "closed_at" is null;
create index data_subject_requests_restricted_idx on "better_supabase"."data_subject_requests" ("org_id", "subject_type", "subject_id") where "restricted_at" is not null and "lifted_at" is null;
alter table "better_supabase"."data_subject_requests" enable row level security;
revoke all on "better_supabase"."data_subject_requests" from public, anon, authenticated;
grant all on "better_supabase"."data_subject_requests" to service_role;

-- Opens a request: kind is access, erasure, rectification, portability,
-- restriction or objection; requester says who asked (an email address or a
-- name). A request about a record names it with subject_type and subject_id,
-- which an access, portability or restriction request needs to be fulfilled.
-- The due date is one calendar month after receipt (Art. 12(3)).
create or replace function "better_supabase"."open_data_subject_request"(tenant uuid, kind text, requester text, subject_type text default null, subject_id text default null, details text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_data_subject_request.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if open_data_subject_request.kind is null or open_data_subject_request.kind not in ('access', 'erasure', 'rectification', 'portability', 'restriction', 'objection') then
    raise exception 'kind must be access, erasure, rectification, portability, restriction or objection' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if open_data_subject_request.requester is null or length(trim(open_data_subject_request.requester)) = 0 then
    raise exception 'requester is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if (open_data_subject_request.subject_type is null) <> (open_data_subject_request.subject_id is null) then
    raise exception 'subject_type and subject_id go together' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  insert into "better_supabase"."data_subject_requests" ("org_id", "kind", "requester", "subject_type", "subject_id", "details", "received_by", "received_at", "due_at")
  values (open_data_subject_request.tenant, open_data_subject_request.kind, trim(open_data_subject_request.requester), open_data_subject_request.subject_type, open_data_subject_request.subject_id, open_data_subject_request.details, auth.uid(), now(), now() + interval '1 month')
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Records that the requester's identity was checked (Art. 12(6)); method says
-- how, for example "signed in" or "ID document".
-- @bsb-human-only
create or replace function "better_supabase"."verify_data_subject_request"(id uuid, method text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = verify_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if verify_data_subject_request.method is null or length(trim(verify_data_subject_request.method)) = 0 then
    raise exception 'method is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'verified', "verified_at" = now(), "verified_by" = auth.uid(), "verification_method" = trim(verify_data_subject_request.method)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Extends the due date by two further months, once, when the request is
-- complex or there are many of them (Art. 12(3)): three calendar months after
-- receipt. The reason is kept for the requester.
create or replace function "better_supabase"."extend_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = extend_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."extended_at" is not null then
    raise exception 'the due date was already extended once' using errcode = 'PT409', hint = 'DSAR_EXTENDED';
  end if;
  if extend_data_subject_request.reason is null or length(trim(extend_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "due_at" = x."received_at" + interval '3 months', "extended_at" = now(), "extension_reason" = trim(extend_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Fulfils a verified request. Access and portability start the NDJSON export
-- of the named record (request_subject_export) and keep its id; the export job
-- writes the files. Erasure refuses while a legal hold covers every kind of
-- record and otherwise records that the app deleted or anonymized the data;
-- rectification records what changed; restriction marks the named record
-- restricted until lift_data_subject_restriction; objection records whether
-- processing stopped or which compelling grounds override it (Art. 21(1)).
-- resolution is required for all four.
-- @bsb-human-only
create or replace function "better_supabase"."fulfil_data_subject_request"(id uuid, resolution text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
  v_export jsonb;
  v_export_id uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = fulfil_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."kind" in ('access', 'portability') then
    if v_row."subject_type" is null then
      raise exception 'an access or portability request names the record to export' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    v_export := "better_supabase"."request_subject_export"(v_row."subject_type", v_row."subject_id", 'ndjson');
    v_export_id := (v_export ->> 'id')::uuid;
  else
    if fulfil_data_subject_request.resolution is null or length(trim(fulfil_data_subject_request.resolution)) = 0 then
      raise exception 'resolution is required' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    if v_row."kind" = 'erasure' and "better_supabase"."is_held"('data_subject_request', v_row."org_id"::text) then
      raise exception 'a legal hold stops the erasure; refuse the request with its reason' using errcode = '55000', hint = 'DSAR_HELD';
    end if;
    if v_row."kind" = 'erasure' and v_row."subject_type" is not null and "better_supabase"."is_subject_restricted"(v_row."org_id"::text, v_row."subject_type", v_row."subject_id") then
      raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
    end if;
    if v_row."kind" = 'restriction' and v_row."subject_type" is null then
      raise exception 'a restriction request names the record to restrict' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'fulfilled', "closed_at" = now(), "closed_by" = auth.uid(), "export_id" = v_export_id, "resolution" = nullif(trim(fulfil_data_subject_request.resolution), ''),
    "restricted_at" = case when x."kind" = 'restriction' then now() end
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Refuses a request with its reason (Art. 12(4)): the requester gets it with
-- the right to complain to the supervisory authority.
-- @bsb-human-only
create or replace function "better_supabase"."refuse_data_subject_request"(id uuid, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = refuse_data_subject_request.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = '55000', hint = 'DSAR_CLOSED';
  end if;
  if refuse_data_subject_request.reason is null or length(trim(refuse_data_subject_request.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "status" = 'refused', "closed_at" = now(), "closed_by" = auth.uid(), "resolution" = trim(refuse_data_subject_request.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Lifts the restriction a fulfilled restriction request placed (Art. 18(3)).
-- notified_at is when the subject was told that the restriction ends; it must
-- not be in the future, so the subject always hears first. The reason says
-- which ground ended (the accuracy was verified, the objection was decided).
create or replace function "better_supabase"."lift_data_subject_restriction"(id uuid, notified_at timestamptz, reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = lift_data_subject_restriction.id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'restriction' or v_row."restricted_at" is null then
    raise exception 'only a fulfilled restriction request is lifted' using errcode = 'PT409', hint = 'DSAR_NOT_RESTRICTED';
  end if;
  if v_row."lifted_at" is not null then
    raise exception 'the restriction was already lifted' using errcode = 'PT409', hint = 'DSAR_LIFTED';
  end if;
  if lift_data_subject_restriction.notified_at is null or lift_data_subject_restriction.notified_at > now() then
    raise exception 'tell the subject before the restriction is lifted (Art. 18(3)) and pass when' using errcode = '22023', hint = 'DSAR_NOT_NOTIFIED';
  end if;
  if lift_data_subject_restriction.reason is null or length(trim(lift_data_subject_restriction.reason)) = 0 then
    raise exception 'reason is required' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  update "better_supabase"."data_subject_requests" x set "lifted_at" = now(), "lifted_by" = auth.uid(), "subject_notified_at" = lift_data_subject_restriction.notified_at, "lift_reason" = trim(lift_data_subject_restriction.reason)
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Whether the subject has an active restriction of processing in the tenant:
-- a fulfilled restriction request that was not lifted. Erasure and the purges
-- of the data-lifecycle module skip the subject's rows while it holds.
create or replace function "better_supabase"."is_subject_restricted"(tenant text, subject_type text, subject_id text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."data_subject_requests" x
    where x."org_id" = better_supabase.try_column_type(is_subject_restricted.tenant, (null::"better_supabase"."data_subject_requests")."org_id")
      and x."subject_type" = is_subject_restricted.subject_type
      and x."subject_id" = is_subject_restricted.subject_id
      and x."restricted_at" is not null
      and x."lifted_at" is null
  )
$$;

-- The organization's requests, the nearest due date first. status filters by
-- status; open_only leaves out fulfilled and refused ones. overdue is true for
-- an open request past its due date.
create or replace function "better_supabase"."list_data_subject_requests"(tenant uuid, status text default null, open_only boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_column
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) order by x."due_at", x."id")
    from "better_supabase"."data_subject_requests" x
    where x."org_id" = list_data_subject_requests.tenant
      and (list_data_subject_requests.status is null or x."status" = list_data_subject_requests.status)
      and (not list_data_subject_requests.open_only or x."closed_at" is null)
  ), '[]'::jsonb);
end;
$$;

revoke execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) from public, anon;
revoke execute on function "better_supabase"."verify_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."extend_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."fulfil_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."refuse_data_subject_request"(uuid, text) from public, anon;
revoke execute on function "better_supabase"."lift_data_subject_restriction"(uuid, timestamptz, text) from public, anon;
revoke execute on function "better_supabase"."is_subject_restricted"(text, text, text) from public, anon, authenticated;
-- The organization's data subject requests as a keyset page, the nearest due date first (ADR 1077). filters is { status, kind (each a value or a list), open (true leaves out fulfilled and refused ones), overdue (true keeps the open ones past their due date), search (subject id and requester), sort (dueAt, receivedAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_data_subject_requests"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_data_subject_requests.filters, '{}'::jsonb);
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
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', page_data_subject_requests.tenant, 'data_lifecycle.export'), false)) then
    raise exception 'You may not handle data subject requests here' using errcode = '42501', hint = 'DSAR_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'kind') then
      raise exception 'facet is one of status, kind' using errcode = '22023', hint = 'DSAR_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'kind' then (x."kind"::text)::text end) as v
      from "better_supabase"."data_subject_requests" x
      where x."org_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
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
      select 1 from "better_supabase"."data_subject_requests" x
      where x."org_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('dueAt', 'receivedAt') then
    raise exception 'sort is one of dueAt, receivedAt' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."org_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."org_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."org_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."due_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'dueAt' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."due_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."org_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."due_at" <= (v_after ->> 0)::timestamptz and ((x."due_at" < (v_after ->> 0)::timestamptz) or (x."due_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."due_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."org_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."received_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'receivedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x.*) || jsonb_build_object('overdue', x."closed_at" is null and x."due_at" < now()) as j, jsonb_build_array((x."received_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."data_subject_requests" x
      where x."org_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
        and (v_after is null or (x."received_at" <= (v_after ->> 0)::timestamptz and ((x."received_at" < (v_after ->> 0)::timestamptz) or (x."received_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."received_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."data_subject_requests" x
      where x."org_id" = page_data_subject_requests.tenant
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'kind' is not null and jsonb_typeof(v_filters -> 'kind') <> 'null' and not (jsonb_typeof(v_filters -> 'kind') = 'array' and jsonb_array_length(v_filters -> 'kind') = 0)) or x."kind"::text = any((case when jsonb_typeof(v_filters -> 'kind') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'kind')) else array[v_filters ->> 'kind'] end)::text[]))
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'open') = 'array' then v_filters #>> '{open,0}' else v_filters ->> 'open' end, '') = 'true', false) or x."closed_at" is null)
        and (not coalesce(nullif(case when jsonb_typeof(v_filters -> 'overdue') = 'array' then v_filters #>> '{overdue,0}' else v_filters ->> 'overdue' end, '') = 'true', false) or (x."closed_at" is null and x."due_at" < now()))
        and (v_search is null or x."subject_id" ilike v_search or x."requester"::text ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_data_subject_requests"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_data_subject_requests"(uuid, jsonb) to authenticated, service_role;

-- One data subject request, or a not-found error. Needs the export permission.
create or replace function "better_supabase"."get_data_subject_request"(request_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."data_subject_requests"%rowtype;
begin
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = get_data_subject_request.request_id;
  if not found then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'data_lifecycle.export'), false)) then
    raise exception 'data subject request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  return to_jsonb(v_row) || jsonb_build_object('overdue', v_row."closed_at" is null and v_row."due_at" < now());
end;
$$;
revoke execute on function "better_supabase"."get_data_subject_request"(uuid) from public, anon;
grant execute on function "better_supabase"."get_data_subject_request"(uuid) to authenticated, service_role;

revoke execute on function "better_supabase"."list_data_subject_requests"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."open_data_subject_request"(uuid, text, text, text, text, text) to authenticated, service_role;
grant execute on function "better_supabase"."verify_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."extend_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."fulfil_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."refuse_data_subject_request"(uuid, text) to authenticated, service_role;
grant execute on function "better_supabase"."lift_data_subject_restriction"(uuid, timestamptz, text) to authenticated, service_role;
grant execute on function "better_supabase"."is_subject_restricted"(text, text, text) to service_role;
grant execute on function "better_supabase"."list_data_subject_requests"(uuid, text, boolean) to authenticated, service_role;

-- Erases the data of the request's person across the modules' tables that
-- declare a lifecycle erase mode (ADR 0903). delete removes the rows, anonymize
-- sets the personal columns to null and keeps the row, keep leaves it. A table
-- under an active legal hold is untouched and listed under held. The request
-- must be a verified, open erasure of a record whose processing is not
-- restricted (Art. 18); fulfil_data_subject_request closes it.
create or replace function "better_supabase"."erase_data_subject"(request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."data_subject_requests";
  v_count bigint;
  v_removed jsonb := '{}'::jsonb;
  v_blanked jsonb := '{}'::jsonb;
  v_kept jsonb := '{}'::jsonb;
  v_held jsonb := '{}'::jsonb;
begin
  select * into v_row from "better_supabase"."data_subject_requests" x where x."id" = erase_data_subject.request_id for update;
  if v_row."id" is null then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."org_id", 'data_lifecycle.export'), false)) then
    raise exception 'request not found' using errcode = 'P0002', hint = 'DSAR_NOT_FOUND';
  end if;
  if v_row."kind" <> 'erasure' then
    raise exception 'only an erasure request is executed' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if v_row."closed_at" is not null then
    raise exception 'the request is already fulfilled or refused' using errcode = 'PT409', hint = 'DSAR_CLOSED';
  end if;
  if v_row."verified_at" is null then
    raise exception 'verify the requester''s identity first' using errcode = '55000', hint = 'DSAR_UNVERIFIED';
  end if;
  if v_row."subject_type" is null then
    raise exception 'an erasure request names the record to erase' using errcode = '22023', hint = 'DSAR_INVALID';
  end if;
  if "better_supabase"."is_subject_restricted"(v_row."org_id"::text, v_row."subject_type", v_row."subject_id") then
    raise exception 'the record''s processing is restricted; lift the restriction first' using errcode = 'PT409', hint = 'DSAR_RESTRICTED';
  end if;

  if "better_supabase"."is_held"('audit', v_row."org_id"::text) then
    select count(*) into v_count from "better_supabase"."data_subject_requests" x where x."org_id"::text = v_row."org_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
    v_held := v_held || jsonb_build_object('better_supabase.data_subject_requests', v_count);
  else
    select count(*) into v_count from "better_supabase"."data_subject_requests" x where x."org_id"::text = v_row."org_id"::text and x."subject_type" = v_row."subject_type" and x."subject_id" = v_row."subject_id";
      v_kept := v_kept || jsonb_build_object('better_supabase.data_subject_requests', v_count);
  end if;
  return jsonb_build_object('removed', v_removed, 'blanked', v_blanked, 'kept', v_kept, 'held', v_held);
end;
$$;

revoke execute on function "better_supabase"."erase_data_subject"(uuid) from public, anon;
grant execute on function "better_supabase"."erase_data_subject"(uuid) to authenticated, service_role;



-- The tables a restore may write, from the same list an export reads. Each
-- entry: name, tenantColumn, columns (writable and not omitted from exports),
-- keyColumns (the primary key without the tenant column) and references (the
-- listed tables its foreign keys point at).
create or replace function "better_supabase"."data_restore_tables"()
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  return (
  with listed as (
    select t.name, t.tbl, t.col, t.omit, to_regclass(t.tbl) as oid
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = 'organization' and t.exported and to_regclass(t.tbl) is not null
      and t.name not in (
        select b.value ->> 'name'
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') b
        where b.value ->> 'restore' = 'false'
      )
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'name', l.name,
    'tenantColumn', l.col,
    'columns', (
      select coalesce(jsonb_agg(a.attname order by a.attnum), '[]'::jsonb)
      from pg_catalog.pg_attribute a
      where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped
        and a.attgenerated = '' and a.attidentity <> 'a'
        and a.attname <> all (coalesce(l.omit, '{}'))
    ),
    'keyColumns', (
      select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
      join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
      where c.conrelid = l.oid and c.contype = 'p' and a.attname <> l.col
    ),
    'references', (
      select coalesce(jsonb_agg(distinct o.name), '[]'::jsonb)
      from pg_catalog.pg_constraint c
      join listed o on o.oid = c.confrelid
      where c.conrelid = l.oid and c.contype = 'f' and c.confrelid <> c.conrelid
    )
  ) order by l.name), '[]'::jsonb)
  from listed l
  );
end
$$;
revoke execute on function "better_supabase"."data_restore_tables"() from public, anon, authenticated;
grant execute on function "better_supabase"."data_restore_tables"() to service_role;

-- The write function of the data_lifecycle_row import target: item.data is
-- { table, row }. The row goes into the importing organization (its tenant
-- column is replaced) and updates the row with the same primary key, unless
-- that row belongs to another organization.
create or replace function "better_supabase"."restore_data_row"(run uuid, item jsonb, subject_id text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_name text := item #>> '{data,table}';
  v_row jsonb := item #> '{data,row}';
  v_tenant text := item ->> 'tenant';
  v_table jsonb;
  v_tbl text;
  v_tenant_col text;
  v_columns text[];
  v_keys text[];
  v_given text[];
  v_cols text[];
  v_pk text[];
  v_sets text[];
  v_sql text;
  v_count bigint;
  v_creator uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role restores data' using errcode = '42501', hint = 'DATA_RESTORE_FORBIDDEN';
  end if;
  if v_name is null or jsonb_typeof(v_row) is distinct from 'object' then
    raise exception 'an item needs data.table and a data.row object' using errcode = '22023', hint = 'DATA_RESTORE_ROW_INVALID';
  end if;
  select x.value into v_table
  from jsonb_array_elements("better_supabase"."data_restore_tables"()) x
  where x.value ->> 'name' = v_name;
  if v_table is null then
    raise exception 'The restore has no table %', v_name using errcode = '22023', hint = 'DATA_RESTORE_TABLE';
  end if;
  select t.tbl into v_tbl from "better_supabase"."data_lifecycle_tables"() t
  where t.subject = 'organization' and t.name = v_name and t.exported;
  v_tenant_col := v_table ->> 'tenantColumn';
  select coalesce(array_agg(c.value), '{}') into v_columns from jsonb_array_elements_text(v_table -> 'columns') c;
  select coalesce(array_agg(c.value), '{}') into v_keys from jsonb_array_elements_text(v_table -> 'keyColumns') c;
  select coalesce(array_agg(k.key), '{}') into v_given from jsonb_object_keys(v_row) k(key);
  if exists (select 1 from unnest(v_given) g where g <> all (v_columns)) then
    raise exception 'The table % has no column %', v_name, (select g from unnest(v_given) g where g <> all (v_columns) limit 1) using errcode = '22023', hint = 'DATA_RESTORE_COLUMN';
  end if;

  select array_agg(distinct c) into v_cols from unnest(v_given || array[v_tenant_col]) c;
  v_row := v_row || pg_catalog.jsonb_build_object(v_tenant_col, v_tenant);
  v_pk := v_keys || case when v_tenant_col = any (
    select a.attname from pg_catalog.pg_constraint c
    cross join lateral unnest(c.conkey) k(attnum)
    join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
    where c.conrelid = to_regclass(v_tbl) and c.contype = 'p'
  ) then array[v_tenant_col] else '{}'::text[] end;

  v_sql := pg_catalog.format(
    'insert into %s as t (%s) select %s from jsonb_populate_record(null::%s, $1) r',
    v_tbl,
    (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_cols) c),
    (select string_agg(pg_catalog.format('r.%I', c), ', ') from unnest(v_cols) c),
    v_tbl
  );
  if cardinality(v_pk) > 0 then
    select array_agg(pg_catalog.format('%I = excluded.%I', c, c)) into v_sets
    from unnest(v_cols) c where c <> all (v_pk);
    v_sql := v_sql || pg_catalog.format(
      ' on conflict ' || '(%s) do update set %s where t.%I::text = excluded.%I::text',
      (select string_agg(pg_catalog.format('%I', c), ', ') from unnest(v_pk) c),
      coalesce(array_to_string(v_sets, ', '), pg_catalog.format('%I = excluded.%I', v_pk[1], v_pk[1])),
      v_tenant_col, v_tenant_col
    );
  end if;
  execute v_sql using v_row;
  get diagnostics v_count = row_count;
  if v_count = 0 then
    raise exception 'The row of % belongs to another organization', v_name using errcode = '23505', hint = 'DATA_RESTORE_ROW_CONFLICT';
  end if;
  return pg_catalog.jsonb_build_object('subjectId', item ->> 'key', 'subjectType', 'data_lifecycle_row');
end;
$$;
revoke execute on function "better_supabase"."restore_data_row"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."restore_data_row"(uuid, jsonb, text) to service_role;



-- Every installed block's manifest (block_manifest_<block>), the blocks others
-- reference first. A block adds or drops its own function, so this one never
-- changes with the installed blocks.
create or replace function better_supabase.block_manifests()
returns table (block text, manifest jsonb)
language plpgsql
stable
set search_path = ''
as $$
declare
  v_fn record;
  v_manifest jsonb;
  v_manifests jsonb[] := '{}';
begin
  for v_fn in
    select p.proname as name, p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure('better_supabase.block_manifests()')) as own
    from pg_catalog.pg_proc p
    where p.pronamespace = 'better_supabase'::regnamespace
      and p.proname like 'block\_manifest\_%'
      and p.pronargs = 0
  loop
    -- Leaving one out would leave its tables out of an export or the purge.
    if not v_fn.own then
      raise exception 'better_supabase.% has another owner than block_manifests', v_fn.name
        using errcode = '42501', hint = 'LIFECYCLE_MANIFEST_OWNER';
    end if;
    execute pg_catalog.format('select better_supabase.%I()', v_fn.name) into v_manifest;
    -- An array grows in place; one jsonb document is copied on every append.
    v_manifests := v_manifests || v_manifest;
  end loop;
  return query
    select s.value ->> 'block', s.value
    from unnest(v_manifests) as s(value)
    order by (s.value ->> 'level')::integer, s.value ->> 'block';
end;
$$;
revoke execute on function better_supabase.block_manifests() from public, anon, authenticated;
grant execute on function better_supabase.block_manifests() to service_role;

-- What an export reads and the purge clears: subject, display name,
-- quoted table, column and whether the purge deletes it.

create or replace function "better_supabase"."data_lifecycle_tables"()
returns table (subject text, name text, tbl text, col text, purge boolean, omit text[], exported boolean)
language sql
stable
set search_path = ''
as $$
  select m.* from (
    select k.subject, t.value ->> 'name', t.value ->> 'table', t.value ->> k.key,
      coalesce((t.value ->> 'purge')::boolean, true),
      array(select jsonb_array_elements_text(t.value -> 'omit')),
      coalesce((t.value ->> 'export')::boolean, true)
    from (values (1, 'user', 'user'), (2, 'organization', 'tenant')) as k(n, subject, key)
    cross join better_supabase.block_manifests() with ordinality as s(block, manifest, n)
    cross join lateral jsonb_array_elements(s.manifest -> 'tables') with ordinality as t(value, n)
    where t.value ? k.key
    order by k.n, s.n, t.n
  ) as m(subject, name, tbl, col, purge, omit, exported)
$$;

-- The credential_ref columns of module tables: display name, quoted table,
-- column and the user column a ref is revoked for (null for the app).

create or replace function "better_supabase"."data_lifecycle_credentials"()
returns table (name text, tbl text, col text, user_col text)
language sql
stable
set search_path = ''
as $$
  select t.value ->> 'name', t.value ->> 'table', c.value ->> 'column', c.value ->> 'user'
  from better_supabase.block_manifests() s,
    jsonb_array_elements(s.manifest -> 'tables') t,
    jsonb_array_elements(t.value -> 'credentials') c
$$;

-- The credential_refs in the rows a due purge deletes (service role), for
-- the purger to revoke through its CredentialProvider first. in_tenant is
-- false for a ref that doesn't carry the organization; those stay unrevoked.
create or replace function "better_supabase"."organization_credential_refs"(tenant uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_entry record;
  v_type text;
  v_refs jsonb;
  v_all jsonb := '[]'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if not exists (
    select 1 from "better_supabase"."organization_deletions" x
    where x."org_id" = organization_credential_refs.tenant and x."cancelled_at" is null
      and x."purged_at" is null and x."purge_at" <= now()
  ) then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."org_id" is null or x."org_id" = organization_credential_refs.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  for v_entry in
    select c.name, c.tbl, c.col, c.user_col, t.col as tenant_col
    from "better_supabase"."data_lifecycle_credentials"() c
    join "better_supabase"."data_lifecycle_tables"() t on t.subject = 'organization' and t.name = c.name and t.purge
    -- A text column (payment_accounts) holds the name of a credential, not a ref.
    join pg_catalog.pg_attribute r on r.attrelid = to_regclass(c.tbl) and r.attname = c.col
      and r.atttypid = 'pg_catalog.jsonb'::regtype and not r.attisdropped
    order by c.name, c.col
  loop
    select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
    from pg_catalog.pg_attribute a
    where a.attrelid = to_regclass(v_entry.tbl) and a.attname = v_entry.tenant_col and not a.attisdropped;
    execute format(
      'select coalesce(jsonb_agg(jsonb_build_object(''table'', $2, ''column'', $3, ''ref'', r.ref, ''user_id'', r.user_id, ''in_tenant'', not (jsonb_typeof(r.ref -> ''tenant'') is distinct from ''string'' or (r.ref ->> ''tenant'') is distinct from ($1)::text))), ''[]''::jsonb)
       from (select t.%I as ref, %s as user_id from %s t where t.%I = $1::%s) r
       where jsonb_typeof(r.ref) = ''object''',
      v_entry.col,
      case when v_entry.user_col is null then 'null::text' else format('t.%I::text', v_entry.user_col) end,
      v_entry.tbl, v_entry.tenant_col, v_type
    ) into v_refs
    using organization_credential_refs.tenant::text, v_entry.name, v_entry.col;
    v_all := v_all || v_refs;
  end loop;
  return v_all;
end;
$$;
revoke execute on function "better_supabase"."data_lifecycle_credentials"() from public, anon, authenticated;
revoke execute on function "better_supabase"."organization_credential_refs"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_lifecycle_credentials"() to service_role;
grant execute on function "better_supabase"."organization_credential_refs"(uuid) to service_role;

create or replace function "better_supabase"."data_export_object_allowed"(path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  -- Files sit under <export id>/, so the primary key finds the one export.
  select exists (
    select 1 from "better_supabase"."data_exports" x
    where x."id" = case when split_part(path, '/', 1) ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then split_part(path, '/', 1)::uuid end
      and x."bucket" = 'data-exports'
      and x."status" = 'ready'
      and (x."expires_at" is null or x."expires_at" > now())
      and path = any (x."files")
      and (x."requested_by" = auth.uid() or (x."org_id" is not null and coalesce(better_supabase.can('tenant', x."org_id", 'data_lifecycle.export'), false)))
  )
$$;
revoke execute on function "better_supabase"."data_export_object_allowed"(text) from public, anon;
grant execute on function "better_supabase"."data_export_object_allowed"(text) to authenticated, service_role;

create policy bsb_data_exports_select on storage.objects
  for select to authenticated
  using (bucket_id = 'data-exports' and "better_supabase"."data_export_object_allowed"(name));

-- The caller's own data (subject 'user') or a tenant's (needs the export
-- permission). An open export for the same subject is returned instead
-- of a second one.
create or replace function "better_supabase"."request_data_export"(subject text default 'user', tenant uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_data_export.subject = 'organization' then
    if request_data_export.tenant is null or not coalesce(better_supabase.can('tenant', request_data_export.tenant, 'data_lifecycle.export'), false) then
      raise exception 'You may not export this organization''s data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
    end if;
    select * into v_row from "better_supabase"."data_exports" x where x."org_id" = request_data_export.tenant and x."subject" = 'organization' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "better_supabase"."data_exports" ("subject", "org_id") values ('organization', request_data_export.tenant) returning * into v_row;
      null;
    end if;
  elsif request_data_export.subject = 'user' then
    select * into v_row from "better_supabase"."data_exports" x where x."user_id" = auth.uid() and x."subject" = 'user' and x."status" in ('pending', 'running');
    if v_row."id" is null then
      insert into "better_supabase"."data_exports" ("subject", "user_id") values ('user', auth.uid()) returning * into v_row;
      null;
    end if;
  else
    raise exception 'subject must be user or organization' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  end if;
  return to_jsonb(v_row);
end;
$$;

-- A record export's rows, from request_subject_export until the export job
-- writes them: parts maps each file name to its rows.
create table "better_supabase"."data_export_contents" (
  "export_id" uuid primary key references "better_supabase"."data_exports" ("id") on delete cascade,
  "parts" jsonb not null default '{}'::jsonb
);
alter table "better_supabase"."data_export_contents" enable row level security;
revoke all on "better_supabase"."data_export_contents" from public, anon, authenticated;
grant all on "better_supabase"."data_export_contents" to service_role;

-- One record's data (subject 'record'): its own row, decrypted through its
-- table's reveal function as the caller, and every installed module's rows
-- attached to it. A record type with an export action needs it; any other
-- needs the export permission in the record's tenant or the record's manage
-- action, and the record's read action when the type has one. Columns the
-- exports leave out and credential columns stay out of the record's row. An
-- open export of the record by the caller is returned instead of a second one.
create or replace function "better_supabase"."request_subject_export"(subject_type text, subject_id text, format text default 'ndjson')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
  v_tenant uuid;
  v_record jsonb;
  v_name text;
  v_reveal text;
  v_reveal_schema text;
  v_proc text;
  v_arg text;
  v_sealed text[];
  v_plain jsonb;
  v_entry record;
  v_rows jsonb;
  v_parts jsonb := '{}'::jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to export data' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  if request_subject_export.format is null or request_subject_export.format not in ('ndjson', 'csv') then
    raise exception 'format must be ndjson or csv' using errcode = '22023', hint = 'DATA_EXPORT_FORMAT';
  end if;
  raise exception 'No record type can be exported' using errcode = '22023', hint = 'DATA_EXPORT_SUBJECT';
  if v_record is null or not ((v_tenant is not null and coalesce(better_supabase.can('tenant', v_tenant, 'data_lifecycle.export'), false))) then
    raise exception 'You may not export this record' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x
  where x."subject" = 'record' and x."subject_type" = request_subject_export.subject_type
    and x."subject_id" = request_subject_export.subject_id and x."requested_by" = auth.uid()
    and x."status" in ('pending', 'running');
  if v_row."id" is not null then
    return to_jsonb(v_row);
  end if;
  -- Only the owner's reveal function, so one another role created never runs
  -- with this function's rights.
  select pg_catalog.format('%I.%I', n.nspname, p.proname), pg_catalog.format_type(p.proargtypes[0], null),
    array(select a.name from unnest(p.proargnames, p.proargmodes::text[]) with ordinality a(name, mode, n)
      where a.mode = 't' order by a.n offset 1)
  into v_proc, v_arg, v_sealed
  from pg_catalog.pg_proc p
  join pg_catalog.pg_namespace n on n.oid = p.pronamespace
  where n.nspname = v_reveal_schema and p.proname = v_reveal and p.pronargs = 1
    and p.proowner = (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user)
  limit 1;
  -- The stored ciphertext never leaves: a caller the reveal returns no row
  -- for gets the record without its encrypted columns.
  if v_proc is not null then
    execute format('select to_jsonb(r.*) from %s(array[$1]::%s) r', v_proc, v_arg) into v_plain
    using request_subject_export.subject_id;
    v_record := (v_record - coalesce(v_sealed, '{}'::text[])) || coalesce(v_plain, '{}'::jsonb);
  end if;
  v_record := v_record
    - array(select o from "better_supabase"."data_lifecycle_tables"() t, unnest(t.omit) o where t.name = v_name)
    - array(select jsonb_array_elements_text(t.value -> 'omit')
        from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
        where t.value ->> 'name' = v_name)
    - array(select k from jsonb_object_keys(v_record) k where k ~* 'token|secret|_hash|password|api_key|license_key');
  v_parts := jsonb_build_object(v_name, jsonb_build_array(v_record));
  for v_entry in
    select t.value ->> 'name' as name, t.value ->> 'table' as tbl, t.value -> 'record' as rec,
      array(select jsonb_array_elements_text(t.value -> 'omit')) as omit
    from better_supabase.block_manifests() s, jsonb_array_elements(s.manifest -> 'tables') t
    where t.value ? 'record' and to_regclass(t.value ->> 'table') is not null
  loop
    execute pg_catalog.format(
      'select coalesce(jsonb_agg((to_jsonb(t.*) - $1) order by t.ctid), ''[]''::jsonb) from %s t where t.%I::text = $2 and t.%I::text = $3%s',
      v_entry.tbl, v_entry.rec ->> 'type', v_entry.rec ->> 'id',
      case when v_entry.rec ? 'tenant' then pg_catalog.format(' and ($4 is null or t.%I::text = $4)', v_entry.rec ->> 'tenant') else '' end
    ) into v_rows
    using v_entry.omit, request_subject_export.subject_type, request_subject_export.subject_id, v_tenant::text;
    if jsonb_array_length(v_rows) > 0 then
      v_parts := v_parts || jsonb_build_object(v_entry.name, v_rows);
    end if;
  end loop;
  insert into "better_supabase"."data_exports" ("subject", "org_id", "subject_type", "subject_id", "format")
  values ('record', v_tenant, request_subject_export.subject_type, request_subject_export.subject_id, request_subject_export.format)
  returning * into v_row;
  insert into "better_supabase"."data_export_contents" ("export_id", "parts") values (v_row."id", v_parts);
  null;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."request_subject_export"(text, text, text) from public, anon;
grant execute on function "better_supabase"."request_subject_export"(text, text, text) to authenticated, service_role;

create or replace function "better_supabase"."list_data_exports"(tenant uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."requested_at" desc, x."id"), '[]'::jsonb)
  from "better_supabase"."data_exports" x
  where case when list_data_exports.tenant is null
    then (x."subject" = 'user' and x."user_id" = auth.uid()) or (x."subject" = 'record' and x."org_id" is null and x."requested_by" = auth.uid())
    else x."org_id" = list_data_exports.tenant
  end
$$;

create or replace function "better_supabase"."get_data_export"(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x.*) from "better_supabase"."data_exports" x where x."id" = get_data_export.id
$$;

-- Starts a pending (or failed) export and returns it with the tables to
-- read (service role).
create or replace function "better_supabase"."claim_data_export"(id uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'running', "error" = null
  where x."id" = claim_data_export.id and x."status" in ('pending', 'failed')
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  return to_jsonb(v_row) || jsonb_build_object('tables', case when v_row."subject"::text = 'record' then (select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb)
      from "better_supabase"."data_export_contents" c, jsonb_object_keys(c."parts") k(key)
      where c."export_id" = v_row."id") else (
    select coalesce(jsonb_agg(t.name order by t.name), '[]'::jsonb)
    from "better_supabase"."data_lifecycle_tables"() t
    where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
  ) end);
end;
$$;

-- A page of the subject's rows in one table, after the ctid `after`
-- (service role): { rows, after }, with after null on the last page.
create or replace function "better_supabase"."data_export_rows"(id uuid, table_name text, after text default null, page_size integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
  v_table record;
  v_type text;
  v_rows jsonb;
  v_after text;
  v_offset integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_rows.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  if v_row."subject"::text = 'record' then
    select c."parts" -> data_export_rows.table_name into v_rows
    from "better_supabase"."data_export_contents" c where c."export_id" = v_row."id";
    if v_rows is null or jsonb_typeof(v_rows) <> 'array' then
      raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
    end if;
    v_offset := coalesce(nullif(data_export_rows.after, '')::integer, 0);
    return jsonb_build_object(
      'rows', (select coalesce(jsonb_agg(r.value order by r.n), '[]'::jsonb)
        from jsonb_array_elements(v_rows) with ordinality r(value, n)
        where r.n > v_offset and r.n <= v_offset + greatest(1, least(data_export_rows.page_size, 10000))),
      'after', case when v_offset + greatest(1, least(data_export_rows.page_size, 10000)) < jsonb_array_length(v_rows) then (v_offset + greatest(1, least(data_export_rows.page_size, 10000)))::text end
    );
  end if;
  select * into v_table from "better_supabase"."data_lifecycle_tables"() t
  where t.subject = v_row."subject" and t.name = data_export_rows.table_name and t.exported;
  if v_table.tbl is null or to_regclass(v_table.tbl) is null then
    raise exception 'The export has no table %', data_export_rows.table_name using errcode = '22023', hint = 'DATA_EXPORT_TABLE';
  end if;
  select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
  from pg_catalog.pg_attribute a
  where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
  execute format(
    'select coalesce(jsonb_agg((to_jsonb(p.*) - ''_ctid'') - $4::text[] order by p._ctid), ''[]''::jsonb), max(p._ctid)::text, count(*)
     from (select t.ctid as _ctid, t.* from %s t where t.%I = $1::%s and ($2::tid is null or t.ctid > $2::tid) order by t.ctid limit $3) p',
    v_table.tbl, v_table.col, v_type
  ) into v_rows, v_after
  using case when v_row."subject" = 'user' then v_row."user_id"::text else v_row."org_id"::text end,
    data_export_rows.after, greatest(1, least(data_export_rows.page_size, 10000)), coalesce(v_table.omit, '{}');
  return jsonb_build_object(
    'rows', v_rows,
    'after', case when jsonb_array_length(v_rows) < greatest(1, least(data_export_rows.page_size, 10000)) then null else v_after end
  );
end;
$$;


-- The columns of a running export's tables (service role). Each entry: name,
-- columns (name, type, nullable and the labels of an enum, without the omitted
-- ones), keyColumns (the primary key) and references (its foreign keys to other
-- exported tables). A record export has no tables of its own, so its list is
-- empty.
create or replace function "better_supabase"."data_export_columns"(id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_columns.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  return (
    with listed as (
      select t.name, coalesce(t.omit, '{}') as omit, to_regclass(t.tbl) as oid
      from "better_supabase"."data_lifecycle_tables"() t
      where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'name', l.name,
      'columns', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'name', a.attname,
          'type', pg_catalog.format_type(b.oid, null),
          'nullable', not (a.attnotnull or t.typnotnull),
          'values', (
            select jsonb_agg(v.enumlabel order by v.enumsortorder)
            from pg_catalog.pg_enum v where v.enumtypid in (b.oid, b.typelem)
          )
        ) order by a.attnum), '[]'::jsonb)
        from pg_catalog.pg_attribute a
        join pg_catalog.pg_type t on t.oid = a.atttypid
        join pg_catalog.pg_type b on b.oid = case when t.typtype = 'd' then t.typbasetype else t.oid end
        where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped and a.attname <> all (l.omit)
      ),
      'keyColumns', (
        select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
        join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
        where c.conrelid = l.oid and c.contype = 'p'
      ),
      'references', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'table', o.name,
          'columns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.conkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
          ),
          'targetColumns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.confkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.confrelid and a.attnum = k.attnum
          )
        ) order by c.conname), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        join listed o on o.oid = c.confrelid
        where c.conrelid = l.oid and c.contype = 'f' and c.conparentid = 0
      )
    ) order by l.name), '[]'::jsonb)
    from listed l
  );
end;
$$;
revoke execute on function "better_supabase"."data_export_columns"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_export_columns"(uuid) to service_role;

create or replace function "better_supabase"."complete_data_export"(id uuid, files text[])
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'ready', "files" = complete_data_export.files,
    "completed_at" = now(), "expires_at" = now() + '7 days'::interval
  where x."id" = complete_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  delete from "better_supabase"."data_export_contents" c where c."export_id" = v_row."id";
  null;
  return to_jsonb(v_row);
end;
$$;

create or replace function "better_supabase"."fail_data_export"(id uuid, error text)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  update "better_supabase"."data_exports" x set "status" = 'failed', "error" = fail_data_export.error, "completed_at" = now()
  where x."id" = fail_data_export.id and x."status" = 'running'
  returning * into v_row;
  if v_row."id" is null then
    return null;
  end if;
  null;
  return to_jsonb(v_row);
end;
$$;

-- Schedules the purge after the grace period and disables the tenant.
-- Needs the delete permission; requesting again moves the purge date.
create or replace function "better_supabase"."request_organization_deletion"(tenant uuid, grace interval default '30 days'::interval)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
  v_disabled boolean;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', request_organization_deletion.tenant, 'organization.delete'), false) then
    raise exception 'You may not delete this organization' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  if request_organization_deletion.grace < interval '0' then
    raise exception 'grace must not be negative' using errcode = '22023', hint = 'ORGANIZATION_DELETION_GRACE';
  end if;
  if exists (select 1 from "better_supabase"."organization_deletions" x where x."org_id" = request_organization_deletion.tenant and x."purged_at" is not null) then
    raise exception 'The organization was already purged' using errcode = 'P0002', hint = 'ORGANIZATION_PURGED';
  end if;
  v_disabled := false;
  insert into "better_supabase"."organization_deletions" as x ("org_id", "requested_by", "purge_at", "previously_disabled")
  values (request_organization_deletion.tenant, auth.uid(), now() + request_organization_deletion.grace, coalesce(v_disabled, false))
  on conflict ("org_id") do update set
    "requested_by" = excluded."requested_by",
    "requested_at" = now(),
    "purge_at" = excluded."purge_at",
    "previously_disabled" = case when x."cancelled_at" is null then x."previously_disabled" else excluded."previously_disabled" end,
    "cancelled_at" = null
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;

-- The requester, a member holding the cancelDelete permission or the service
-- role cancels a pending purge. The tenant is disabled meanwhile, so this
-- asks member_can_while_deleting, which skips the disabled-tenant check.
create or replace function "better_supabase"."cancel_organization_deletion"(tenant uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."org_id" = cancel_organization_deletion.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."org_id" is null then
    return null;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."requested_by" = auth.uid(), false) or coalesce(better_supabase.member_can_while_deleting(auth.uid(), cancel_organization_deletion.tenant, 'organization.delete'), false)) then
    raise exception 'You may not cancel this deletion' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  update "better_supabase"."organization_deletions" x set "cancelled_at" = now()
  where x."org_id" = v_row."org_id"
  returning * into v_row;
  
  null;
  return to_jsonb(v_row);
end;
$$;

-- The pending deletion, for the organization's members.
create or replace function "better_supabase"."organization_deletion"(tenant uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select to_jsonb(x.*) from "better_supabase"."organization_deletions" x
  where x."org_id" = organization_deletion.tenant
    and x."cancelled_at" is null
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or exists (select 1 from "better_supabase"."memberships" mm where mm."org_id" = organization_deletion.tenant and mm."user_id" = auth.uid()))
$$;

-- The pending deletions of several organizations in one call, for their
-- members. A list page reads every organization the caller belongs to without
-- one round trip per organization. At most 1000 organizations per call. It runs
-- as the caller and asks organization_deletion for each one, which keeps that
-- function's membership check.
create or replace function "better_supabase"."organization_deletions_of"(tenants uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.deletion), '[]'::jsonb)
  from unnest(organization_deletions_of.tenants[1:1000]) as t(tenant)
  cross join lateral (select "better_supabase"."organization_deletion"(t.tenant) as deletion) x
  where x.deletion is not null
$$;

create or replace function "better_supabase"."due_organization_deletions"(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x.*) order by x."purge_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."organization_deletions" y
    where y."purge_at" <= now() and y."cancelled_at" is null and y."purged_at" is null
    order by y."purge_at"
    limit greatest(1, least(due_organization_deletions.max_rows, 1000))
  ) x
$$;

-- Deletes a due organization's rows (service role): the app's
-- on_organization_purge(tenant) hook first, then each purged table, then
-- the organization. Returns { organizationId, deleted: { table: rows } }.
create or replace function "better_supabase"."purge_organization"(tenant uuid)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_row "better_supabase"."organization_deletions";
  v_table record;
  v_type text;
  v_count bigint;
  v_deleted jsonb := '{}'::jsonb;
  v_pending text[];
  v_tables jsonb;
  v_left text[];
  v_name text;
  v_pass integer;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role purges organizations' using errcode = '42501', hint = 'ORGANIZATION_DELETION_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."organization_deletions" x
  where x."org_id" = purge_organization.tenant and x."cancelled_at" is null and x."purged_at" is null
  for update;
  if v_row."org_id" is null or v_row."purge_at" > now() then
    raise exception 'No due deletion for this organization' using errcode = 'P0002', hint = 'ORGANIZATION_DELETION_NOT_DUE';
  end if;
  if exists (
    select 1 from "better_supabase"."legal_holds" x
    where x."released_at" is null
      and (x."org_id" is null or x."org_id" = purge_organization.tenant)
  ) then
    raise exception 'A legal hold covers this organization, so it can''t be purged' using errcode = 'P0001', hint = 'ORGANIZATION_LEGAL_HOLD';
  end if;
  -- Held fiscal rows move to the archive before anything is deleted.
  perform "better_supabase"."archive_fiscal_rows"(purge_organization.tenant::text);
  declare
    v_hook regprocedure := to_regprocedure('"public"."on_organization_purge"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using purge_organization.tenant;
    end if;
  end;
  -- Tables go in reverse order; a table whose rows another table still
  -- references (a restricting foreign key) waits for a later pass.
  select coalesce(array_agg(t.name order by t.n desc), '{}'),
    coalesce(jsonb_object_agg(t.name, jsonb_build_object('tbl', t.tbl, 'col', t.col) order by t.n desc), '{}'::jsonb)
  into v_pending, v_tables
  from "better_supabase"."data_lifecycle_tables"() with ordinality as t(subject, name, tbl, col, purge, omit, exported, n)
  where t.subject = 'organization' and t.purge and to_regclass(t.tbl) is not null
      and to_regclass(t.tbl) <> to_regclass('"better_supabase"."organization_deletions"');
  perform set_config('better_supabase.purge_tenant', purge_organization.tenant::text, true);
  for v_pass in 1..10 loop
    exit when cardinality(v_pending) = 0;
    v_left := '{}';
    foreach v_name in array v_pending loop
      select x.tbl, x.col into v_table from jsonb_to_record(v_tables -> v_name) as x(tbl text, col text);
      select pg_catalog.format_type(a.atttypid, a.atttypmod) into v_type
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(v_table.tbl) and a.attname = v_table.col and not a.attisdropped;
      begin
        execute format('delete from %s t where t.%I = $1::%s', v_table.tbl, v_table.col, v_type)
          using purge_organization.tenant::text;
        get diagnostics v_count = row_count;
        v_deleted := v_deleted || jsonb_build_object(v_name, coalesce((v_deleted ->> v_name)::bigint, 0) + v_count);
      exception when foreign_key_violation or restrict_violation or check_violation then
        -- Another table's rows still point here (or a set null action breaks
        -- a check on them): try again after the other tables.
        v_left := v_left || v_name;
      end;
    end loop;
    if v_left = v_pending then
      raise exception 'Rows in % still have references the purge does not delete', array_to_string(v_left, ', ')
        using errcode = '23503', hint = 'ORGANIZATION_PURGE_BLOCKED';
    end if;
    v_pending := v_left;
  end loop;
  perform set_config('better_supabase.purge_tenant', '', true);
  update "better_supabase"."organization_deletions" x set "purged_at" = now() where x."org_id" = v_row."org_id" returning * into v_row;
  
  null;
  return jsonb_build_object('organizationId', v_row."org_id"::text, 'deleted', v_deleted);
end;
$$;

-- Exports past expires_at, oldest first, with their files, for the purger to
-- remove from Storage before forget_data_exports drops the rows.
create or replace function "better_supabase"."expired_data_exports"(max_rows integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'bucket', x."bucket", 'files', to_jsonb(x."files")) order by x."expires_at"), '[]'::jsonb)
  from (
    select * from "better_supabase"."data_exports" y
    where y."expires_at" < now()
    order by y."expires_at"
    limit greatest(1, least(coalesce(max_rows, 100), 1000))
  ) x
$$;

-- Deletes the export rows (their files are already gone); returns how many.
create or replace function "better_supabase"."forget_data_exports"(ids uuid[])
returns integer
language sql
security definer
set search_path = ''
as $$
  with removed as (
    delete from "better_supabase"."data_exports" x where x."id" = any (forget_data_exports.ids) and x."expires_at" < now() returning 1
  )
  select count(*)::integer from removed
$$;

revoke execute on function "better_supabase"."expired_data_exports"(integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."forget_data_exports"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."expired_data_exports"(integer) to service_role;

-- Anonymizes the rows blocks.data-lifecycle.options.anonymize names once
-- their time is up (service role): at most max_rows per rule, each row once,
-- marked with the time. Returns { table: rows }.
create or replace function "better_supabase"."anonymize_due"(max_rows integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role anonymizes rows' using errcode = '42501', hint = 'DATA_ANONYMIZE_FORBIDDEN';
  end if;
  return v_done;
end;
$$;
revoke execute on function "better_supabase"."anonymize_due"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."anonymize_due"(integer) to service_role;

grant execute on function "better_supabase"."forget_data_exports"(uuid[]) to service_role;
revoke execute on function "better_supabase"."data_lifecycle_tables"() from public, anon, authenticated;
revoke execute on function "better_supabase"."request_data_export"(text, uuid) from public, anon;
revoke execute on function "better_supabase"."list_data_exports"(uuid) from public, anon;
revoke execute on function "better_supabase"."get_data_export"(uuid) from public, anon;
revoke execute on function "better_supabase"."claim_data_export"(uuid) from public, anon, authenticated;
revoke execute on function "better_supabase"."data_export_rows"(uuid, text, text, integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."complete_data_export"(uuid, text[]) from public, anon, authenticated;
revoke execute on function "better_supabase"."fail_data_export"(uuid, text) from public, anon, authenticated;
revoke execute on function "better_supabase"."request_organization_deletion"(uuid, interval) from public, anon;
revoke execute on function "better_supabase"."cancel_organization_deletion"(uuid) from public, anon;
revoke execute on function "better_supabase"."organization_deletion"(uuid) from public, anon;
revoke execute on function "better_supabase"."organization_deletions_of"(uuid[]) from public, anon;
revoke execute on function "better_supabase"."due_organization_deletions"(integer) from public, anon, authenticated;
revoke execute on function "better_supabase"."purge_organization"(uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."data_lifecycle_tables"() to service_role;
grant execute on function "better_supabase"."request_data_export"(text, uuid) to authenticated, service_role;
grant execute on function "better_supabase"."list_data_exports"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."get_data_export"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."claim_data_export"(uuid) to service_role;
grant execute on function "better_supabase"."data_export_rows"(uuid, text, text, integer) to service_role;
grant execute on function "better_supabase"."complete_data_export"(uuid, text[]) to service_role;
grant execute on function "better_supabase"."fail_data_export"(uuid, text) to service_role;
grant execute on function "better_supabase"."request_organization_deletion"(uuid, interval) to authenticated, service_role;
grant execute on function "better_supabase"."cancel_organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."organization_deletion"(uuid) to authenticated, service_role;
grant execute on function "better_supabase"."organization_deletions_of"(uuid[]) to authenticated, service_role;
grant execute on function "better_supabase"."due_organization_deletions"(integer) to service_role;
grant execute on function "better_supabase"."purge_organization"(uuid) to service_role;

-- Evidence of retention bound to a record type: one row per record a rule of
-- blocks.data-lifecycle.options.recordRetention anonymized or deleted, with
-- the reference date, the period it kept the record for and what changed.
-- A record with a row here is never processed again for the same kind.
create table "better_supabase"."retention_log" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "kind" text not null constraint bsb_retention_log_kind_check check ("kind" ~ '^[a-z][a-z0-9_]{0,62}$'),
  "subject_type" text not null,
  "subject_id" text not null,
  "action" text not null constraint bsb_retention_log_action_check check ("action" in ('anonymized', 'deleted')),
  "reference_at" timestamptz not null,
  "keep" interval not null,
  "details" jsonb not null default '{}'::jsonb,
  "applied_at" timestamptz not null default now()
);
create unique index retention_log_subject_idx on "better_supabase"."retention_log" ("org_id", "subject_type", "subject_id", "kind");
alter table "better_supabase"."retention_log" enable row level security;
revoke all on "better_supabase"."retention_log" from public, anon, authenticated;
grant all on "better_supabase"."retention_log" to service_role;

-- Applies blocks.data-lifecycle.options.recordRetention (service role): per
-- rule, at most batch records whose reference date is older than the tenant's
-- retention policy for the rule's kind (or the rule's keep). A legal hold on
-- the kind, the record type's held column and a restriction of processing keep
-- a record. Writes one retention_log row per record. Returns { applied: { type:
-- records }, skipped: { type: records a constraint stopped } }.
create or replace function "better_supabase"."apply_record_retention"(batch integer default 1000)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_done jsonb := '{}'::jsonb;
  v_skipped jsonb := '{}'::jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role applies record retention' using errcode = '42501', hint = 'DATA_RETENTION_FORBIDDEN';
  end if;
  return jsonb_build_object('applied', v_done, 'skipped', v_skipped);
end;
$$;
revoke execute on function "better_supabase"."apply_record_retention"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."apply_record_retention"(integer) to service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."fiscal_archive" as restrictive
  for select to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_insert on "better_supabase"."fiscal_archive" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."fiscal_archive" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."fiscal_archive" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "data_exports_tenant_idx" on "better_supabase"."data_exports" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."retention_policies"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."fiscal_retention_settings"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What data-lifecycle declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_data_lifecycle"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"data-lifecycle","level":3,"operations":{"export":"data_lifecycle.export","delete":"organization.delete","cancelDelete":"organization.delete"},"tables":[
  {"name":"better_supabase.retention_policies","table":"\"better_supabase\".\"retention_policies\"","tenant":"org_id","export":false},
  {"name":"better_supabase.retention_log","table":"\"better_supabase\".\"retention_log\"","tenant":"org_id","export":false},
  {"name":"better_supabase.data_subject_requests","table":"\"better_supabase\".\"data_subject_requests\"","tenant":"org_id","export":false},
  {"name":"better_supabase.fiscal_retention_settings","table":"\"better_supabase\".\"fiscal_retention_settings\"","tenant":"org_id","export":false},
  {"name":"better_supabase.fiscal_retained","table":"\"better_supabase\".\"fiscal_retained\"","tenant":"org_id","export":false},
  {"name":"better_supabase.fiscal_archive","table":"\"better_supabase\".\"fiscal_archive\"","tenant":"org_id","purge":false,"export":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_data_lifecycle"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_data_lifecycle"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_035_data_lifecycle.sql
-- better-supabase module: data-lifecycle
-- @bsb-block-data data-lifecycle
-- @bsb-hash sha256:4be7b562b329fb1dcc8c097c69ed02653d72ed28de7977837395eae08871c466
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into storage.buckets (id, name, public)
values ('data-exports', 'data-exports', false)
on conflict (id) do nothing;

insert into better_supabase.blocks (name, version, mode)
values ('data-lifecycle', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
