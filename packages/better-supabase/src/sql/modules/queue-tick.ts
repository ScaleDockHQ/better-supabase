/**
 * `better_supabase.http_tick()`, Supabase Cron as the clock of the queue
 * (`blocks.queue.options.httpTick`), and the pg_cron job that calls it.
 */
import { httpPostCall } from "../http-post-call.ts";

/** The Vault secrets `http_tick` posts with. */
const JOBS_TICK_SECRETS = {
  url: "jobs_tick_url",
  token: "jobs_tick_token",
} as const;

/**
 * The tick's pg_net timeout. The drain and schedules routes run for up to a
 * minute; the tick waits 55 seconds so it never overlaps the next one.
 */
const HTTP_TICK_TIMEOUT_MS = 55_000;

/** The pg_cron job `blocks.queue.options.httpTick` registers. */
const JOBS_TICK_JOB = "bsb_jobs_tick";

export const HTTP_TICK: string = `-- Supabase Cron as the clock: with blocks.queue.options.httpTick, pg_cron calls
-- this every minute (job ${JOBS_TICK_JOB}). It posts to the URL in the Vault secret
-- ${JOBS_TICK_SECRETS.url} (the drain route on pgmq, jobs.schedulesRoute on Vercel Queues)
-- with the bearer token in ${JOBS_TICK_SECRETS.token}, usually CRON_SECRET. Returns the
-- pg_net request id, or null with a warning while a secret is missing.
create or replace function better_supabase.http_tick()
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_url text;
  v_token text;
  v_id bigint;
begin
  -- Vault is looked up, not named, so plpgsql_check (supabase db lint) passes
  -- without it; http_post looks pg_net up by name.
  if not exists (
    select 1 from pg_catalog.pg_proc p
    where p.proname = 'http_post' and p.pronamespace = pg_catalog.to_regnamespace('net')
  ) then
    raise exception 'the queue tick needs pg_net: create extension pg_net'
      using hint = 'QUEUE_TICK_NO_PG_NET';
  end if;
  if pg_catalog.to_regclass('vault.decrypted_secrets') is null then
    raise exception 'the queue tick reads its URL and token from Vault: create extension supabase_vault'
      using hint = 'QUEUE_TICK_NO_VAULT';
  end if;
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
    into v_url using '${JOBS_TICK_SECRETS.url}';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
    into v_token using '${JOBS_TICK_SECRETS.token}';
  if coalesce(v_url, '') = '' or coalesce(v_token, '') = '' then
    raise warning 'http_tick skipped: set the Vault secrets ${JOBS_TICK_SECRETS.url} and ${JOBS_TICK_SECRETS.token}';
    return null;
  end if;
  -- 55 seconds: the drain route runs for up to a minute, and the next tick
  -- comes a minute later. A refused URL or a pg_net backlog of more than 30
  -- seconds skips this tick with a warning, as a missing secret does.
  v_id := ${httpPostCall({
    url: "v_url",
    body: "'{}'::jsonb",
    headers: `jsonb_build_object(
      'content-type', 'application/json',
      'authorization', 'Bearer ' || v_token
    )`,
    timeoutMs: HTTP_TICK_TIMEOUT_MS,
    source: "queue.http_tick",
    maxWaitSeconds: 30,
    skipOnReject: true,
  })};
  return v_id;
end;
$$;`;

/** Registers the tick with pg_cron, for `blocks.queue.options.httpTick`. */
export const HTTP_TICK_JOB: string = `do $$
begin
  if pg_catalog.to_regnamespace('cron') is null then
    raise exception 'blocks.queue.options.httpTick needs pg_cron: create extension pg_cron with schema pg_catalog'
      using hint = 'QUEUE_TICK_NO_PG_CRON';
  end if;
end;
$$;

-- A plain statement, so pg-delta reads the job (BS725).
select cron.schedule('${JOBS_TICK_JOB}', '* * * * *', 'select better_supabase.http_tick()');`;
