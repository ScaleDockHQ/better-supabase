-- ==== alone: schema supabase/schemas/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block metrics@1 managed
-- @bsb-hash sha256:529ed49cf22b4cbcd718bb4bda9c31c45aef478b52bbd618a3d5a43ac6e68226
-- Metrics declared with defineMetric over a table (count, sum or avg per time bucket and dimension), rolled up into metric_points or read from the table, with metric_series and metric_value checked against a permission in the tenant.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."metric_points" (
  "tenant_id" uuid not null,
  "metric" text not null,
  "grain" text not null constraint bsb_metric_points_grain_check check ("grain" in ('hour', 'day', 'week', 'month')),
  "bucket_started_at" timestamptz not null,
  "dims" jsonb not null default '{}'::jsonb,
  "value" numeric not null,
  "count" bigint not null,
  "updated_at" timestamptz not null default now(),
  primary key ("tenant_id", "metric", "grain", "bucket_started_at", "dims")
);
alter table "better_supabase"."metric_points" enable row level security;
revoke all on "better_supabase"."metric_points" from public, anon, authenticated;
grant all on "better_supabase"."metric_points" to service_role;
create index metric_points_rollup_idx on "better_supabase"."metric_points" ("metric", "grain", "bucket_started_at");

-- Re-aggregates [since, until) of one metric or all of them, for every tenant
-- or one. Internal: metrics_rollup and metrics_backfill call it.
create or replace function "better_supabase"."metrics_rollup_range"(
  p_metric text,
  p_since timestamptz,
  p_until timestamptz,
  p_tenant uuid default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := p_since;
  v_until timestamptz := p_until;
  v_from timestamptz;
  v_to timestamptz;
  v_rows integer;
  v_total integer := 0;
begin
  if v_since is null or v_until is null or v_until <= v_since then
    return 0;
  end if;

  return v_total;
end;
$$;
revoke execute on function "better_supabase"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) to service_role;

-- Rolls up a metric's history before `before` (default: its oldest stored
-- bucket, or now when it has none) back to its oldest row, in chunks of
-- 30 days, at most max_chunks (default 24) per metric. Returns
-- { rows, complete, metrics: [{ metric, rows, chunks, complete, before }] };
-- call it again with a metric's before until it is complete.
create or replace function "better_supabase"."metrics_backfill"(
  p_metric text default null,
  p_tenant uuid default null,
  p_before timestamptz default null,
  p_max_chunks integer default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_max integer := coalesce(p_max_chunks, 24);
  v_end timestamptz;
  v_oldest timestamptz;
  v_hi timestamptz;
  v_lo timestamptz;
  v_chunks integer;
  v_rows integer;
  v_done boolean;
  v_total integer := 0;
  v_complete boolean := true;
  v_metrics jsonb := '[]'::jsonb;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if v_max < 1 or v_max > 1000 then
    raise exception 'max_chunks is 1 to 1000' using errcode = '22023', hint = 'METRIC_BACKFILL_CHUNKS_INVALID';
  end if;

  return jsonb_build_object('rows', v_total, 'complete', v_complete, 'metrics', v_metrics);
end;
$$;
revoke execute on function "better_supabase"."metrics_backfill"(text, uuid, timestamptz, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_backfill"(text, uuid, timestamptz, integer) to service_role;

-- Re-aggregates the window [since, until), default the last 3 days, so
-- rows that arrive late or change land in their buckets. Run it from cron or
-- a job; metricsSink runs it for the window of each event. Without since, a
-- metric that has no points yet is backfilled first (metrics_backfill).
create or replace function "better_supabase"."metrics_rollup"(
  p_metric text default null,
  p_since timestamptz default null,
  p_until timestamptz default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := coalesce(p_since, now() - interval '3 days');
  v_until timestamptz := coalesce(p_until, now());
  v_total integer := 0;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if p_since is null then

    null;
  end if;
  return v_total + "better_supabase"."metrics_rollup_range"(p_metric, v_since, v_until, null);
end;
$$;
revoke execute on function "better_supabase"."metrics_rollup"(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_rollup"(text, timestamptz, timestamptz) to service_role;

-- Whether a metric's history is rolled up in a tenant, for empty states:
-- { metric, rolledUp, oldestRow, oldestPoint, newestPoint, pending }.
create or replace function "better_supabase"."metric_status"(
  p_metric text,
  p_tenant uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row timestamptz;
  v_point timestamptz;
  v_newest timestamptz;
begin
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_status"(text, uuid) from public, anon;
grant execute on function "better_supabase"."metric_status"(text, uuid) to authenticated, service_role;

-- One bucket per grain from [from, until), as { bucket, value, count } and
-- { groups } with group_by. Reads metric_points at a stored grain that
-- divides the requested one, otherwise the table.
create or replace function "better_supabase"."metric_series"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_grain text default 'day',
  p_dims jsonb default '{}'::jsonb,
  p_group_by text default null
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
  v_start timestamptz;
  v_buckets integer;
begin
  if p_grain is null or p_grain <> all (array['hour', 'day', 'week', 'month']::text[]) then
    raise exception 'grain must be hour, day, week or month' using errcode = '22023', hint = 'METRIC_GRAIN_INVALID';
  end if;
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) to authenticated, service_role;

-- The total over [from, until), as { value, count }, from the finest stored
-- grain (whole buckets) or the table.
create or replace function "better_supabase"."metric_value"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_dims jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
begin
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "better_supabase"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- The declared metrics, for pickers and chart labels.
create or replace function "better_supabase"."metric_definitions"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "better_supabase"."metric_definitions"() from public, anon;
grant execute on function "better_supabase"."metric_definitions"() to authenticated, service_role;

create trigger bsb_updated_at before update on "better_supabase"."metric_points"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What metrics declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_metrics"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"metrics","level":3,"operations":{"read":"metrics.read","manage":"metrics.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_metrics"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_metrics"() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block-data metrics
-- @bsb-hash sha256:fcee29fea442efd6e7f2a62cbe985ebe2042e444f6d412430eb8b979ba0fb642
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('metrics', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block metrics@1 managed
-- @bsb-hash sha256:1a9c35e822c52c7cda36627224f403c870e22b5343f5a44668f5db99d932b698
-- Metrics declared with defineMetric over a table (count, sum or avg per time bucket and dimension), rolled up into metric_points or read from the table, with metric_series and metric_value checked against a permission in the tenant.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."metric_points" (
  "tenant_id" uuid not null,
  "metric" text not null,
  "grain" text not null constraint bsb_metric_points_grain_check check ("grain" in ('hour', 'day', 'week', 'month')),
  "bucket_started_at" timestamptz not null,
  "dims" jsonb not null default '{}'::jsonb,
  "value" numeric not null,
  "count" bigint not null,
  "updated_at" timestamptz not null default now(),
  primary key ("tenant_id", "metric", "grain", "bucket_started_at", "dims")
);
alter table "better_supabase"."metric_points" enable row level security;
revoke all on "better_supabase"."metric_points" from public, anon, authenticated;
grant all on "better_supabase"."metric_points" to service_role;
create index metric_points_rollup_idx on "better_supabase"."metric_points" ("metric", "grain", "bucket_started_at");

-- Re-aggregates [since, until) of one metric or all of them, for every tenant
-- or one. Internal: metrics_rollup and metrics_backfill call it.
create or replace function "better_supabase"."metrics_rollup_range"(
  p_metric text,
  p_since timestamptz,
  p_until timestamptz,
  p_tenant uuid default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := p_since;
  v_until timestamptz := p_until;
  v_from timestamptz;
  v_to timestamptz;
  v_rows integer;
  v_total integer := 0;
begin
  if v_since is null or v_until is null or v_until <= v_since then
    return 0;
  end if;

  return v_total;
end;
$$;
revoke execute on function "better_supabase"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) to service_role;

-- Rolls up a metric's history before `before` (default: its oldest stored
-- bucket, or now when it has none) back to its oldest row, in chunks of
-- 30 days, at most max_chunks (default 24) per metric. Returns
-- { rows, complete, metrics: [{ metric, rows, chunks, complete, before }] };
-- call it again with a metric's before until it is complete.
create or replace function "better_supabase"."metrics_backfill"(
  p_metric text default null,
  p_tenant uuid default null,
  p_before timestamptz default null,
  p_max_chunks integer default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_max integer := coalesce(p_max_chunks, 24);
  v_end timestamptz;
  v_oldest timestamptz;
  v_hi timestamptz;
  v_lo timestamptz;
  v_chunks integer;
  v_rows integer;
  v_done boolean;
  v_total integer := 0;
  v_complete boolean := true;
  v_metrics jsonb := '[]'::jsonb;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if v_max < 1 or v_max > 1000 then
    raise exception 'max_chunks is 1 to 1000' using errcode = '22023', hint = 'METRIC_BACKFILL_CHUNKS_INVALID';
  end if;

  return jsonb_build_object('rows', v_total, 'complete', v_complete, 'metrics', v_metrics);
end;
$$;
revoke execute on function "better_supabase"."metrics_backfill"(text, uuid, timestamptz, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_backfill"(text, uuid, timestamptz, integer) to service_role;

-- Re-aggregates the window [since, until), default the last 3 days, so
-- rows that arrive late or change land in their buckets. Run it from cron or
-- a job; metricsSink runs it for the window of each event. Without since, a
-- metric that has no points yet is backfilled first (metrics_backfill).
create or replace function "better_supabase"."metrics_rollup"(
  p_metric text default null,
  p_since timestamptz default null,
  p_until timestamptz default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := coalesce(p_since, now() - interval '3 days');
  v_until timestamptz := coalesce(p_until, now());
  v_total integer := 0;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if p_since is null then

    null;
  end if;
  return v_total + "better_supabase"."metrics_rollup_range"(p_metric, v_since, v_until, null);
end;
$$;
revoke execute on function "better_supabase"."metrics_rollup"(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_rollup"(text, timestamptz, timestamptz) to service_role;

-- Whether a metric's history is rolled up in a tenant, for empty states:
-- { metric, rolledUp, oldestRow, oldestPoint, newestPoint, pending }.
create or replace function "better_supabase"."metric_status"(
  p_metric text,
  p_tenant uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row timestamptz;
  v_point timestamptz;
  v_newest timestamptz;
begin
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_status"(text, uuid) from public, anon;
grant execute on function "better_supabase"."metric_status"(text, uuid) to authenticated, service_role;

-- One bucket per grain from [from, until), as { bucket, value, count } and
-- { groups } with group_by. Reads metric_points at a stored grain that
-- divides the requested one, otherwise the table.
create or replace function "better_supabase"."metric_series"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_grain text default 'day',
  p_dims jsonb default '{}'::jsonb,
  p_group_by text default null
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
  v_start timestamptz;
  v_buckets integer;
begin
  if p_grain is null or p_grain <> all (array['hour', 'day', 'week', 'month']::text[]) then
    raise exception 'grain must be hour, day, week or month' using errcode = '22023', hint = 'METRIC_GRAIN_INVALID';
  end if;
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) to authenticated, service_role;

-- The total over [from, until), as { value, count }, from the finest stored
-- grain (whole buckets) or the table.
create or replace function "better_supabase"."metric_value"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_dims jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
begin
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "better_supabase"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- The declared metrics, for pickers and chart labels.
create or replace function "better_supabase"."metric_definitions"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "better_supabase"."metric_definitions"() from public, anon;
grant execute on function "better_supabase"."metric_definitions"() to authenticated, service_role;

create trigger bsb_updated_at before update on "better_supabase"."metric_points"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What metrics declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_metrics"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"metrics","level":3,"operations":{"read":"metrics.read","manage":"metrics.manage"},"tables":[
  {"name":"better_supabase.metric_points","table":"\"better_supabase\".\"metric_points\"","tenant":"tenant_id","export":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_metrics"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_metrics"() to service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block-data metrics
-- @bsb-hash sha256:fcee29fea442efd6e7f2a62cbe985ebe2042e444f6d412430eb8b979ba0fb642
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('metrics', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block metrics@1 managed
-- @bsb-hash sha256:345bb2f3240b0165c7488fd732d9a70e670c78739d6356c1be89168c8287caf8
-- Metrics declared with defineMetric over a table (count, sum or avg per time bucket and dimension), rolled up into metric_points or read from the table, with metric_series and metric_value checked against a permission in the tenant.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
create table "app_private"."metric_points" (
  "tenant_id" uuid not null,
  "metric" text not null,
  "grain" text not null constraint bsb_metric_points_grain_check check ("grain" in ('hour', 'day', 'week', 'month')),
  "bucket_started_at" timestamptz not null,
  "dims" jsonb not null default '{}'::jsonb,
  "value" numeric not null,
  "count" bigint not null,
  "updated_at" timestamptz not null default now(),
  primary key ("tenant_id", "metric", "grain", "bucket_started_at", "dims")
);
alter table "app_private"."metric_points" enable row level security;
revoke all on "app_private"."metric_points" from public, anon, authenticated;
grant all on "app_private"."metric_points" to service_role;
create index metric_points_rollup_idx on "app_private"."metric_points" ("metric", "grain", "bucket_started_at");

-- Re-aggregates [since, until) of one metric or all of them, for every tenant
-- or one. Internal: metrics_rollup and metrics_backfill call it.
create or replace function "app_private"."metrics_rollup_range"(
  p_metric text,
  p_since timestamptz,
  p_until timestamptz,
  p_tenant uuid default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := p_since;
  v_until timestamptz := p_until;
  v_from timestamptz;
  v_to timestamptz;
  v_rows integer;
  v_total integer := 0;
begin
  if v_since is null or v_until is null or v_until <= v_since then
    return 0;
  end if;

  return v_total;
end;
$$;
revoke execute on function "app_private"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "app_private"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) to service_role;

-- Rolls up a metric's history before `before` (default: its oldest stored
-- bucket, or now when it has none) back to its oldest row, in chunks of
-- 30 days, at most max_chunks (default 24) per metric. Returns
-- { rows, complete, metrics: [{ metric, rows, chunks, complete, before }] };
-- call it again with a metric's before until it is complete.
create or replace function "app_private"."metrics_backfill"(
  p_metric text default null,
  p_tenant uuid default null,
  p_before timestamptz default null,
  p_max_chunks integer default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_max integer := coalesce(p_max_chunks, 24);
  v_end timestamptz;
  v_oldest timestamptz;
  v_hi timestamptz;
  v_lo timestamptz;
  v_chunks integer;
  v_rows integer;
  v_done boolean;
  v_total integer := 0;
  v_complete boolean := true;
  v_metrics jsonb := '[]'::jsonb;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if v_max < 1 or v_max > 1000 then
    raise exception 'max_chunks is 1 to 1000' using errcode = '22023', hint = 'METRIC_BACKFILL_CHUNKS_INVALID';
  end if;

  return jsonb_build_object('rows', v_total, 'complete', v_complete, 'metrics', v_metrics);
end;
$$;
revoke execute on function "app_private"."metrics_backfill"(text, uuid, timestamptz, integer) from public, anon, authenticated;
grant execute on function "app_private"."metrics_backfill"(text, uuid, timestamptz, integer) to service_role;

-- Re-aggregates the window [since, until), default the last 3 days, so
-- rows that arrive late or change land in their buckets. Run it from cron or
-- a job; metricsSink runs it for the window of each event. Without since, a
-- metric that has no points yet is backfilled first (metrics_backfill).
create or replace function "app_private"."metrics_rollup"(
  p_metric text default null,
  p_since timestamptz default null,
  p_until timestamptz default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := coalesce(p_since, now() - interval '3 days');
  v_until timestamptz := coalesce(p_until, now());
  v_total integer := 0;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if p_since is null then

    null;
  end if;
  return v_total + "app_private"."metrics_rollup_range"(p_metric, v_since, v_until, null);
end;
$$;
revoke execute on function "app_private"."metrics_rollup"(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function "app_private"."metrics_rollup"(text, timestamptz, timestamptz) to service_role;

-- Whether a metric's history is rolled up in a tenant, for empty states:
-- { metric, rolledUp, oldestRow, oldestPoint, newestPoint, pending }.
create or replace function "app_private"."metric_status"(
  p_metric text,
  p_tenant uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row timestamptz;
  v_point timestamptz;
  v_newest timestamptz;
begin
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "app_private"."metric_status"(text, uuid) from public, anon;
grant execute on function "app_private"."metric_status"(text, uuid) to authenticated, service_role;

-- One bucket per grain from [from, until), as { bucket, value, count } and
-- { groups } with group_by. Reads metric_points at a stored grain that
-- divides the requested one, otherwise the table.
create or replace function "app_private"."metric_series"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_grain text default 'day',
  p_dims jsonb default '{}'::jsonb,
  p_group_by text default null
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
  v_start timestamptz;
  v_buckets integer;
begin
  if p_grain is null or p_grain <> all (array['hour', 'day', 'week', 'month']::text[]) then
    raise exception 'grain must be hour, day, week or month' using errcode = '22023', hint = 'METRIC_GRAIN_INVALID';
  end if;
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "app_private"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) from public, anon;
grant execute on function "app_private"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) to authenticated, service_role;

-- The total over [from, until), as { value, count }, from the finest stored
-- grain (whole buckets) or the table.
create or replace function "app_private"."metric_value"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_dims jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
begin
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "app_private"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "app_private"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- The declared metrics, for pickers and chart labels.
create or replace function "app_private"."metric_definitions"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "app_private"."metric_definitions"() from public, anon;
grant execute on function "app_private"."metric_definitions"() to authenticated, service_role;

create trigger bsb_updated_at before update on "app_private"."metric_points"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What metrics declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_metrics"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"metrics","level":3,"operations":{"read":"metrics.read","manage":"metrics.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_metrics"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_metrics"() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block-data metrics
-- @bsb-hash sha256:fcee29fea442efd6e7f2a62cbe985ebe2042e444f6d412430eb8b979ba0fb642
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('metrics', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block metrics@1 managed
-- @bsb-hash sha256:d657f7c8684a74f8a4989ffe2bd23bf1ba2f9234f0756f6cc991840aff2cccd2
-- Metrics declared with defineMetric over a table (count, sum or avg per time bucket and dimension), rolled up into metric_points or read from the table, with metric_series and metric_value checked against a permission in the tenant.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."metric_points" (
  "tenant_id" uuid not null,
  "metric" text not null,
  "grain" text not null constraint bsb_metric_points_grain_check check ("grain" in ('hour', 'day', 'week', 'month')),
  "bucket_started_at" timestamptz not null,
  "dims" jsonb not null default '{}'::jsonb,
  "value" numeric not null,
  "count" bigint not null,
  "updated_at" timestamptz not null default now(),
  primary key ("tenant_id", "metric", "grain", "bucket_started_at", "dims")
);
alter table "better_supabase"."metric_points" enable row level security;
revoke all on "better_supabase"."metric_points" from public, anon, authenticated;
grant all on "better_supabase"."metric_points" to service_role;
create index metric_points_rollup_idx on "better_supabase"."metric_points" ("metric", "grain", "bucket_started_at");

-- Re-aggregates [since, until) of one metric or all of them, for every tenant
-- or one. Internal: metrics_rollup and metrics_backfill call it.
create or replace function "better_supabase"."metrics_rollup_range"(
  p_metric text,
  p_since timestamptz,
  p_until timestamptz,
  p_tenant uuid default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := p_since;
  v_until timestamptz := p_until;
  v_from timestamptz;
  v_to timestamptz;
  v_rows integer;
  v_total integer := 0;
begin
  if v_since is null or v_until is null or v_until <= v_since then
    return 0;
  end if;

  return v_total;
end;
$$;
revoke execute on function "better_supabase"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) to service_role;

-- Rolls up a metric's history before `before` (default: its oldest stored
-- bucket, or now when it has none) back to its oldest row, in chunks of
-- 30 days, at most max_chunks (default 24) per metric. Returns
-- { rows, complete, metrics: [{ metric, rows, chunks, complete, before }] };
-- call it again with a metric's before until it is complete.
create or replace function "better_supabase"."metrics_backfill"(
  p_metric text default null,
  p_tenant uuid default null,
  p_before timestamptz default null,
  p_max_chunks integer default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_max integer := coalesce(p_max_chunks, 24);
  v_end timestamptz;
  v_oldest timestamptz;
  v_hi timestamptz;
  v_lo timestamptz;
  v_chunks integer;
  v_rows integer;
  v_done boolean;
  v_total integer := 0;
  v_complete boolean := true;
  v_metrics jsonb := '[]'::jsonb;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if v_max < 1 or v_max > 1000 then
    raise exception 'max_chunks is 1 to 1000' using errcode = '22023', hint = 'METRIC_BACKFILL_CHUNKS_INVALID';
  end if;

  return jsonb_build_object('rows', v_total, 'complete', v_complete, 'metrics', v_metrics);
end;
$$;
revoke execute on function "better_supabase"."metrics_backfill"(text, uuid, timestamptz, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_backfill"(text, uuid, timestamptz, integer) to service_role;

-- Re-aggregates the window [since, until), default the last 3 days, so
-- rows that arrive late or change land in their buckets. Run it from cron or
-- a job; metricsSink runs it for the window of each event. Without since, a
-- metric that has no points yet is backfilled first (metrics_backfill).
create or replace function "better_supabase"."metrics_rollup"(
  p_metric text default null,
  p_since timestamptz default null,
  p_until timestamptz default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := coalesce(p_since, now() - interval '3 days');
  v_until timestamptz := coalesce(p_until, now());
  v_total integer := 0;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if p_since is null then

    null;
  end if;
  return v_total + "better_supabase"."metrics_rollup_range"(p_metric, v_since, v_until, null);
end;
$$;
revoke execute on function "better_supabase"."metrics_rollup"(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_rollup"(text, timestamptz, timestamptz) to service_role;

-- Whether a metric's history is rolled up in a tenant, for empty states:
-- { metric, rolledUp, oldestRow, oldestPoint, newestPoint, pending }.
create or replace function "better_supabase"."metric_status"(
  p_metric text,
  p_tenant uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row timestamptz;
  v_point timestamptz;
  v_newest timestamptz;
begin
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_status"(text, uuid) from public, anon;
grant execute on function "better_supabase"."metric_status"(text, uuid) to authenticated, service_role;

-- One bucket per grain from [from, until), as { bucket, value, count } and
-- { groups } with group_by. Reads metric_points at a stored grain that
-- divides the requested one, otherwise the table.
create or replace function "better_supabase"."metric_series"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_grain text default 'day',
  p_dims jsonb default '{}'::jsonb,
  p_group_by text default null
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
  v_start timestamptz;
  v_buckets integer;
begin
  if p_grain is null or p_grain <> all (array['hour', 'day', 'week', 'month']::text[]) then
    raise exception 'grain must be hour, day, week or month' using errcode = '22023', hint = 'METRIC_GRAIN_INVALID';
  end if;
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) to authenticated, service_role;

-- The total over [from, until), as { value, count }, from the finest stored
-- grain (whole buckets) or the table.
create or replace function "better_supabase"."metric_value"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_dims jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
begin
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "better_supabase"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- The declared metrics, for pickers and chart labels.
create or replace function "better_supabase"."metric_definitions"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "better_supabase"."metric_definitions"() from public, anon;
grant execute on function "better_supabase"."metric_definitions"() to authenticated, service_role;

create trigger bsb_updated_at before update on "better_supabase"."metric_points"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What metrics declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_metrics"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"metrics","level":3,"operations":{"read":"metrics.read","manage":"metrics.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_metrics"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_metrics"() to service_role;

-- blocks.metrics.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."metrics_rollup_range"(p_metric text, p_since timestamptz, p_until timestamptz, p_tenant uuid default null)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."metrics_rollup_range"($1, $2, $3, $4) $$;
revoke execute on function "api"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "api"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) to service_role;

create or replace function "api"."metrics_backfill"(p_metric text default null, p_tenant uuid default null, p_before timestamptz default null, p_max_chunks integer default null)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."metrics_backfill"($1, $2, $3, $4) $$;
revoke execute on function "api"."metrics_backfill"(text, uuid, timestamptz, integer) from public, anon, authenticated;
grant execute on function "api"."metrics_backfill"(text, uuid, timestamptz, integer) to service_role;

create or replace function "api"."metrics_rollup"(p_metric text default null, p_since timestamptz default null, p_until timestamptz default null)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."metrics_rollup"($1, $2, $3) $$;
revoke execute on function "api"."metrics_rollup"(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function "api"."metrics_rollup"(text, timestamptz, timestamptz) to service_role;

create or replace function "api"."metric_status"(p_metric text, p_tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."metric_status"($1, $2) $$;
revoke execute on function "api"."metric_status"(text, uuid) from public, anon;
grant execute on function "api"."metric_status"(text, uuid) to authenticated, service_role;

create or replace function "api"."metric_series"(p_metric text, p_tenant uuid, p_from timestamptz, p_until timestamptz, p_grain text default 'day', p_dims jsonb default '{}'::jsonb, p_group_by text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."metric_series"($1, $2, $3, $4, $5, $6, $7) $$;
revoke execute on function "api"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) from public, anon;
grant execute on function "api"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) to authenticated, service_role;

create or replace function "api"."metric_value"(p_metric text, p_tenant uuid, p_from timestamptz, p_until timestamptz, p_dims jsonb default '{}'::jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."metric_value"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "api"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) to authenticated, service_role;

create or replace function "api"."metric_definitions"()
returns jsonb
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."metric_definitions"() $$;
revoke execute on function "api"."metric_definitions"() from public, anon;
grant execute on function "api"."metric_definitions"() to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block-data metrics
-- @bsb-hash sha256:fcee29fea442efd6e7f2a62cbe985ebe2042e444f6d412430eb8b979ba0fb642
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('metrics', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block metrics@1 managed
-- @bsb-hash sha256:ac9cbfba0ffce05409c1753d2e0895b064ef30c59775d89a1b2ac65914e2411e
-- Metrics declared with defineMetric over a table (count, sum or avg per time bucket and dimension), rolled up into metric_points or read from the table, with metric_series and metric_value checked against a permission in the tenant.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- better_supabase.metric_points is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."metric_points" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."metric_points" add column if not exists "metric" text;
alter table "better_supabase"."metric_points" add column if not exists "grain" text constraint bsb_metric_points_grain_check check ("grain" in ('hour', 'day', 'week', 'month'));
alter table "better_supabase"."metric_points" add column if not exists "bucket_started_at" timestamptz;
alter table "better_supabase"."metric_points" add column if not exists "dims" jsonb not null default '{}'::jsonb;
alter table "better_supabase"."metric_points" add column if not exists "value" numeric;
alter table "better_supabase"."metric_points" add column if not exists "count" bigint;
alter table "better_supabase"."metric_points" add column if not exists "updated_at" timestamptz not null default now();
alter table "better_supabase"."metric_points" enable row level security;
grant all on "better_supabase"."metric_points" to service_role;
create index if not exists metric_points_rollup_idx on "better_supabase"."metric_points" ("metric", "grain", "bucket_started_at");

-- Re-aggregates [since, until) of one metric or all of them, for every tenant
-- or one. Internal: metrics_rollup and metrics_backfill call it.
create or replace function "better_supabase"."metrics_rollup_range"(
  p_metric text,
  p_since timestamptz,
  p_until timestamptz,
  p_tenant uuid default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := p_since;
  v_until timestamptz := p_until;
  v_from timestamptz;
  v_to timestamptz;
  v_rows integer;
  v_total integer := 0;
begin
  if v_since is null or v_until is null or v_until <= v_since then
    return 0;
  end if;

  return v_total;
end;
$$;
revoke execute on function "better_supabase"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) to service_role;

-- Rolls up a metric's history before `before` (default: its oldest stored
-- bucket, or now when it has none) back to its oldest row, in chunks of
-- 30 days, at most max_chunks (default 24) per metric. Returns
-- { rows, complete, metrics: [{ metric, rows, chunks, complete, before }] };
-- call it again with a metric's before until it is complete.
create or replace function "better_supabase"."metrics_backfill"(
  p_metric text default null,
  p_tenant uuid default null,
  p_before timestamptz default null,
  p_max_chunks integer default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_max integer := coalesce(p_max_chunks, 24);
  v_end timestamptz;
  v_oldest timestamptz;
  v_hi timestamptz;
  v_lo timestamptz;
  v_chunks integer;
  v_rows integer;
  v_done boolean;
  v_total integer := 0;
  v_complete boolean := true;
  v_metrics jsonb := '[]'::jsonb;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if v_max < 1 or v_max > 1000 then
    raise exception 'max_chunks is 1 to 1000' using errcode = '22023', hint = 'METRIC_BACKFILL_CHUNKS_INVALID';
  end if;

  return jsonb_build_object('rows', v_total, 'complete', v_complete, 'metrics', v_metrics);
end;
$$;
revoke execute on function "better_supabase"."metrics_backfill"(text, uuid, timestamptz, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_backfill"(text, uuid, timestamptz, integer) to service_role;

-- Re-aggregates the window [since, until), default the last 3 days, so
-- rows that arrive late or change land in their buckets. Run it from cron or
-- a job; metricsSink runs it for the window of each event. Without since, a
-- metric that has no points yet is backfilled first (metrics_backfill).
create or replace function "better_supabase"."metrics_rollup"(
  p_metric text default null,
  p_since timestamptz default null,
  p_until timestamptz default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := coalesce(p_since, now() - interval '3 days');
  v_until timestamptz := coalesce(p_until, now());
  v_total integer := 0;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if p_since is null then

    null;
  end if;
  return v_total + "better_supabase"."metrics_rollup_range"(p_metric, v_since, v_until, null);
end;
$$;
revoke execute on function "better_supabase"."metrics_rollup"(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_rollup"(text, timestamptz, timestamptz) to service_role;

-- Whether a metric's history is rolled up in a tenant, for empty states:
-- { metric, rolledUp, oldestRow, oldestPoint, newestPoint, pending }.
create or replace function "better_supabase"."metric_status"(
  p_metric text,
  p_tenant uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row timestamptz;
  v_point timestamptz;
  v_newest timestamptz;
begin
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_status"(text, uuid) from public, anon;
grant execute on function "better_supabase"."metric_status"(text, uuid) to authenticated, service_role;

-- One bucket per grain from [from, until), as { bucket, value, count } and
-- { groups } with group_by. Reads metric_points at a stored grain that
-- divides the requested one, otherwise the table.
create or replace function "better_supabase"."metric_series"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_grain text default 'day',
  p_dims jsonb default '{}'::jsonb,
  p_group_by text default null
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
  v_start timestamptz;
  v_buckets integer;
begin
  if p_grain is null or p_grain <> all (array['hour', 'day', 'week', 'month']::text[]) then
    raise exception 'grain must be hour, day, week or month' using errcode = '22023', hint = 'METRIC_GRAIN_INVALID';
  end if;
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) to authenticated, service_role;

-- The total over [from, until), as { value, count }, from the finest stored
-- grain (whole buckets) or the table.
create or replace function "better_supabase"."metric_value"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_dims jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
begin
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "better_supabase"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- The declared metrics, for pickers and chart labels.
create or replace function "better_supabase"."metric_definitions"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "better_supabase"."metric_definitions"() from public, anon;
grant execute on function "better_supabase"."metric_definitions"() to authenticated, service_role;

create trigger bsb_updated_at before update on "better_supabase"."metric_points"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What metrics declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_metrics"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"metrics","level":3,"operations":{"read":"metrics.read","manage":"metrics.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_metrics"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_metrics"() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block-data metrics
-- @bsb-hash sha256:fcee29fea442efd6e7f2a62cbe985ebe2042e444f6d412430eb8b979ba0fb642
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('metrics', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block metrics@1 managed
-- @bsb-hash sha256:3ce8581c402ff0cd210b2e69b5b8ef858eb4f1f69dbee0f698be61c0ccee4a16
-- Metrics declared with defineMetric over a table (count, sum or avg per time bucket and dimension), rolled up into metric_points or read from the table, with metric_series and metric_value checked against a permission in the tenant.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."metric_points" (
  "org_id" uuid not null,
  "metric" text not null,
  "grain" text not null constraint bsb_metric_points_grain_check check ("grain" in ('hour', 'day', 'week', 'month')),
  "bucket_started_at" timestamptz not null,
  "dims" jsonb not null default '{}'::jsonb,
  "value" numeric not null,
  "count" bigint not null,
  "updated_at" timestamptz not null default now(),
  primary key ("org_id", "metric", "grain", "bucket_started_at", "dims")
);
alter table "better_supabase"."metric_points" enable row level security;
revoke all on "better_supabase"."metric_points" from public, anon, authenticated;
grant all on "better_supabase"."metric_points" to service_role;
create index metric_points_rollup_idx on "better_supabase"."metric_points" ("metric", "grain", "bucket_started_at");

-- Re-aggregates [since, until) of one metric or all of them, for every tenant
-- or one. Internal: metrics_rollup and metrics_backfill call it.
create or replace function "better_supabase"."metrics_rollup_range"(
  p_metric text,
  p_since timestamptz,
  p_until timestamptz,
  p_tenant uuid default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := p_since;
  v_until timestamptz := p_until;
  v_from timestamptz;
  v_to timestamptz;
  v_rows integer;
  v_total integer := 0;
begin
  if v_since is null or v_until is null or v_until <= v_since then
    return 0;
  end if;

  return v_total;
end;
$$;
revoke execute on function "better_supabase"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_rollup_range"(text, timestamptz, timestamptz, uuid) to service_role;

-- Rolls up a metric's history before `before` (default: its oldest stored
-- bucket, or now when it has none) back to its oldest row, in chunks of
-- 30 days, at most max_chunks (default 24) per metric. Returns
-- { rows, complete, metrics: [{ metric, rows, chunks, complete, before }] };
-- call it again with a metric's before until it is complete.
create or replace function "better_supabase"."metrics_backfill"(
  p_metric text default null,
  p_tenant uuid default null,
  p_before timestamptz default null,
  p_max_chunks integer default null
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_max integer := coalesce(p_max_chunks, 24);
  v_end timestamptz;
  v_oldest timestamptz;
  v_hi timestamptz;
  v_lo timestamptz;
  v_chunks integer;
  v_rows integer;
  v_done boolean;
  v_total integer := 0;
  v_complete boolean := true;
  v_metrics jsonb := '[]'::jsonb;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if v_max < 1 or v_max > 1000 then
    raise exception 'max_chunks is 1 to 1000' using errcode = '22023', hint = 'METRIC_BACKFILL_CHUNKS_INVALID';
  end if;

  return jsonb_build_object('rows', v_total, 'complete', v_complete, 'metrics', v_metrics);
end;
$$;
revoke execute on function "better_supabase"."metrics_backfill"(text, uuid, timestamptz, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_backfill"(text, uuid, timestamptz, integer) to service_role;

-- Re-aggregates the window [since, until), default the last 3 days, so
-- rows that arrive late or change land in their buckets. Run it from cron or
-- a job; metricsSink runs it for the window of each event. Without since, a
-- metric that has no points yet is backfilled first (metrics_backfill).
create or replace function "better_supabase"."metrics_rollup"(
  p_metric text default null,
  p_since timestamptz default null,
  p_until timestamptz default null
) returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_since timestamptz := coalesce(p_since, now() - interval '3 days');
  v_until timestamptz := coalesce(p_until, now());
  v_total integer := 0;
begin
  if p_metric is not null and p_metric <> all (array[]::text[]) then
    raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
  end if;
  if p_since is null then

    null;
  end if;
  return v_total + "better_supabase"."metrics_rollup_range"(p_metric, v_since, v_until, null);
end;
$$;
revoke execute on function "better_supabase"."metrics_rollup"(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function "better_supabase"."metrics_rollup"(text, timestamptz, timestamptz) to service_role;

-- Whether a metric's history is rolled up in a tenant, for empty states:
-- { metric, rolledUp, oldestRow, oldestPoint, newestPoint, pending }.
create or replace function "better_supabase"."metric_status"(
  p_metric text,
  p_tenant uuid
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_row timestamptz;
  v_point timestamptz;
  v_newest timestamptz;
begin
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_status"(text, uuid) from public, anon;
grant execute on function "better_supabase"."metric_status"(text, uuid) to authenticated, service_role;

-- One bucket per grain from [from, until), as { bucket, value, count } and
-- { groups } with group_by. Reads metric_points at a stored grain that
-- divides the requested one, otherwise the table.
create or replace function "better_supabase"."metric_series"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_grain text default 'day',
  p_dims jsonb default '{}'::jsonb,
  p_group_by text default null
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
  v_start timestamptz;
  v_buckets integer;
begin
  if p_grain is null or p_grain <> all (array['hour', 'day', 'week', 'month']::text[]) then
    raise exception 'grain must be hour, day, week or month' using errcode = '22023', hint = 'METRIC_GRAIN_INVALID';
  end if;
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."metric_series"(text, uuid, timestamptz, timestamptz, text, jsonb, text) to authenticated, service_role;

-- The total over [from, until), as { value, count }, from the finest stored
-- grain (whole buckets) or the table.
create or replace function "better_supabase"."metric_value"(
  p_metric text,
  p_tenant uuid,
  p_from timestamptz,
  p_until timestamptz,
  p_dims jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_source text;
begin
  if p_from is null or p_until is null or p_until <= p_from then
    raise exception 'the range needs a start before its end' using errcode = '22023', hint = 'METRIC_RANGE_INVALID';
  end if;
  raise exception 'no metric has this key' using errcode = '22023', hint = 'METRIC_UNKNOWN';
end;
$$;
revoke execute on function "better_supabase"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) from public, anon;
grant execute on function "better_supabase"."metric_value"(text, uuid, timestamptz, timestamptz, jsonb) to authenticated, service_role;

-- The declared metrics, for pickers and chart labels.
create or replace function "better_supabase"."metric_definitions"()
returns jsonb
language sql
immutable
set search_path = ''
as $$ select '[]'::jsonb $$;
revoke execute on function "better_supabase"."metric_definitions"() from public, anon;
grant execute on function "better_supabase"."metric_definitions"() to authenticated, service_role;

create trigger bsb_updated_at before update on "better_supabase"."metric_points"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What metrics declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_metrics"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"metrics","level":3,"operations":{"read":"metrics.read","manage":"metrics.manage"}}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_metrics"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_metrics"() to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_071_metrics.sql
-- better-supabase module: metrics
-- @bsb-block-data metrics
-- @bsb-hash sha256:fcee29fea442efd6e7f2a62cbe985ebe2042e444f6d412430eb8b979ba0fb642
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('metrics', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
