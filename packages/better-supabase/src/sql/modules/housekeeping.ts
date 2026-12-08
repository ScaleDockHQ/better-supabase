import type { BlockSqlContext, BlockSqlNames } from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlString } from "../../core/template.ts";
import { uniqueContributions } from "../contributions.ts";
import { lockTable, schemaPreamble, serviceOnly } from "../shared.ts";

const NAMES: BlockSqlNames = {
  options: ["authAuditLogRetention"],
  tables: {
    state: {
      name: "maintenance_state",
      app: { writes: false },
      columns: {
        job: "job",
        lastRunAt: "last_run_at",
        lastStatus: "last_status",
        lastResult: "last_result",
        lastError: "last_error",
        runs: "runs",
      },
    },
  },
};

const JOB_NAME = /^[a-z][a-z0-9_.-]*$/u;
const INTERVAL = /^\d+ (?:seconds?|minutes?|hours?|days?)$/u;
const FUNCTION = /^"?[a-z_][a-z0-9_]*"?\."?[a-z_][a-z0-9_]*"?$/u;

/**
 * Jobs the dispatcher always runs: pg_cron's run log and Auth's own tables grow
 * without bound when nothing prunes them (ADR 1302).
 */
const OWN_JOBS = [
  {
    job: "purge_cron_run_details",
    function: "better_supabase.purge_cron_run_details",
    every: "1 hour",
  },
  {
    job: "prune_auth_tables",
    function: "better_supabase.prune_auth_tables",
    every: "1 hour",
  },
] as const;

/**
 * Pg_cron writes one `cron.job_run_details` row per run (about 160 bytes with
 * its index), 86,400 a day for a job that runs every second, and never deletes
 * them. Auth keeps a revoked refresh token per refresh and a session row after
 * its time box ends: about 108 KB a day for a session that stays active with
 * one-hour tokens refreshed every 15 minutes.
 */
const ownFunctions = (
  auditLogRetention: string,
): string => `-- Deletes up to batch pg_cron run log rows that ended before older_than, and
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
  audit_log_older_than interval default ${auditLogRetention},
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
$$;`;

const DAY_SECONDS = 86_400;

const UNIT_SECONDS: Readonly<Record<string, number>> = {
  second: 1,
  minute: 60,
  hour: 3600,
  day: DAY_SECONDS,
};

/**
 * `options.authAuditLogRetention` as the SQL default of `audit_log_older_than`:
 * `null` when unset, so the audit log is kept (ADR 1302).
 */
function auditLogRetention(ctx: BlockSqlContext): string {
  const raw = ctx.option("authAuditLogRetention");

  if (raw === undefined) {
    return "null";
  }

  const text = typeof raw === "string" ? raw : "";
  const match = /^(\d+) (second|minute|hour|day)s?$/u.exec(text);

  if (match === null) {
    throw new TypeError(
      `blocks.housekeeping.options.authAuditLogRetention: pass an interval such as "90 days", or leave it unset to keep the Auth audit log (got ${JSON.stringify(raw)})`,
    );
  }

  const seconds = Number(match[1]) * (UNIT_SECONDS[match[2] ?? ""] ?? 0);

  if (seconds < DAY_SECONDS) {
    throw new TypeError(
      `blocks.housekeeping.options.authAuditLogRetention: keep the Auth audit log at least 1 day (got "${text}")`,
    );
  }

  return `interval ${sqlString(text)}`;
}

function build(ctx: BlockSqlContext): string {
  const jobs = uniqueContributions(
    "housekeeping",
    [...OWN_JOBS, ...ctx.contributions("housekeeping")],
    (job) => job.job,
  );

  for (const job of jobs) {
    if (
      !JOB_NAME.test(job.job) ||
      !INTERVAL.test(job.every) ||
      !FUNCTION.test(job.function)
    ) {
      throw new TypeError(
        `housekeeping job "${job.job}" needs a lowercase name, a qualified function and an interval such as "15 minutes" (got "${job.function}", "${job.every}")`,
      );
    }
  }

  const state = ctx.table("state");
  const c = (column: string): string => ctx.col("state", column);

  const values =
    jobs.length === 0
      ? "select null::text, null::text, null::interval where false"
      : jobs
          .toSorted((a, b) => a.job.localeCompare(b.job))
          .map(
            (job) =>
              `    (${sqlString(job.job)}, ${sqlString(job.function)}, interval ${sqlString(job.every)})`,
          )
          .join(",\n");

  const registry =
    jobs.length === 0 ? `(${values})` : `(values\n${values}\n  )`;

  return `${schemaPreamble(ctx)}

-- One row per job the dispatcher ran: when, with what result, and how often.
create table if not exists ${state} (
  ${c("job")} text primary key,
  ${c("lastRunAt")} timestamptz,
  ${c("lastStatus")} text check (${c("lastStatus")} in ('ok', 'error')),
  ${c("lastResult")} jsonb,
  ${c("lastError")} text,
  ${c("runs")} bigint not null default 0
);
${lockTable(state)}

-- The jobs the installed blocks contribute, with when each last ran and
-- whether it is due. Rendered from the blocks' \`housekeeping\` contributions.
create or replace view ${ctx.fn("maintenance_jobs")} with (security_invoker = true) as
  select j.job, j.fn as function, j.every_interval as every,
  s.${c("lastRunAt")} as last_run_at, s.${c("lastStatus")} as last_status, s.${c("lastError")} as last_error,
  coalesce(s.${c("runs")}, 0) as runs,
  (s.${c("lastRunAt")} is null or s.${c("lastRunAt")} + j.every_interval <= now()) as due
from ${registry} j (job, fn, every_interval)
left join ${state} s on s.${c("job")} = j.job;
revoke all on ${ctx.fn("maintenance_jobs")} from public, anon, authenticated;
grant select on ${ctx.fn("maintenance_jobs")} to service_role;

-- Runs every due job (or the one named, whether due or not, when job_name is set;
-- force_run runs due-or-not jobs) and records each outcome. One failing job never
-- stops the rest. Returns [{ job, status, result | error }]. Overlapping calls
-- skip: the second returns an empty list.
create or replace function ${ctx.fn("maintenance")}(job_name text default null, force_run boolean default false)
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
    select j.job, j.function from ${ctx.fn("maintenance_jobs")} j
    where (maintenance.job_name is null and (maintenance.force_run or j.due)) or j.job = maintenance.job_name
    order by j.job
  loop
    begin
      execute pg_catalog.format('select pg_catalog.to_jsonb(%s())', v_job.function) into v_result;
      insert into ${state} (${c("job")}, ${c("lastRunAt")}, ${c("lastStatus")}, ${c("lastResult")}, ${c("lastError")}, ${c("runs")})
      values (v_job.job, now(), 'ok', v_result, null, 1)
      on conflict (${c("job")}) do update set ${c("lastRunAt")} = now(), ${c("lastStatus")} = 'ok',
        ${c("lastResult")} = excluded.${c("lastResult")}, ${c("lastError")} = null, ${c("runs")} = ${state}.${c("runs")} + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'ok', 'result', v_result));
    exception when others then
      insert into ${state} (${c("job")}, ${c("lastRunAt")}, ${c("lastStatus")}, ${c("lastResult")}, ${c("lastError")}, ${c("runs")})
      values (v_job.job, now(), 'error', null, sqlerrm, 1)
      on conflict (${c("job")}) do update set ${c("lastRunAt")} = now(), ${c("lastStatus")} = 'error',
        ${c("lastResult")} = null, ${c("lastError")} = excluded.${c("lastError")}, ${c("runs")} = ${state}.${c("runs")} + 1;
      v_out := v_out || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('job', v_job.job, 'status', 'error', 'error', sqlerrm));
    end;
  end loop;
  return v_out;
end;
$$;

-- Registers one pg_cron job that calls maintenance(), and returns 'pg_cron',
-- or returns 'none' when pg_cron isn't installed so the app can call
-- maintenance() from its own scheduler (a cron route, the queue worker).
create or replace function ${ctx.fn("maintenance_schedule")}(cron_schedule text default '*/5 * * * *')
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
  execute pg_catalog.format('select cron.schedule(%L, %L, %L)', 'better-supabase-maintenance', maintenance_schedule.cron_schedule, 'select ${ctx.fn("maintenance")}()');
  return 'pg_cron';
end;
$$;

-- Which scheduler runs maintenance(): 'pg_cron' when the job is registered,
-- else 'none'. A 'none' answer with due jobs means nothing is running them.
create or replace function ${ctx.fn("maintenance_scheduler")}()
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

${ownFunctions(auditLogRetention(ctx))}

${serviceOnly([
  "purge_cron_run_details(interval, integer)",
  "prune_auth_tables(interval, interval, interval, integer)",
  "maintenance(text, boolean)",
  "maintenance_schedule(text)",
  "maintenance_scheduler()",
])}`;
}

export const HOUSEKEEPING: BlockSqlDefinition = {
  name: "housekeeping",
  version: 2,
  names: NAMES,
  title: "Housekeeping",
  description:
    "One dispatcher for the recurring cleanups the installed blocks contribute (purges, expiries), plus its own purge of pg_cron's run log and of revoked refresh tokens and ended sessions in Auth: maintenance() runs each due job and records its outcome, and maintenance_schedule() registers it with pg_cron.",
  requires: [],
  target: "schema",
  build,
};
