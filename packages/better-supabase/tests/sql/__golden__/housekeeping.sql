-- ==== alone: schema supabase/schemas/900_better_supabase_176_housekeeping.sql
-- better-supabase module: housekeeping
-- @bsb-block housekeeping@2 managed
-- @bsb-hash sha256:31371c4635937ac17eb56316c1a34b0f040c8d9c43db70ed2edfedfd55bc2bd7
-- One dispatcher for the recurring cleanups the installed blocks contribute (purges, expiries), plus its own purge of pg_cron's run log and of revoked refresh tokens and ended sessions in Auth: maintenance() runs each due job and records its outcome, and maintenance_schedule() registers it with pg_cron.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- One row per job the dispatcher ran: when, with what result, and how often.
create table "better_supabase"."maintenance_state" (
  "job" text primary key,
  "last_run_at" timestamptz,
  "last_status" text constraint bsb_maintenance_state_last_status_check check ("last_status" in ('ok', 'error')),
  "last_result" jsonb,
  "last_error" text,
  "runs" bigint not null default 0
);
alter table "better_supabase"."maintenance_state" enable row level security;
revoke all on "better_supabase"."maintenance_state" from public, anon, authenticated;
grant all on "better_supabase"."maintenance_state" to service_role;

-- The jobs the installed blocks contribute, with when each last ran and
-- whether it is due. Rendered from the blocks' `housekeeping` contributions.
create or replace view "better_supabase"."maintenance_jobs" with (security_invoker = true) as
  select j.job, j.fn as function, j.every_interval as every,
  s."last_run_at" as last_run_at, s."last_status" as last_status, s."last_error" as last_error,
  coalesce(s."runs", 0) as runs,
  (s."last_run_at" is null or s."last_run_at" + j.every_interval <= now()) as due
from (values
    ('prune_auth_tables', 'better_supabase.prune_auth_tables', interval '1 hour'),
    ('purge_cron_run_details', 'better_supabase.purge_cron_run_details', interval '1 hour')
  ) j (job, fn, every_interval)
left join "better_supabase"."maintenance_state" s on s."job" = j.job;
revoke all on "better_supabase"."maintenance_jobs" from public, anon, authenticated;
grant select on "better_supabase"."maintenance_jobs" to service_role;

-- Runs every due job (or the one named, whether due or not, when job_name is set;
-- force_run runs due-or-not jobs) and records each outcome. One failing job never
-- stops the rest. Returns [{ job, status, result | error }]. Overlapping calls
-- skip: the second returns an empty list.
create or replace function "better_supabase"."maintenance"(job_name text default null, force_run boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
  v_result jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtext('better_supabase.maintenance')) then
    return v_out;
  end if;
  for v_job in
    select j.job, j.function from "better_supabase"."maintenance_jobs" j
    where (maintenance.job_name is null and (maintenance.force_run or j.due)) or j.job = maintenance.job_name
    order by j.job
  loop
    begin
      execute pg_catalog.format('select pg_catalog.to_jsonb(%s())', v_job.function) into v_result;
      insert into "better_supabase"."maintenance_state" ("job", "last_run_at", "last_status", "last_result", "last_error", "runs")
      values (v_job.job, now(), 'ok', v_result, null, 1)
      on conflict ("job") do update set "last_run_at" = now(), "last_status" = 'ok',
        "last_result" = excluded."last_result", "last_error" = null, "runs" = "better_supabase"."maintenance_state"."runs" + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'ok', 'result', v_result));
    exception when others then
      insert into "better_supabase"."maintenance_state" ("job", "last_run_at", "last_status", "last_result", "last_error", "runs")
      values (v_job.job, now(), 'error', null, sqlerrm, 1)
      on conflict ("job") do update set "last_run_at" = now(), "last_status" = 'error',
        "last_result" = null, "last_error" = excluded."last_error", "runs" = "better_supabase"."maintenance_state"."runs" + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'error', 'error', sqlerrm));
    end;
  end loop;
  return v_out;
end;
$$;

-- Registers one pg_cron job that calls maintenance(), and returns 'pg_cron',
-- or returns 'none' when pg_cron isn't installed so the app can call
-- maintenance() from its own scheduler (a cron route, the queue worker).
create or replace function "better_supabase"."maintenance_schedule"(cron_schedule text default '*/5 * * * *')
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
begin
  if v_schedule is null then
    return 'none';
  end if;
  execute pg_catalog.format('select cron.schedule(%L, %L, %L)', 'better-supabase-maintenance', maintenance_schedule.cron_schedule, 'select "better_supabase"."maintenance"()');
  return 'pg_cron';
end;
$$;

-- Which scheduler runs maintenance(): 'pg_cron' when the job is registered,
-- else 'none'. A 'none' answer with due jobs means nothing is running them.
create or replace function "better_supabase"."maintenance_scheduler"()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
  v_found boolean := false;
begin
  if v_jobs is not null then
    execute pg_catalog.format('select exists (select 1 from %s where jobname = ''better-supabase-maintenance'')', v_jobs) into v_found;
  end if;
  return case when v_found then 'pg_cron' else 'none' end;
end;
$$;

-- Deletes up to batch pg_cron run log rows that ended before older_than, and
-- returns how many. Returns 0 when pg_cron isn't installed. Security invoker:
-- maintenance(), which is security definer, runs it with the owner's rights.
create or replace function better_supabase.purge_cron_run_details(
  older_than interval default '7 days',
  batch integer default 10000
)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_details regclass := pg_catalog.to_regclass('cron.job_run_details');
  v_purged integer := 0;
begin
  if v_details is null then
    return 0;
  end if;
  execute pg_catalog.format(
    'with purged as (delete from %1$s where runid in (select d.runid from %1$s d where d.end_time < now() - $1 order by d.runid limit $2) returning 1) select count(*)::integer from purged',
    v_details
  ) into v_purged using purge_cron_run_details.older_than, greatest(purge_cron_run_details.batch, 1);
  return v_purged;
end;
$$;

-- Prunes what Auth leaves behind, up to batch rows per table, and returns the
-- counts: refresh tokens revoked (rotated) longer than refresh_tokens_older_than
-- ago, sessions whose time box (not_after) ended longer than sessions_older_than
-- ago, and, only when audit_log_older_than is set, Auth's audit log entries
-- older than that. Its default comes from the authAuditLogRetention option and
-- is what the hourly job uses; null keeps the audit log. A live session and
-- its current refresh token are never touched. Auth keeps no retention for these tables (supabase/auth#2999 for
-- the audit log); remove a branch once Auth prunes that table itself.
-- Security invoker, like purge_cron_run_details. Self-hosted Auth
-- with GOTRUE_DB_CLEANUP_ENABLED does the first two itself; running both is
-- harmless.
create or replace function better_supabase.prune_auth_tables(
  refresh_tokens_older_than interval default '1 day',
  sessions_older_than interval default '3 days',
  audit_log_older_than interval default null,
  batch integer default 10000
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_batch integer := greatest(prune_auth_tables.batch, 1);
  v_tokens integer := 0;
  v_sessions integer := 0;
  v_audit integer := 0;
begin
  if pg_catalog.to_regclass('auth.refresh_tokens') is not null then
    with pruned as (
      delete from auth.refresh_tokens t
      where t.id in (
        select r.id from auth.refresh_tokens r
        where r.revoked and r.updated_at < now() - prune_auth_tables.refresh_tokens_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_tokens from pruned;
  end if;
  if pg_catalog.to_regclass('auth.sessions') is not null then
    with pruned as (
      delete from auth.sessions s
      where s.id in (
        select e.id from auth.sessions e
        where e.not_after < now() - prune_auth_tables.sessions_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_sessions from pruned;
  end if;
  if prune_auth_tables.audit_log_older_than is not null
    and pg_catalog.to_regclass('auth.audit_log_entries') is not null then
    with pruned as (
      delete from auth.audit_log_entries a
      where a.id in (
        select l.id from auth.audit_log_entries l
        where l.created_at < now() - prune_auth_tables.audit_log_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_audit from pruned;
  end if;
  return pg_catalog.jsonb_build_object(
    'refreshTokens', v_tokens,
    'sessions', v_sessions,
    'auditLogEntries', v_audit
  );
end;
$$;

revoke execute on function better_supabase.purge_cron_run_details(interval, integer) from public, anon, authenticated;
grant execute on function better_supabase.purge_cron_run_details(interval, integer) to service_role;
revoke execute on function better_supabase.prune_auth_tables(interval, interval, interval, integer) from public, anon, authenticated;
grant execute on function better_supabase.prune_auth_tables(interval, interval, interval, integer) to service_role;
revoke execute on function better_supabase.maintenance(text, boolean) from public, anon, authenticated;
grant execute on function better_supabase.maintenance(text, boolean) to service_role;
revoke execute on function better_supabase.maintenance_schedule(text) from public, anon, authenticated;
grant execute on function better_supabase.maintenance_schedule(text) to service_role;
revoke execute on function better_supabase.maintenance_scheduler() from public, anon, authenticated;
grant execute on function better_supabase.maintenance_scheduler() to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_176_housekeeping.sql
-- better-supabase module: housekeeping
-- @bsb-block-data housekeeping
-- @bsb-hash sha256:14cd1f8a7fca6af2375fa9666e3ad239e797dfd7cf1b2f9fb568dfe0494eab6f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('housekeeping', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_176_housekeeping.sql
-- better-supabase module: housekeeping
-- @bsb-block housekeeping@2 managed
-- @bsb-hash sha256:320305fbb77786fbf8e92851f0875d9ebded8b58043054944ac7eb7fe40bea7b
-- One dispatcher for the recurring cleanups the installed blocks contribute (purges, expiries), plus its own purge of pg_cron's run log and of revoked refresh tokens and ended sessions in Auth: maintenance() runs each due job and records its outcome, and maintenance_schedule() registers it with pg_cron.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- One row per job the dispatcher ran: when, with what result, and how often.
create table "better_supabase"."maintenance_state" (
  "job" text primary key,
  "last_run_at" timestamptz,
  "last_status" text constraint bsb_maintenance_state_last_status_check check ("last_status" in ('ok', 'error')),
  "last_result" jsonb,
  "last_error" text,
  "runs" bigint not null default 0
);
alter table "better_supabase"."maintenance_state" enable row level security;
revoke all on "better_supabase"."maintenance_state" from public, anon, authenticated;
grant all on "better_supabase"."maintenance_state" to service_role;

-- The jobs the installed blocks contribute, with when each last ran and
-- whether it is due. Rendered from the blocks' `housekeeping` contributions.
create or replace view "better_supabase"."maintenance_jobs" with (security_invoker = true) as
  select j.job, j.fn as function, j.every_interval as every,
  s."last_run_at" as last_run_at, s."last_status" as last_status, s."last_error" as last_error,
  coalesce(s."runs", 0) as runs,
  (s."last_run_at" is null or s."last_run_at" + j.every_interval <= now()) as due
from (values
    ('bill_due_rentals', '"better_supabase"."bill_due_rentals"', interval '1 hour'),
    ('digest_run', '"better_supabase"."run_notification_digests"', interval '1 hour'),
    ('expire_approvals', '"better_supabase"."expire_approvals"', interval '15 minutes'),
    ('expire_support_sessions', '"better_supabase"."expire_support_sessions"', interval '5 minutes'),
    ('expire_task_claims', '"better_supabase"."expire_task_claims"', interval '1 minute'),
    ('import_chunks', '"better_supabase"."import_chunk_maintenance"', interval '1 hour'),
    ('prune_auth_tables', 'better_supabase.prune_auth_tables', interval '1 hour'),
    ('purge_chat_state', '"better_supabase"."purge_chat_state"', interval '15 minutes'),
    ('purge_cron_run_details', 'better_supabase.purge_cron_run_details', interval '1 hour'),
    ('purge_expired_trash', '"better_supabase"."purge_expired_trash"', interval '1 day'),
    ('purge_idempotency_keys', 'better_supabase.purge_idempotency_keys', interval '1 hour'),
    ('purge_rate_limits', 'better_supabase.purge_rate_limits', interval '15 minutes'),
    ('purge_usage_events', '"better_supabase"."purge_usage_events"', interval '1 day'),
    ('purge_webhook_deliveries', '"better_supabase"."purge_webhook_deliveries"', interval '1 day'),
    ('purge_webhooks', 'better_supabase.purge_webhooks', interval '1 day'),
    ('roll_iterations', '"better_supabase"."roll_iterations"', interval '1 day'),
    ('send_approval_digest', '"better_supabase"."send_approval_digest"', interval '1 day'),
    ('sweep_expired_usage_leases', '"better_supabase"."sweep_expired_usage_leases"', interval '5 minutes')
  ) j (job, fn, every_interval)
left join "better_supabase"."maintenance_state" s on s."job" = j.job;
revoke all on "better_supabase"."maintenance_jobs" from public, anon, authenticated;
grant select on "better_supabase"."maintenance_jobs" to service_role;

-- Runs every due job (or the one named, whether due or not, when job_name is set;
-- force_run runs due-or-not jobs) and records each outcome. One failing job never
-- stops the rest. Returns [{ job, status, result | error }]. Overlapping calls
-- skip: the second returns an empty list.
create or replace function "better_supabase"."maintenance"(job_name text default null, force_run boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
  v_result jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtext('better_supabase.maintenance')) then
    return v_out;
  end if;
  for v_job in
    select j.job, j.function from "better_supabase"."maintenance_jobs" j
    where (maintenance.job_name is null and (maintenance.force_run or j.due)) or j.job = maintenance.job_name
    order by j.job
  loop
    begin
      execute pg_catalog.format('select pg_catalog.to_jsonb(%s())', v_job.function) into v_result;
      insert into "better_supabase"."maintenance_state" ("job", "last_run_at", "last_status", "last_result", "last_error", "runs")
      values (v_job.job, now(), 'ok', v_result, null, 1)
      on conflict ("job") do update set "last_run_at" = now(), "last_status" = 'ok',
        "last_result" = excluded."last_result", "last_error" = null, "runs" = "better_supabase"."maintenance_state"."runs" + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'ok', 'result', v_result));
    exception when others then
      insert into "better_supabase"."maintenance_state" ("job", "last_run_at", "last_status", "last_result", "last_error", "runs")
      values (v_job.job, now(), 'error', null, sqlerrm, 1)
      on conflict ("job") do update set "last_run_at" = now(), "last_status" = 'error',
        "last_result" = null, "last_error" = excluded."last_error", "runs" = "better_supabase"."maintenance_state"."runs" + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'error', 'error', sqlerrm));
    end;
  end loop;
  return v_out;
end;
$$;

-- Registers one pg_cron job that calls maintenance(), and returns 'pg_cron',
-- or returns 'none' when pg_cron isn't installed so the app can call
-- maintenance() from its own scheduler (a cron route, the queue worker).
create or replace function "better_supabase"."maintenance_schedule"(cron_schedule text default '*/5 * * * *')
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
begin
  if v_schedule is null then
    return 'none';
  end if;
  execute pg_catalog.format('select cron.schedule(%L, %L, %L)', 'better-supabase-maintenance', maintenance_schedule.cron_schedule, 'select "better_supabase"."maintenance"()');
  return 'pg_cron';
end;
$$;

-- Which scheduler runs maintenance(): 'pg_cron' when the job is registered,
-- else 'none'. A 'none' answer with due jobs means nothing is running them.
create or replace function "better_supabase"."maintenance_scheduler"()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
  v_found boolean := false;
begin
  if v_jobs is not null then
    execute pg_catalog.format('select exists (select 1 from %s where jobname = ''better-supabase-maintenance'')', v_jobs) into v_found;
  end if;
  return case when v_found then 'pg_cron' else 'none' end;
end;
$$;

-- Deletes up to batch pg_cron run log rows that ended before older_than, and
-- returns how many. Returns 0 when pg_cron isn't installed. Security invoker:
-- maintenance(), which is security definer, runs it with the owner's rights.
create or replace function better_supabase.purge_cron_run_details(
  older_than interval default '7 days',
  batch integer default 10000
)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_details regclass := pg_catalog.to_regclass('cron.job_run_details');
  v_purged integer := 0;
begin
  if v_details is null then
    return 0;
  end if;
  execute pg_catalog.format(
    'with purged as (delete from %1$s where runid in (select d.runid from %1$s d where d.end_time < now() - $1 order by d.runid limit $2) returning 1) select count(*)::integer from purged',
    v_details
  ) into v_purged using purge_cron_run_details.older_than, greatest(purge_cron_run_details.batch, 1);
  return v_purged;
end;
$$;

-- Prunes what Auth leaves behind, up to batch rows per table, and returns the
-- counts: refresh tokens revoked (rotated) longer than refresh_tokens_older_than
-- ago, sessions whose time box (not_after) ended longer than sessions_older_than
-- ago, and, only when audit_log_older_than is set, Auth's audit log entries
-- older than that. Its default comes from the authAuditLogRetention option and
-- is what the hourly job uses; null keeps the audit log. A live session and
-- its current refresh token are never touched. Auth keeps no retention for these tables (supabase/auth#2999 for
-- the audit log); remove a branch once Auth prunes that table itself.
-- Security invoker, like purge_cron_run_details. Self-hosted Auth
-- with GOTRUE_DB_CLEANUP_ENABLED does the first two itself; running both is
-- harmless.
create or replace function better_supabase.prune_auth_tables(
  refresh_tokens_older_than interval default '1 day',
  sessions_older_than interval default '3 days',
  audit_log_older_than interval default null,
  batch integer default 10000
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_batch integer := greatest(prune_auth_tables.batch, 1);
  v_tokens integer := 0;
  v_sessions integer := 0;
  v_audit integer := 0;
begin
  if pg_catalog.to_regclass('auth.refresh_tokens') is not null then
    with pruned as (
      delete from auth.refresh_tokens t
      where t.id in (
        select r.id from auth.refresh_tokens r
        where r.revoked and r.updated_at < now() - prune_auth_tables.refresh_tokens_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_tokens from pruned;
  end if;
  if pg_catalog.to_regclass('auth.sessions') is not null then
    with pruned as (
      delete from auth.sessions s
      where s.id in (
        select e.id from auth.sessions e
        where e.not_after < now() - prune_auth_tables.sessions_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_sessions from pruned;
  end if;
  if prune_auth_tables.audit_log_older_than is not null
    and pg_catalog.to_regclass('auth.audit_log_entries') is not null then
    with pruned as (
      delete from auth.audit_log_entries a
      where a.id in (
        select l.id from auth.audit_log_entries l
        where l.created_at < now() - prune_auth_tables.audit_log_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_audit from pruned;
  end if;
  return pg_catalog.jsonb_build_object(
    'refreshTokens', v_tokens,
    'sessions', v_sessions,
    'auditLogEntries', v_audit
  );
end;
$$;

revoke execute on function better_supabase.purge_cron_run_details(interval, integer) from public, anon, authenticated;
grant execute on function better_supabase.purge_cron_run_details(interval, integer) to service_role;
revoke execute on function better_supabase.prune_auth_tables(interval, interval, interval, integer) from public, anon, authenticated;
grant execute on function better_supabase.prune_auth_tables(interval, interval, interval, integer) to service_role;
revoke execute on function better_supabase.maintenance(text, boolean) from public, anon, authenticated;
grant execute on function better_supabase.maintenance(text, boolean) to service_role;
revoke execute on function better_supabase.maintenance_schedule(text) from public, anon, authenticated;
grant execute on function better_supabase.maintenance_schedule(text) to service_role;
revoke execute on function better_supabase.maintenance_scheduler() from public, anon, authenticated;
grant execute on function better_supabase.maintenance_scheduler() to service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_176_housekeeping.sql
-- better-supabase module: housekeeping
-- @bsb-block-data housekeeping
-- @bsb-hash sha256:14cd1f8a7fca6af2375fa9666e3ad239e797dfd7cf1b2f9fb568dfe0494eab6f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('housekeeping', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_176_housekeeping.sql
-- better-supabase module: housekeeping
-- @bsb-block housekeeping@2 managed
-- @bsb-hash sha256:adaef5a47ec325b52b1604d7a91e90f490e7b17acc5a74a437e2b5c98dfb345c
-- One dispatcher for the recurring cleanups the installed blocks contribute (purges, expiries), plus its own purge of pg_cron's run log and of revoked refresh tokens and ended sessions in Auth: maintenance() runs each due job and records its outcome, and maintenance_schedule() registers it with pg_cron.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;

-- One row per job the dispatcher ran: when, with what result, and how often.
create table "app_private"."maintenance_state" (
  "job" text primary key,
  "last_run_at" timestamptz,
  "last_status" text constraint bsb_maintenance_state_last_status_check check ("last_status" in ('ok', 'error')),
  "last_result" jsonb,
  "last_error" text,
  "runs" bigint not null default 0
);
alter table "app_private"."maintenance_state" enable row level security;
revoke all on "app_private"."maintenance_state" from public, anon, authenticated;
grant all on "app_private"."maintenance_state" to service_role;

-- The jobs the installed blocks contribute, with when each last ran and
-- whether it is due. Rendered from the blocks' `housekeeping` contributions.
create or replace view "app_private"."maintenance_jobs" with (security_invoker = true) as
  select j.job, j.fn as function, j.every_interval as every,
  s."last_run_at" as last_run_at, s."last_status" as last_status, s."last_error" as last_error,
  coalesce(s."runs", 0) as runs,
  (s."last_run_at" is null or s."last_run_at" + j.every_interval <= now()) as due
from (values
    ('prune_auth_tables', 'better_supabase.prune_auth_tables', interval '1 hour'),
    ('purge_cron_run_details', 'better_supabase.purge_cron_run_details', interval '1 hour')
  ) j (job, fn, every_interval)
left join "app_private"."maintenance_state" s on s."job" = j.job;
revoke all on "app_private"."maintenance_jobs" from public, anon, authenticated;
grant select on "app_private"."maintenance_jobs" to service_role;

-- Runs every due job (or the one named, whether due or not, when job_name is set;
-- force_run runs due-or-not jobs) and records each outcome. One failing job never
-- stops the rest. Returns [{ job, status, result | error }]. Overlapping calls
-- skip: the second returns an empty list.
create or replace function "app_private"."maintenance"(job_name text default null, force_run boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
  v_result jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtext('better_supabase.maintenance')) then
    return v_out;
  end if;
  for v_job in
    select j.job, j.function from "app_private"."maintenance_jobs" j
    where (maintenance.job_name is null and (maintenance.force_run or j.due)) or j.job = maintenance.job_name
    order by j.job
  loop
    begin
      execute pg_catalog.format('select pg_catalog.to_jsonb(%s())', v_job.function) into v_result;
      insert into "app_private"."maintenance_state" ("job", "last_run_at", "last_status", "last_result", "last_error", "runs")
      values (v_job.job, now(), 'ok', v_result, null, 1)
      on conflict ("job") do update set "last_run_at" = now(), "last_status" = 'ok',
        "last_result" = excluded."last_result", "last_error" = null, "runs" = "app_private"."maintenance_state"."runs" + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'ok', 'result', v_result));
    exception when others then
      insert into "app_private"."maintenance_state" ("job", "last_run_at", "last_status", "last_result", "last_error", "runs")
      values (v_job.job, now(), 'error', null, sqlerrm, 1)
      on conflict ("job") do update set "last_run_at" = now(), "last_status" = 'error',
        "last_result" = null, "last_error" = excluded."last_error", "runs" = "app_private"."maintenance_state"."runs" + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'error', 'error', sqlerrm));
    end;
  end loop;
  return v_out;
end;
$$;

-- Registers one pg_cron job that calls maintenance(), and returns 'pg_cron',
-- or returns 'none' when pg_cron isn't installed so the app can call
-- maintenance() from its own scheduler (a cron route, the queue worker).
create or replace function "app_private"."maintenance_schedule"(cron_schedule text default '*/5 * * * *')
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
begin
  if v_schedule is null then
    return 'none';
  end if;
  execute pg_catalog.format('select cron.schedule(%L, %L, %L)', 'better-supabase-maintenance', maintenance_schedule.cron_schedule, 'select "app_private"."maintenance"()');
  return 'pg_cron';
end;
$$;

-- Which scheduler runs maintenance(): 'pg_cron' when the job is registered,
-- else 'none'. A 'none' answer with due jobs means nothing is running them.
create or replace function "app_private"."maintenance_scheduler"()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
  v_found boolean := false;
begin
  if v_jobs is not null then
    execute pg_catalog.format('select exists (select 1 from %s where jobname = ''better-supabase-maintenance'')', v_jobs) into v_found;
  end if;
  return case when v_found then 'pg_cron' else 'none' end;
end;
$$;

-- Deletes up to batch pg_cron run log rows that ended before older_than, and
-- returns how many. Returns 0 when pg_cron isn't installed. Security invoker:
-- maintenance(), which is security definer, runs it with the owner's rights.
create or replace function better_supabase.purge_cron_run_details(
  older_than interval default '7 days',
  batch integer default 10000
)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_details regclass := pg_catalog.to_regclass('cron.job_run_details');
  v_purged integer := 0;
begin
  if v_details is null then
    return 0;
  end if;
  execute pg_catalog.format(
    'with purged as (delete from %1$s where runid in (select d.runid from %1$s d where d.end_time < now() - $1 order by d.runid limit $2) returning 1) select count(*)::integer from purged',
    v_details
  ) into v_purged using purge_cron_run_details.older_than, greatest(purge_cron_run_details.batch, 1);
  return v_purged;
end;
$$;

-- Prunes what Auth leaves behind, up to batch rows per table, and returns the
-- counts: refresh tokens revoked (rotated) longer than refresh_tokens_older_than
-- ago, sessions whose time box (not_after) ended longer than sessions_older_than
-- ago, and, only when audit_log_older_than is set, Auth's audit log entries
-- older than that. Its default comes from the authAuditLogRetention option and
-- is what the hourly job uses; null keeps the audit log. A live session and
-- its current refresh token are never touched. Auth keeps no retention for these tables (supabase/auth#2999 for
-- the audit log); remove a branch once Auth prunes that table itself.
-- Security invoker, like purge_cron_run_details. Self-hosted Auth
-- with GOTRUE_DB_CLEANUP_ENABLED does the first two itself; running both is
-- harmless.
create or replace function better_supabase.prune_auth_tables(
  refresh_tokens_older_than interval default '1 day',
  sessions_older_than interval default '3 days',
  audit_log_older_than interval default null,
  batch integer default 10000
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_batch integer := greatest(prune_auth_tables.batch, 1);
  v_tokens integer := 0;
  v_sessions integer := 0;
  v_audit integer := 0;
begin
  if pg_catalog.to_regclass('auth.refresh_tokens') is not null then
    with pruned as (
      delete from auth.refresh_tokens t
      where t.id in (
        select r.id from auth.refresh_tokens r
        where r.revoked and r.updated_at < now() - prune_auth_tables.refresh_tokens_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_tokens from pruned;
  end if;
  if pg_catalog.to_regclass('auth.sessions') is not null then
    with pruned as (
      delete from auth.sessions s
      where s.id in (
        select e.id from auth.sessions e
        where e.not_after < now() - prune_auth_tables.sessions_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_sessions from pruned;
  end if;
  if prune_auth_tables.audit_log_older_than is not null
    and pg_catalog.to_regclass('auth.audit_log_entries') is not null then
    with pruned as (
      delete from auth.audit_log_entries a
      where a.id in (
        select l.id from auth.audit_log_entries l
        where l.created_at < now() - prune_auth_tables.audit_log_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_audit from pruned;
  end if;
  return pg_catalog.jsonb_build_object(
    'refreshTokens', v_tokens,
    'sessions', v_sessions,
    'auditLogEntries', v_audit
  );
end;
$$;

revoke execute on function better_supabase.purge_cron_run_details(interval, integer) from public, anon, authenticated;
grant execute on function better_supabase.purge_cron_run_details(interval, integer) to service_role;
revoke execute on function better_supabase.prune_auth_tables(interval, interval, interval, integer) from public, anon, authenticated;
grant execute on function better_supabase.prune_auth_tables(interval, interval, interval, integer) to service_role;
revoke execute on function better_supabase.maintenance(text, boolean) from public, anon, authenticated;
grant execute on function better_supabase.maintenance(text, boolean) to service_role;
revoke execute on function better_supabase.maintenance_schedule(text) from public, anon, authenticated;
grant execute on function better_supabase.maintenance_schedule(text) to service_role;
revoke execute on function better_supabase.maintenance_scheduler() from public, anon, authenticated;
grant execute on function better_supabase.maintenance_scheduler() to service_role;

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_176_housekeeping.sql
-- better-supabase module: housekeeping
-- @bsb-block-data housekeeping
-- @bsb-hash sha256:14cd1f8a7fca6af2375fa9666e3ad239e797dfd7cf1b2f9fb568dfe0494eab6f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('housekeeping', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_176_housekeeping.sql
-- better-supabase module: housekeeping
-- @bsb-block housekeeping@2 managed
-- @bsb-hash sha256:a3d9e76fe9363db3804f39721647cf8083636091aaf4cd04fd0e0ba44823e3fa
-- One dispatcher for the recurring cleanups the installed blocks contribute (purges, expiries), plus its own purge of pg_cron's run log and of revoked refresh tokens and ended sessions in Auth: maintenance() runs each due job and records its outcome, and maintenance_schedule() registers it with pg_cron.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- One row per job the dispatcher ran: when, with what result, and how often.
create table "better_supabase"."maintenance_state" (
  "job" text primary key,
  "last_run_at" timestamptz,
  "last_status" text constraint bsb_maintenance_state_last_status_check check ("last_status" in ('ok', 'error')),
  "last_result" jsonb,
  "last_error" text,
  "runs" bigint not null default 0
);
alter table "better_supabase"."maintenance_state" enable row level security;
revoke all on "better_supabase"."maintenance_state" from public, anon, authenticated;
grant all on "better_supabase"."maintenance_state" to service_role;

-- The jobs the installed blocks contribute, with when each last ran and
-- whether it is due. Rendered from the blocks' `housekeeping` contributions.
create or replace view "better_supabase"."maintenance_jobs" with (security_invoker = true) as
  select j.job, j.fn as function, j.every_interval as every,
  s."last_run_at" as last_run_at, s."last_status" as last_status, s."last_error" as last_error,
  coalesce(s."runs", 0) as runs,
  (s."last_run_at" is null or s."last_run_at" + j.every_interval <= now()) as due
from (values
    ('prune_auth_tables', 'better_supabase.prune_auth_tables', interval '1 hour'),
    ('purge_cron_run_details', 'better_supabase.purge_cron_run_details', interval '1 hour')
  ) j (job, fn, every_interval)
left join "better_supabase"."maintenance_state" s on s."job" = j.job;
revoke all on "better_supabase"."maintenance_jobs" from public, anon, authenticated;
grant select on "better_supabase"."maintenance_jobs" to service_role;

-- Runs every due job (or the one named, whether due or not, when job_name is set;
-- force_run runs due-or-not jobs) and records each outcome. One failing job never
-- stops the rest. Returns [{ job, status, result | error }]. Overlapping calls
-- skip: the second returns an empty list.
create or replace function "better_supabase"."maintenance"(job_name text default null, force_run boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
  v_result jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtext('better_supabase.maintenance')) then
    return v_out;
  end if;
  for v_job in
    select j.job, j.function from "better_supabase"."maintenance_jobs" j
    where (maintenance.job_name is null and (maintenance.force_run or j.due)) or j.job = maintenance.job_name
    order by j.job
  loop
    begin
      execute pg_catalog.format('select pg_catalog.to_jsonb(%s())', v_job.function) into v_result;
      insert into "better_supabase"."maintenance_state" ("job", "last_run_at", "last_status", "last_result", "last_error", "runs")
      values (v_job.job, now(), 'ok', v_result, null, 1)
      on conflict ("job") do update set "last_run_at" = now(), "last_status" = 'ok',
        "last_result" = excluded."last_result", "last_error" = null, "runs" = "better_supabase"."maintenance_state"."runs" + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'ok', 'result', v_result));
    exception when others then
      insert into "better_supabase"."maintenance_state" ("job", "last_run_at", "last_status", "last_result", "last_error", "runs")
      values (v_job.job, now(), 'error', null, sqlerrm, 1)
      on conflict ("job") do update set "last_run_at" = now(), "last_status" = 'error',
        "last_result" = null, "last_error" = excluded."last_error", "runs" = "better_supabase"."maintenance_state"."runs" + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'error', 'error', sqlerrm));
    end;
  end loop;
  return v_out;
end;
$$;

-- Registers one pg_cron job that calls maintenance(), and returns 'pg_cron',
-- or returns 'none' when pg_cron isn't installed so the app can call
-- maintenance() from its own scheduler (a cron route, the queue worker).
create or replace function "better_supabase"."maintenance_schedule"(cron_schedule text default '*/5 * * * *')
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
begin
  if v_schedule is null then
    return 'none';
  end if;
  execute pg_catalog.format('select cron.schedule(%L, %L, %L)', 'better-supabase-maintenance', maintenance_schedule.cron_schedule, 'select "better_supabase"."maintenance"()');
  return 'pg_cron';
end;
$$;

-- Which scheduler runs maintenance(): 'pg_cron' when the job is registered,
-- else 'none'. A 'none' answer with due jobs means nothing is running them.
create or replace function "better_supabase"."maintenance_scheduler"()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
  v_found boolean := false;
begin
  if v_jobs is not null then
    execute pg_catalog.format('select exists (select 1 from %s where jobname = ''better-supabase-maintenance'')', v_jobs) into v_found;
  end if;
  return case when v_found then 'pg_cron' else 'none' end;
end;
$$;

-- Deletes up to batch pg_cron run log rows that ended before older_than, and
-- returns how many. Returns 0 when pg_cron isn't installed. Security invoker:
-- maintenance(), which is security definer, runs it with the owner's rights.
create or replace function better_supabase.purge_cron_run_details(
  older_than interval default '7 days',
  batch integer default 10000
)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_details regclass := pg_catalog.to_regclass('cron.job_run_details');
  v_purged integer := 0;
begin
  if v_details is null then
    return 0;
  end if;
  execute pg_catalog.format(
    'with purged as (delete from %1$s where runid in (select d.runid from %1$s d where d.end_time < now() - $1 order by d.runid limit $2) returning 1) select count(*)::integer from purged',
    v_details
  ) into v_purged using purge_cron_run_details.older_than, greatest(purge_cron_run_details.batch, 1);
  return v_purged;
end;
$$;

-- Prunes what Auth leaves behind, up to batch rows per table, and returns the
-- counts: refresh tokens revoked (rotated) longer than refresh_tokens_older_than
-- ago, sessions whose time box (not_after) ended longer than sessions_older_than
-- ago, and, only when audit_log_older_than is set, Auth's audit log entries
-- older than that. Its default comes from the authAuditLogRetention option and
-- is what the hourly job uses; null keeps the audit log. A live session and
-- its current refresh token are never touched. Auth keeps no retention for these tables (supabase/auth#2999 for
-- the audit log); remove a branch once Auth prunes that table itself.
-- Security invoker, like purge_cron_run_details. Self-hosted Auth
-- with GOTRUE_DB_CLEANUP_ENABLED does the first two itself; running both is
-- harmless.
create or replace function better_supabase.prune_auth_tables(
  refresh_tokens_older_than interval default '1 day',
  sessions_older_than interval default '3 days',
  audit_log_older_than interval default null,
  batch integer default 10000
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_batch integer := greatest(prune_auth_tables.batch, 1);
  v_tokens integer := 0;
  v_sessions integer := 0;
  v_audit integer := 0;
begin
  if pg_catalog.to_regclass('auth.refresh_tokens') is not null then
    with pruned as (
      delete from auth.refresh_tokens t
      where t.id in (
        select r.id from auth.refresh_tokens r
        where r.revoked and r.updated_at < now() - prune_auth_tables.refresh_tokens_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_tokens from pruned;
  end if;
  if pg_catalog.to_regclass('auth.sessions') is not null then
    with pruned as (
      delete from auth.sessions s
      where s.id in (
        select e.id from auth.sessions e
        where e.not_after < now() - prune_auth_tables.sessions_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_sessions from pruned;
  end if;
  if prune_auth_tables.audit_log_older_than is not null
    and pg_catalog.to_regclass('auth.audit_log_entries') is not null then
    with pruned as (
      delete from auth.audit_log_entries a
      where a.id in (
        select l.id from auth.audit_log_entries l
        where l.created_at < now() - prune_auth_tables.audit_log_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_audit from pruned;
  end if;
  return pg_catalog.jsonb_build_object(
    'refreshTokens', v_tokens,
    'sessions', v_sessions,
    'auditLogEntries', v_audit
  );
end;
$$;

revoke execute on function better_supabase.purge_cron_run_details(interval, integer) from public, anon, authenticated;
grant execute on function better_supabase.purge_cron_run_details(interval, integer) to service_role;
revoke execute on function better_supabase.prune_auth_tables(interval, interval, interval, integer) from public, anon, authenticated;
grant execute on function better_supabase.prune_auth_tables(interval, interval, interval, integer) to service_role;
revoke execute on function better_supabase.maintenance(text, boolean) from public, anon, authenticated;
grant execute on function better_supabase.maintenance(text, boolean) to service_role;
revoke execute on function better_supabase.maintenance_schedule(text) from public, anon, authenticated;
grant execute on function better_supabase.maintenance_schedule(text) to service_role;
revoke execute on function better_supabase.maintenance_scheduler() from public, anon, authenticated;
grant execute on function better_supabase.maintenance_scheduler() to service_role;

-- blocks.housekeeping.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."purge_cron_run_details"(older_than interval default '7 days', batch integer default 10000)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."purge_cron_run_details"($1, $2) $$;
revoke execute on function "api"."purge_cron_run_details"(interval, integer) from public, anon, authenticated;
grant execute on function "api"."purge_cron_run_details"(interval, integer) to service_role;

create or replace function "api"."prune_auth_tables"(refresh_tokens_older_than interval default '1 day', sessions_older_than interval default '3 days', audit_log_older_than interval default null, batch integer default 10000)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."prune_auth_tables"($1, $2, $3, $4) $$;
revoke execute on function "api"."prune_auth_tables"(interval, interval, interval, integer) from public, anon, authenticated;
grant execute on function "api"."prune_auth_tables"(interval, interval, interval, integer) to service_role;

create or replace function "api"."maintenance"(job_name text default null, force_run boolean default false)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."maintenance"($1, $2) $$;
revoke execute on function "api"."maintenance"(text, boolean) from public, anon, authenticated;
grant execute on function "api"."maintenance"(text, boolean) to service_role;

create or replace function "api"."maintenance_schedule"(cron_schedule text default '*/5 * * * *')
returns text
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."maintenance_schedule"($1) $$;
revoke execute on function "api"."maintenance_schedule"(text) from public, anon, authenticated;
grant execute on function "api"."maintenance_schedule"(text) to service_role;

create or replace function "api"."maintenance_scheduler"()
returns text
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."maintenance_scheduler"() $$;
revoke execute on function "api"."maintenance_scheduler"() from public, anon, authenticated;
grant execute on function "api"."maintenance_scheduler"() to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_176_housekeeping.sql
-- better-supabase module: housekeeping
-- @bsb-block-data housekeeping
-- @bsb-hash sha256:14cd1f8a7fca6af2375fa9666e3ad239e797dfd7cf1b2f9fb568dfe0494eab6f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('housekeeping', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_176_housekeeping.sql
-- better-supabase module: housekeeping
-- @bsb-block housekeeping@2 managed
-- @bsb-hash sha256:54e1eefa7c02413f5e23a732c2a17b3549ab31beb8d75d80318296dd52b361fb
-- One dispatcher for the recurring cleanups the installed blocks contribute (purges, expiries), plus its own purge of pg_cron's run log and of revoked refresh tokens and ended sessions in Auth: maintenance() runs each due job and records its outcome, and maintenance_schedule() registers it with pg_cron.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- One row per job the dispatcher ran: when, with what result, and how often.
-- better_supabase.maintenance_state is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."maintenance_state" add column if not exists "job" text;
alter table "better_supabase"."maintenance_state" add column if not exists "last_run_at" timestamptz;
alter table "better_supabase"."maintenance_state" add column if not exists "last_status" text constraint bsb_maintenance_state_last_status_check check ("last_status" in ('ok', 'error'));
alter table "better_supabase"."maintenance_state" add column if not exists "last_result" jsonb;
alter table "better_supabase"."maintenance_state" add column if not exists "last_error" text;
alter table "better_supabase"."maintenance_state" add column if not exists "runs" bigint not null default 0;
create index if not exists "maintenance_state_job_idx" on "better_supabase"."maintenance_state" ("job");
alter table "better_supabase"."maintenance_state" enable row level security;
grant all on "better_supabase"."maintenance_state" to service_role;

-- The jobs the installed blocks contribute, with when each last ran and
-- whether it is due. Rendered from the blocks' `housekeeping` contributions.
create or replace view "better_supabase"."maintenance_jobs" with (security_invoker = true) as
  select j.job, j.fn as function, j.every_interval as every,
  s."last_run_at" as last_run_at, s."last_status" as last_status, s."last_error" as last_error,
  coalesce(s."runs", 0) as runs,
  (s."last_run_at" is null or s."last_run_at" + j.every_interval <= now()) as due
from (values
    ('prune_auth_tables', 'better_supabase.prune_auth_tables', interval '1 hour'),
    ('purge_cron_run_details', 'better_supabase.purge_cron_run_details', interval '1 hour')
  ) j (job, fn, every_interval)
left join "better_supabase"."maintenance_state" s on s."job" = j.job;
revoke all on "better_supabase"."maintenance_jobs" from public, anon, authenticated;
grant select on "better_supabase"."maintenance_jobs" to service_role;

-- Runs every due job (or the one named, whether due or not, when job_name is set;
-- force_run runs due-or-not jobs) and records each outcome. One failing job never
-- stops the rest. Returns [{ job, status, result | error }]. Overlapping calls
-- skip: the second returns an empty list.
create or replace function "better_supabase"."maintenance"(job_name text default null, force_run boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
  v_result jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  if not pg_catalog.pg_try_advisory_xact_lock(pg_catalog.hashtext('better_supabase.maintenance')) then
    return v_out;
  end if;
  for v_job in
    select j.job, j.function from "better_supabase"."maintenance_jobs" j
    where (maintenance.job_name is null and (maintenance.force_run or j.due)) or j.job = maintenance.job_name
    order by j.job
  loop
    begin
      execute pg_catalog.format('select pg_catalog.to_jsonb(%s())', v_job.function) into v_result;
      insert into "better_supabase"."maintenance_state" ("job", "last_run_at", "last_status", "last_result", "last_error", "runs")
      values (v_job.job, now(), 'ok', v_result, null, 1)
      on conflict ("job") do update set "last_run_at" = now(), "last_status" = 'ok',
        "last_result" = excluded."last_result", "last_error" = null, "runs" = "better_supabase"."maintenance_state"."runs" + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'ok', 'result', v_result));
    exception when others then
      insert into "better_supabase"."maintenance_state" ("job", "last_run_at", "last_status", "last_result", "last_error", "runs")
      values (v_job.job, now(), 'error', null, sqlerrm, 1)
      on conflict ("job") do update set "last_run_at" = now(), "last_status" = 'error',
        "last_result" = null, "last_error" = excluded."last_error", "runs" = "better_supabase"."maintenance_state"."runs" + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'error', 'error', sqlerrm));
    end;
  end loop;
  return v_out;
end;
$$;

-- Registers one pg_cron job that calls maintenance(), and returns 'pg_cron',
-- or returns 'none' when pg_cron isn't installed so the app can call
-- maintenance() from its own scheduler (a cron route, the queue worker).
create or replace function "better_supabase"."maintenance_schedule"(cron_schedule text default '*/5 * * * *')
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
begin
  if v_schedule is null then
    return 'none';
  end if;
  execute pg_catalog.format('select cron.schedule(%L, %L, %L)', 'better-supabase-maintenance', maintenance_schedule.cron_schedule, 'select "better_supabase"."maintenance"()');
  return 'pg_cron';
end;
$$;

-- Which scheduler runs maintenance(): 'pg_cron' when the job is registered,
-- else 'none'. A 'none' answer with due jobs means nothing is running them.
create or replace function "better_supabase"."maintenance_scheduler"()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
  v_found boolean := false;
begin
  if v_jobs is not null then
    execute pg_catalog.format('select exists (select 1 from %s where jobname = ''better-supabase-maintenance'')', v_jobs) into v_found;
  end if;
  return case when v_found then 'pg_cron' else 'none' end;
end;
$$;

-- Deletes up to batch pg_cron run log rows that ended before older_than, and
-- returns how many. Returns 0 when pg_cron isn't installed. Security invoker:
-- maintenance(), which is security definer, runs it with the owner's rights.
create or replace function better_supabase.purge_cron_run_details(
  older_than interval default '7 days',
  batch integer default 10000
)
returns integer
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_details regclass := pg_catalog.to_regclass('cron.job_run_details');
  v_purged integer := 0;
begin
  if v_details is null then
    return 0;
  end if;
  execute pg_catalog.format(
    'with purged as (delete from %1$s where runid in (select d.runid from %1$s d where d.end_time < now() - $1 order by d.runid limit $2) returning 1) select count(*)::integer from purged',
    v_details
  ) into v_purged using purge_cron_run_details.older_than, greatest(purge_cron_run_details.batch, 1);
  return v_purged;
end;
$$;

-- Prunes what Auth leaves behind, up to batch rows per table, and returns the
-- counts: refresh tokens revoked (rotated) longer than refresh_tokens_older_than
-- ago, sessions whose time box (not_after) ended longer than sessions_older_than
-- ago, and, only when audit_log_older_than is set, Auth's audit log entries
-- older than that. Its default comes from the authAuditLogRetention option and
-- is what the hourly job uses; null keeps the audit log. A live session and
-- its current refresh token are never touched. Auth keeps no retention for these tables (supabase/auth#2999 for
-- the audit log); remove a branch once Auth prunes that table itself.
-- Security invoker, like purge_cron_run_details. Self-hosted Auth
-- with GOTRUE_DB_CLEANUP_ENABLED does the first two itself; running both is
-- harmless.
create or replace function better_supabase.prune_auth_tables(
  refresh_tokens_older_than interval default '1 day',
  sessions_older_than interval default '3 days',
  audit_log_older_than interval default null,
  batch integer default 10000
)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_batch integer := greatest(prune_auth_tables.batch, 1);
  v_tokens integer := 0;
  v_sessions integer := 0;
  v_audit integer := 0;
begin
  if pg_catalog.to_regclass('auth.refresh_tokens') is not null then
    with pruned as (
      delete from auth.refresh_tokens t
      where t.id in (
        select r.id from auth.refresh_tokens r
        where r.revoked and r.updated_at < now() - prune_auth_tables.refresh_tokens_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_tokens from pruned;
  end if;
  if pg_catalog.to_regclass('auth.sessions') is not null then
    with pruned as (
      delete from auth.sessions s
      where s.id in (
        select e.id from auth.sessions e
        where e.not_after < now() - prune_auth_tables.sessions_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_sessions from pruned;
  end if;
  if prune_auth_tables.audit_log_older_than is not null
    and pg_catalog.to_regclass('auth.audit_log_entries') is not null then
    with pruned as (
      delete from auth.audit_log_entries a
      where a.id in (
        select l.id from auth.audit_log_entries l
        where l.created_at < now() - prune_auth_tables.audit_log_older_than
        limit v_batch
      )
      returning 1
    )
    select count(*)::integer into v_audit from pruned;
  end if;
  return pg_catalog.jsonb_build_object(
    'refreshTokens', v_tokens,
    'sessions', v_sessions,
    'auditLogEntries', v_audit
  );
end;
$$;

revoke execute on function better_supabase.purge_cron_run_details(interval, integer) from public, anon, authenticated;
grant execute on function better_supabase.purge_cron_run_details(interval, integer) to service_role;
revoke execute on function better_supabase.prune_auth_tables(interval, interval, interval, integer) from public, anon, authenticated;
grant execute on function better_supabase.prune_auth_tables(interval, interval, interval, integer) to service_role;
revoke execute on function better_supabase.maintenance(text, boolean) from public, anon, authenticated;
grant execute on function better_supabase.maintenance(text, boolean) to service_role;
revoke execute on function better_supabase.maintenance_schedule(text) from public, anon, authenticated;
grant execute on function better_supabase.maintenance_schedule(text) to service_role;
revoke execute on function better_supabase.maintenance_scheduler() from public, anon, authenticated;
grant execute on function better_supabase.maintenance_scheduler() to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_176_housekeeping.sql
-- better-supabase module: housekeeping
-- @bsb-block-data housekeeping
-- @bsb-hash sha256:14cd1f8a7fca6af2375fa9666e3ad239e797dfd7cf1b2f9fb568dfe0494eab6f
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('housekeeping', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
