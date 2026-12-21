-- ==== alone: schema supabase/schemas/900_better_supabase_007_queue.sql
-- better-supabase module: queue
-- @bsb-block queue@18 managed
-- @bsb-hash sha256:18dd497175d7d2a414f4dcae0402c95091d8ba71f84dcb2e2dedadfeb4446026
-- Typed jobs on Supabase Queues (pgmq) or a plain table (blocks.queue.options.backend): leases, retries with backoff, dead letters, deduplication keys, queue stats, and schedules with pg_cron or the drain route.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Supabase Queues. Messages are {payload, max_attempts, dedupe_key?, last_error?};
-- pgmq's read_ct is the attempt number and vt the lease.
create extension if not exists pgmq;

-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function better_supabase.job_queue_notify()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', pg_catalog.json_build_object('kind', 'queue', 'queue', tg_argv[0])::text);
  end if;
  return null;
end;
$$;
revoke all on function better_supabase.job_queue_notify() from public;

-- Deduplicated enqueues look the key up under an advisory lock, so each
-- queue table and its archive (enqueue_job_once) get a partial index on it.
-- Each queue table also gets the statement trigger that notifies
-- better_supabase_work, and autovacuum settings for a table whose rows all
-- turn over.
create or replace function better_supabase.index_job_queue(queue text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  execute format(
    'create or replace trigger bsb_notify_work after insert on pgmq.%I referencing new table as new_rows for each statement execute function better_supabase.job_queue_notify(%L)',
    'q_' || queue,
    queue
  );
  -- pgmq sets no storage options. Every claim and archive leaves a dead row,
  -- so vacuum after 1,000 of them instead of after 20% of the table.
  execute format(
    'alter table pgmq.%I set (autovacuum_vacuum_scale_factor = 0, autovacuum_vacuum_threshold = 1000, autovacuum_analyze_scale_factor = 0, autovacuum_analyze_threshold = 1000)',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I ((message ->> ''dedupe_key'')) where message ? ''dedupe_key''',
    'q_' || queue || '_dedupe_idx',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (vt)',
    'q_' || queue || '_vt_idx',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I ((message ->> ''dedupe_key'')) where message ? ''dedupe_key''',
    'a_' || queue || '_dedupe_idx',
    'a_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (msg_id desc) where message ? ''dead''',
    'a_' || queue || '_dead_idx',
    'a_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (archived_at)',
    'a_' || queue || '_archived_at_idx',
    'a_' || queue
  );
end;
$$;

-- Queue names: lowercase letters, digits and underscores (pgmq's rule).
create or replace function better_supabase.ensure_job_queue(queue text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
    -- Two first enqueues can both see no queue; the slower create then fails.
    begin
      perform pgmq.create(queue);
    exception when unique_violation or duplicate_table or duplicate_object then
      if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
        raise;
      end if;
    end;
    perform better_supabase.index_job_queue(queue);
  end if;
end;
$$;

-- While a message with dedupe_key is waiting or running, enqueueing again
-- returns its id, and a waiting message moves to the earlier of its time and
-- the new delay. With dedupe_running false only a message no worker has
-- claimed yet counts, so a change made during a run queues one follow-up.
create or replace function better_supabase.enqueue_job(
  queue text,
  payload jsonb default '{}',
  delay integer default 0,
  max_attempts integer default 5,
  dedupe_key text default null,
  dedupe_running boolean default true
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing bigint;
begin
  perform better_supabase.ensure_job_queue(queue);
  if dedupe_key is not null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(queue), pg_catalog.hashtext(dedupe_key));
    execute format('select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 and ($2 or read_ct = 0) limit 1', 'q_' || queue)
      into existing using dedupe_key, dedupe_running;
    if existing is not null then
      -- A message nobody has read yet moves earlier when this enqueue is due
      -- sooner, never later.
      execute format('update pgmq.%I set vt = least(vt, clock_timestamp() + make_interval(secs => $2)) where msg_id = $1 and read_ct = 0', 'q_' || queue)
        using existing, greatest(delay, 0);
      return existing;
    end if;
  end if;
  return (
    select pgmq.send(
      queue,
      jsonb_build_object('payload', payload, 'max_attempts', max_attempts)
        || case when dedupe_key is null then '{}'::jsonb else jsonb_build_object('dedupe_key', dedupe_key) end,
      greatest(delay, 0)
    )
  );
end;
$$;

-- Enqueues once per dedupe_key: while a message with the key is waiting,
-- running or still archived (until purge_job_archive removes it), returns
-- its id with duplicate true instead.
create or replace function better_supabase.enqueue_job_once(
  queue text,
  payload jsonb,
  dedupe_key text,
  delay integer default 0,
  max_attempts integer default 5
)
returns table (id bigint, duplicate boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing bigint;
begin
  if dedupe_key is null then
    raise exception 'enqueue_job_once needs a dedupe_key' using errcode = '22004';
  end if;
  perform better_supabase.ensure_job_queue(queue);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(queue), pg_catalog.hashtext(dedupe_key));
  execute format('select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 union all select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 limit 1', 'q_' || queue, 'a_' || queue)
    into existing using dedupe_key;
  if existing is not null then
    id := existing;
    duplicate := true;
  else
    id := better_supabase.enqueue_job(queue, payload, delay, max_attempts, dedupe_key);
    duplicate := false;
  end if;
  return next;
end;
$$;

-- A message read past max_attempts lost its worker on the last attempt
-- (fail_job archives it otherwise), so the claim archives it as dead.
-- The claim goes through pgmq.read, the official Queues API. pgmq.read orders
-- by msg_id, so delayed and backed-off messages at the head make each claim
-- walk past them (5.9 ms against 0.010 ms with 100,000 delayed messages ahead);
-- pgmq/pgmq#606 tracks a (vt, msg_id) order and index in pgmq itself, which
-- this claim picks up without a change. Call it once per transaction, since
-- claims that pile up in one transaction get slower with each one (720 against
-- 78 microseconds per message at 10,000), and claim a batch for cheap handlers.
create or replace function better_supabase.claim_jobs(queue text, lease integer default 300, batch integer default 1)
returns table (id bigint, attempts integer, enqueued_at timestamptz, visible_until timestamptz, message jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  dead bigint[] := '{}';
begin
  perform better_supabase.ensure_job_queue(queue);
  for r in select * from pgmq.read(queue, lease, batch) loop
    if r.read_ct > coalesce((r.message ->> 'max_attempts')::integer, 5) then
      dead := dead || r.msg_id;
    else
      id := r.msg_id;
      attempts := r.read_ct;
      enqueued_at := r.enqueued_at;
      visible_until := r.vt;
      message := r.message;
      return next;
    end if;
  end loop;
  if cardinality(dead) > 0 then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', ''The lease ran out on the last attempt'', ''dead'', true) where msg_id = any ($1)', 'q_' || queue)
      using dead;
    perform pgmq.archive(queue, dead);
  end if;
end;
$$;

-- The queues among queues that have a message claim_jobs takes now, so a
-- drain skips the empty ones in one round trip. A queue without its pgmq
-- table has none.
create or replace function better_supabase.ready_job_queues(queues text[])
returns table (queue text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_name text;
  v_ready boolean;
begin
  foreach v_name in array coalesce(queues, '{}') loop
    if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || v_name)) is not null then
      execute format('select exists (select 1 from pgmq.%I where vt <= clock_timestamp())', 'q_' || v_name)
        into v_ready;
      if v_ready then
        queue := v_name;
        return next;
      end if;
    end if;
  end loop;
end;
$$;

-- Each claim bumps read_ct, so a stale worker (its lease expired and another
-- worker claimed the message) no longer matches and gets false / null.

create or replace function better_supabase.complete_job(
  queue text,
  job_id bigint,
  attempt integer,
  outcome text default null,
  note text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if complete_job.outcome is not null and complete_job.outcome <> 'skipped' then
    raise exception 'outcome must be skipped or null' using errcode = '22023', hint = 'QUEUE_OUTCOME_INVALID';
  end if;
  if hit is null then
    return false;
  end if;
  if complete_job.outcome is not null then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''outcome'', $2::text) || case when $3::text is null then ''{}''::jsonb else jsonb_build_object(''skip_reason'', $3::text) end where msg_id = $1', 'q_' || queue)
      using job_id, complete_job.outcome, left(complete_job.note, 4000);
  end if;
  return pgmq.archive(queue, job_id);
end;
$$;

-- Retries with exponential backoff and full jitter (a random wait up to 10s,
-- 20s, 40s, ... at most an hour) until max_attempts, then archives the
-- message with dead = true.

create or replace function better_supabase.fail_job(
  queue text,
  job_id bigint,
  attempt integer,
  error text,
  retry_in integer default null,
  permanent boolean default false
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg jsonb;
begin
  execute format('select message from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into msg using job_id, attempt;
  if msg is null then
    return null;
  end if;
  if coalesce(fail_job.permanent, false) or attempt >= coalesce((msg ->> 'max_attempts')::integer, 5) then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', $2::text, ''dead'', true, ''dead_reason'', $3::text) where msg_id = $1', 'q_' || queue)
      using job_id, left(error, 4000), case when coalesce(fail_job.permanent, false) then 'permanent' else 'attempts' end;
    perform pgmq.archive(queue, job_id);
    return 'dead';
  end if;
  execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', $2::text), vt = clock_timestamp() + make_interval(secs => $3) where msg_id = $1', 'q_' || queue)
    using job_id, left(error, 4000), coalesce(retry_in, 1 + floor(random() * least(3600, 10 * power(2, attempt - 1)))::integer);
  return 'queued';
end;
$$;

create or replace function better_supabase.extend_job_lease(queue text, job_id bigint, attempt integer, lease integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if hit is null then
    return false;
  end if;
  perform pgmq.set_vt(queue, job_id, lease);
  return true;
end;
$$;

-- pgmq keeps completed and dead messages in pgmq.a_<queue>. Deletes up to
-- batch of them archived longer than older_than, or dead_older_than for dead
-- letters, which are kept longer so they can be replayed.
create or replace function better_supabase.purge_job_archive(
  queue text,
  older_than interval default '7 days',
  batch integer default 10000,
  dead_older_than interval default '30 days'
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  purged integer;
begin
  null;
  execute format(
    'with purged as (delete from pgmq.%1$I where msg_id in (select a.msg_id from pgmq.%1$I a where a.archived_at < now() - case when a.message ? ''dead'' then $3 else $1 end order by a.msg_id limit $2) returning 1) select count(*)::integer from purged',
    'a_' || queue
  ) into purged using older_than, batch, dead_older_than;
  return purged;
end;
$$;

-- Enqueues a dead letter again with its payload, attempts and dedupe key,
-- and removes it from the archive. Returns the new id, or null when job_id
-- is not a dead letter of the queue.
create or replace function better_supabase.replay_dead_job(queue text, job_id bigint)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg jsonb;
begin
  perform better_supabase.ensure_job_queue(queue);
  execute format('delete from pgmq.%I where msg_id = $1 and message ? ''dead'' returning message', 'a_' || queue)
    into msg using job_id;
  if msg is null then
    return null;
  end if;
  return better_supabase.enqueue_job(
    queue,
    coalesce(msg -> 'payload', '{}'),
    0,
    coalesce((msg ->> 'max_attempts')::integer, 5),
    msg ->> 'dedupe_key'
  );
end;
$$;

-- Counts for an admin page: ready (visible now), in flight (claimed, or
-- waiting out a retry backoff), delayed (enqueued for later, never claimed),
-- dead letters, and the age of the oldest message not yet done.
create or replace function better_supabase.job_queue_stats(queue text)
returns table (ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
    return query select 0::bigint, 0::bigint, 0::bigint, 0::bigint, null::double precision;
    return;
  end if;
  return query execute format(
    'select count(*) filter (where q.vt <= clock_timestamp()),
       count(*) filter (where q.vt > clock_timestamp() and q.read_ct > 0),
       count(*) filter (where q.vt > clock_timestamp() and q.read_ct = 0),
       (select count(*) from pgmq.%2$I a where a.message ? ''dead''),
       extract(epoch from clock_timestamp() - min(q.enqueued_at))::double precision
     from pgmq.%1$I q',
    'q_' || queue, 'a_' || queue
  );
end;
$$;

-- One message's state without its payload: waiting, running, done or dead.
-- Null when the id is unknown or purge_job_archive removed it, and for a dead
-- letter that replay_dead_job moved to a new id.
create or replace function better_supabase.get_job(queue text, job_id bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  found jsonb;
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is not null then
    execute format($q$
      select jsonb_build_object(
        'queue', %L,
        'id', msg_id,
        'state', case when read_ct > 0 and vt > clock_timestamp() and not message ? 'last_error' then 'running' else 'waiting' end,
        'attempts', read_ct,
        'enqueuedAt', enqueued_at,
        'lastError', message ->> 'last_error',
        'maxAttempts', coalesce((message ->> 'max_attempts')::integer, 5))
      from pgmq.%I where msg_id = $1$q$, queue, 'q_' || queue)
      into found using job_id;
    if found is not null then
      return found;
    end if;
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'a_' || queue)) is not null then
    execute format($q$
      select jsonb_build_object(
        'queue', %L,
        'id', msg_id,
        'state', case when message ? 'dead' then 'dead' else 'done' end,
        'attempts', read_ct,
        'enqueuedAt', enqueued_at,
        'finishedAt', archived_at,
        'lastError', message ->> 'last_error',
        'maxAttempts', coalesce((message ->> 'max_attempts')::integer, 5),
        'outcome', message ->> 'outcome',
        'skipReason', message ->> 'skip_reason')
      from pgmq.%I where msg_id = $1$q$, queue, 'a_' || queue)
      into found using job_id;
    if found is not null then
      return found;
    end if;
  end if;
  return null;
end;
$$;

-- A queue's dead letters, newest first, before before_id when given.
create or replace function better_supabase.list_dead_jobs(queue text, max_rows integer default 100, before_id bigint default null)
returns table (id bigint, attempts integer, enqueued_at timestamptz, died_at timestamptz, message jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'a_' || queue)) is null then
    return;
  end if;
  return query execute format(
    'select a.msg_id, a.read_ct, a.enqueued_at, a.archived_at, a.message from pgmq.%I a
     where a.message ? ''dead'' and ($2 is null or a.msg_id < $2)
     order by a.msg_id desc limit least(greatest($1, 1), 1000)',
    'a_' || queue
  ) using max_rows, before_id;
end;
$$;

-- Enqueues dead letters again: the ids given, or the newest batch of them.
-- Returns how many went back on the queue.
create or replace function better_supabase.retry_dead_jobs(queue text, ids bigint[] default null, batch integer default 1000)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  dead_id bigint;
  retried integer := 0;
begin
  for dead_id in
    select d.id from better_supabase.list_dead_jobs(queue, batch) d where ids is null
    union all
    select unnest(ids) where ids is not null
  loop
    if better_supabase.replay_dead_job(queue, dead_id) is not null then
      retried := retried + 1;
    end if;
  end loop;
  return retried;
end;
$$;

-- Counts for many queues in one round trip, matching job_queue_stats(queue).
create or replace function better_supabase.job_queue_stats_many(queues text[])
returns table (queue text, ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language sql
stable
security invoker
set search_path = ''
as $$
  select q.name, s.ready, s.in_flight, s.delayed, s.dead, s.oldest_age_seconds
  from (
    select distinct u.name
    from unnest(coalesce(job_queue_stats_many.queues, '{}')) as u(name)
  ) q
  cross join lateral better_supabase.job_queue_stats(q.name) s;
$$;

create or replace function better_supabase.schedule_has_work(probe text)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  v_probe regprocedure := pg_catalog.to_regprocedure(probe || '()');
  v_work boolean;
begin
  if v_probe is null then
    return true;
  end if;
  execute format('select %s()', v_probe::oid::regproc) into v_work;
  return coalesce(v_work, true);
exception when others then
  return true;
end;
$$;

-- Whether the drain scheduler understands a schedule: five cron fields (lists,
-- ranges, steps, JAN or MON names) inside their ranges, a macro such as @daily,
-- or an interval such as 5 minutes. assertCron in TypeScript applies the same rules.
create or replace function better_supabase.cron_schedule_valid(schedule text)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_text text := btrim(coalesce(schedule, ''), E' \t\r\n');
  v_fields text[];
  v_field text;
  v_part text;
  v_match text[];
  v_min integer;
  v_max integer;
  v_from numeric;
  v_to numeric;
  v_step numeric;
  v_mins constant integer[] := array[0, 0, 1, 1, 0];
  v_maxes constant integer[] := array[59, 23, 31, 12, 7];
  v_months constant text[] := array['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  v_days constant text[] := array['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
begin
  if lower(v_text) in ('@yearly', '@annually', '@monthly', '@weekly', '@daily', '@midnight', '@hourly') then
    return true;
  end if;
  v_match := regexp_match(v_text, '^([0-9]+)[[:space:]]+(second|minute|hour)s?$', 'i');
  if v_match is not null then
    return v_match[1]::numeric >= 1;
  end if;
  v_fields := regexp_split_to_array(v_text, '[[:space:]]+');
  if cardinality(v_fields) <> 5 then
    return false;
  end if;
  for i in 1..5 loop
    v_field := lower(v_fields[i]);
    if i = 4 then
      for n in 1..12 loop
        v_field := replace(v_field, v_months[n], n::text);
      end loop;
    elsif i = 5 then
      for n in 1..7 loop
        v_field := replace(v_field, v_days[n], (n - 1)::text);
      end loop;
    end if;
    v_min := v_mins[i];
    v_max := v_maxes[i];
    foreach v_part in array string_to_array(v_field, ',') loop
      v_match := regexp_match(v_part, '^(\*|([0-9]+)(-([0-9]+))?)(/([0-9]+))?$');
      if v_match is null then
        return false;
      end if;
      v_step := coalesce(v_match[6]::numeric, 1);
      if v_match[1] = '*' then
        v_from := v_min;
        v_to := v_max;
      else
        v_from := v_match[2]::numeric;
        v_to := coalesce(v_match[4]::numeric, case when v_match[6] is null then v_from else v_max end);
      end if;
      if v_step < 1 or v_from < v_min or v_to > v_max or v_from > v_to then
        return false;
      end if;
    end loop;
  end loop;
  return true;
end;
$$;

-- Recurring jobs with pg_cron, in cron.timezone (UTC unless the project changed it):
-- select better_supabase.schedule_job('nightly-digest', '0 3 * * *', 'emails', '{"kind": "digest"}');
-- For another time zone or a tenant per schedule, set
-- blocks.queue.options.scheduler to "drain".
create or replace function better_supabase.schedule_job(
  job_name text,
  schedule text,
  queue text,
  payload jsonb default '{}',
  timezone text default 'UTC',
  next_run timestamptz default null,
  tenant text default null,
  probe text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  -- pg_cron is optional: its functions are looked up, not named, so
  -- plpgsql_check (supabase db lint) passes without the extension.
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
  v_id bigint;
begin
  if tenant is not null then
    raise exception 'pg_cron schedules have no tenant; set blocks.queue.options.scheduler to "drain" to keep one per schedule';
  end if;
  if v_schedule is null then
    raise exception 'schedule_job needs pg_cron: create extension pg_cron with schema pg_catalog, or set blocks.queue.options.scheduler to "drain"';
  end if;
  if timezone <> 'UTC' then
    raise exception 'pg_cron runs schedules in cron.timezone, not %; set blocks.queue.options.scheduler to "drain" for per-schedule time zones', timezone;
  end if;
  perform better_supabase.ensure_job_queue(queue);
  if probe is not null and not exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid = pg_catalog.to_regprocedure(probe || '()') and p.prorettype = 'boolean'::regtype
  ) then
    raise exception 'The probe % is not a function without arguments that returns boolean', probe using errcode = '22023';
  end if;
  begin
    execute format('select %s($1::text, $2::text, $3::text)', v_schedule::oid::regproc)
      into v_id
      using job_name, schedule, format('select better_supabase.enqueue_job(%L, %L::jsonb)', queue, payload::text)
        || case when probe is null then '' else format(' where better_supabase.schedule_has_work(%L)', probe) end;
  exception when others then
    if sqlerrm ilike '%invalid schedule%' then
      raise exception 'Invalid schedule %: %', schedule, sqlerrm
        using errcode = '22023', hint = 'SCHEDULE_INVALID';
    end if;
    raise;
  end;
  return v_id;
end;
$$;

create or replace function better_supabase.unschedule_job(job_name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_unschedule regprocedure := pg_catalog.to_regprocedure('cron.unschedule(text)');
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
  v_found boolean;
  v_removed boolean;
begin
  if v_unschedule is null or v_jobs is null then
    return false;
  end if;
  -- cron.unschedule raises for a name it doesn't know.
  execute format('select exists (select 1 from %s j where j.jobname = $1)', v_jobs)
    into v_found
    using job_name;
  if not v_found then
    return false;
  end if;
  execute format('select %s($1::text)', v_unschedule::oid::regproc)
    into v_removed
    using job_name;
  return v_removed;
end;
$$;

-- pg_cron enqueues the runs itself, so the drain route has no schedules to claim.
create or replace function better_supabase.claim_due_schedules(lease integer default 60, batch integer default 100)
returns table (job_name text, schedule text, timezone text, queue text, payload jsonb, next_run timestamptz, first_after timestamptz)
language sql
security definer
set search_path = ''
as $$
  select null::text, null::text, null::text, null::text, null::jsonb, null::timestamptz, null::timestamptz where false;
$$;

create or replace function better_supabase.advance_schedule(job_name text, ran timestamptz, next_run timestamptz)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select false;
$$;

-- pg_cron's jobs whose name starts with name_prefix. pg_cron keeps no queue,
-- payload, tenant or next run, so those are null.
create or replace function better_supabase.list_schedules(name_prefix text default null, for_tenant text default null)
returns table (job_name text, schedule text, timezone text, queue text, tenant text, next_run timestamptz, last_run timestamptz, lock_expires_at timestamptz, created_at timestamptz, payload jsonb, probe text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
begin
  if v_jobs is null or list_schedules.for_tenant is not null then
    return;
  end if;
  return query execute format(
    'select j.jobname::text, j.schedule::text, ''UTC''::text, null::text, null::text, null::timestamptz, null::timestamptz, null::timestamptz, null::timestamptz, null::jsonb, null::text
     from %s j where $1 is null or starts_with(j.jobname, $1) order by j.jobname', v_jobs)
    using name_prefix;
end;
$$;

-- pg_cron schedules have no tenant, so there is nothing to remove.
create or replace function better_supabase.unschedule_tenant(tenant text)
returns integer
language sql
security definer
set search_path = ''
as $$
  select 0;
$$;

-- Supabase Cron as the clock: with blocks.queue.options.httpTick, pg_cron calls
-- this every minute (job bsb_jobs_tick). It posts to the URL in the Vault secret
-- jobs_tick_url (the drain route on pgmq, jobs.schedulesRoute on Vercel Queues)
-- with the bearer token in jobs_tick_token, usually CRON_SECRET. Returns the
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
    into v_url using 'jobs_tick_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
    into v_token using 'jobs_tick_token';
  if coalesce(v_url, '') = '' or coalesce(v_token, '') = '' then
    raise warning 'http_tick skipped: set the Vault secrets jobs_tick_url and jobs_tick_token';
    return null;
  end if;
  -- 55 seconds: the drain route runs for up to a minute, and the next tick
  -- comes a minute later. A refused URL or a pg_net backlog of more than 30
  -- seconds skips this tick with a warning, as a missing secret does.
  v_id := better_supabase.http_post(
    url := v_url,
    body := '{}'::jsonb,
    headers := jsonb_build_object(
      'content-type', 'application/json',
      'authorization', 'Bearer ' || v_token
    ),
    timeout_ms := 55000,
    source := 'queue.http_tick',
    max_wait_seconds := 30,
    skip_on_reject := true
  );
  return v_id;
end;
$$;

-- Leases: claim_lease answers claimed (the caller holds it until expires_at),
-- busy (another holder does; retry_after_ms says when it ends) or completed
-- (a holder finished it, and it stays finished until its keep time ends).
create table "better_supabase"."job_leases" (
  "scope" text not null default '',
  "key" text not null,
  "holder" uuid not null,
  "state" text not null default 'held' constraint bsb_job_leases_state_check check ("state" in ('held', 'completed')),
  "expires_at" timestamptz not null,
  primary key ("scope", "key")
);
alter table "better_supabase"."job_leases" enable row level security;
revoke all on "better_supabase"."job_leases" from public, anon, authenticated;
grant all on "better_supabase"."job_leases" to service_role;

create or replace function better_supabase.claim_lease(scope text, key text, lease_seconds integer default 60)
returns table (lease_state text, lease_holder uuid, lease_expires_at timestamptz, retry_after_ms integer)
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
declare
  token uuid := gen_random_uuid();
  lease_expires_at timestamptz := now() + make_interval(secs => greatest(coalesce(lease_seconds, 60), 1));
  taken "better_supabase"."job_leases"%rowtype;
begin
  -- A held lease that ran out, or a completed one past its keep time, is taken
  -- over; the new holder token makes the former holder's calls return false.
  insert into "better_supabase"."job_leases" as l ("scope", "key", "holder", "state", "expires_at")
  values (scope, key, token, 'held', lease_expires_at)
  on conflict ("scope", "key") do update
    set "holder" = excluded."holder", "state" = 'held', "expires_at" = excluded."expires_at"
    where l."expires_at" <= now()
  returning * into taken;
  if found then
    return query select 'claimed'::text, token, lease_expires_at, 0;
    return;
  end if;

  select * into taken from "better_supabase"."job_leases" l
  where l."scope" = claim_lease.scope and l."key" = claim_lease.key;
  if not found then
    -- Released between the insert and the read: the caller can retry at once.
    return query select 'busy'::text, null::uuid, null::timestamptz, 0;
    return;
  end if;
  return query select
    case when taken."state" = 'completed' then 'completed' else 'busy' end,
    null::uuid,
    taken."expires_at",
    greatest(ceil(extract(epoch from taken."expires_at" - now()) * 1000)::integer, 0);
end;
$$;

-- Moves the expiry of a held lease the holder still has; false once it ran out
-- or another holder took it over.
create or replace function better_supabase.extend_lease_claim(scope text, key text, holder uuid, lease_seconds integer default 60)
returns boolean
language sql
set search_path = ''
as $$
  with extended as (
    update "better_supabase"."job_leases" l
    set "expires_at" = now() + make_interval(secs => greatest(coalesce(extend_lease_claim.lease_seconds, 60), 1))
    where l."scope" = extend_lease_claim.scope and l."key" = extend_lease_claim.key
      and l."holder" = extend_lease_claim.holder and l."state" = 'held'
      and l."expires_at" > now()
    returning 1
  )
  select exists (select 1 from extended)
$$;

-- Marks the work done: later claims answer completed for keep_seconds (a day by
-- default), then the key can be claimed again. False when another holder took
-- the lease over.
create or replace function better_supabase.complete_lease(scope text, key text, holder uuid, keep_seconds integer default 86400)
returns boolean
language sql
set search_path = ''
as $$
  with done as (
    update "better_supabase"."job_leases" l
    set "state" = 'completed',
        "expires_at" = now() + make_interval(secs => greatest(coalesce(complete_lease.keep_seconds, 86400), 1))
    where l."scope" = complete_lease.scope and l."key" = complete_lease.key
      and l."holder" = complete_lease.holder and l."state" = 'held'
    returning 1
  )
  select exists (select 1 from done)
$$;

-- On failure: gives the lease up so the next claim succeeds at once. False when
-- another holder has it now, or it was completed.
create or replace function better_supabase.release_lease_claim(scope text, key text, holder uuid)
returns boolean
language sql
set search_path = ''
as $$
  with released as (
    delete from "better_supabase"."job_leases" l
    where l."scope" = release_lease_claim.scope and l."key" = release_lease_claim.key
      and l."holder" = release_lease_claim.holder and l."state" = 'held'
    returning 1
  )
  select exists (select 1 from released)
$$;

revoke execute on function better_supabase.index_job_queue(text) from public, anon, authenticated;
grant execute on function better_supabase.index_job_queue(text) to service_role;
revoke execute on function better_supabase.ensure_job_queue(text) from public, anon, authenticated;
grant execute on function better_supabase.ensure_job_queue(text) to service_role;
revoke execute on function better_supabase.enqueue_job(text, jsonb, integer, integer, text, boolean) from public, anon, authenticated;
grant execute on function better_supabase.enqueue_job(text, jsonb, integer, integer, text, boolean) to service_role;
revoke execute on function better_supabase.enqueue_job_once(text, jsonb, text, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.enqueue_job_once(text, jsonb, text, integer, integer) to service_role;
revoke execute on function better_supabase.claim_jobs(text, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_jobs(text, integer, integer) to service_role;
revoke execute on function better_supabase.ready_job_queues(text[]) from public, anon, authenticated;
grant execute on function better_supabase.ready_job_queues(text[]) to service_role;
revoke execute on function better_supabase.complete_job(text, bigint, integer, text, text) from public, anon, authenticated;
grant execute on function better_supabase.complete_job(text, bigint, integer, text, text) to service_role;
revoke execute on function better_supabase.fail_job(text, bigint, integer, text, integer, boolean) from public, anon, authenticated;
grant execute on function better_supabase.fail_job(text, bigint, integer, text, integer, boolean) to service_role;
revoke execute on function better_supabase.extend_job_lease(text, bigint, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.extend_job_lease(text, bigint, integer, integer) to service_role;
revoke execute on function better_supabase.schedule_job(text, text, text, jsonb, text, timestamptz, text, text) from public, anon, authenticated;
grant execute on function better_supabase.schedule_job(text, text, text, jsonb, text, timestamptz, text, text) to service_role;
revoke execute on function better_supabase.schedule_has_work(text) from public, anon, authenticated;
grant execute on function better_supabase.schedule_has_work(text) to service_role;
revoke execute on function better_supabase.cron_schedule_valid(text) from public, anon, authenticated;
grant execute on function better_supabase.cron_schedule_valid(text) to service_role;
revoke execute on function better_supabase.unschedule_job(text) from public, anon, authenticated;
grant execute on function better_supabase.unschedule_job(text) to service_role;
revoke execute on function better_supabase.list_schedules(text, text) from public, anon, authenticated;
grant execute on function better_supabase.list_schedules(text, text) to service_role;
revoke execute on function better_supabase.unschedule_tenant(text) from public, anon, authenticated;
grant execute on function better_supabase.unschedule_tenant(text) to service_role;
revoke execute on function better_supabase.claim_due_schedules(integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_due_schedules(integer, integer) to service_role;
revoke execute on function better_supabase.advance_schedule(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function better_supabase.advance_schedule(text, timestamptz, timestamptz) to service_role;
revoke execute on function better_supabase.purge_job_archive(text, interval, integer, interval) from public, anon, authenticated;
grant execute on function better_supabase.purge_job_archive(text, interval, integer, interval) to service_role;
revoke execute on function better_supabase.replay_dead_job(text, bigint) from public, anon, authenticated;
grant execute on function better_supabase.replay_dead_job(text, bigint) to service_role;
revoke execute on function better_supabase.job_queue_stats(text) from public, anon, authenticated;
grant execute on function better_supabase.job_queue_stats(text) to service_role;
revoke execute on function better_supabase.job_queue_stats_many(text[]) from public, anon, authenticated;
grant execute on function better_supabase.job_queue_stats_many(text[]) to service_role;
revoke execute on function better_supabase.get_job(text, bigint) from public, anon, authenticated;
grant execute on function better_supabase.get_job(text, bigint) to service_role;
revoke execute on function better_supabase.list_dead_jobs(text, integer, bigint) from public, anon, authenticated;
grant execute on function better_supabase.list_dead_jobs(text, integer, bigint) to service_role;
revoke execute on function better_supabase.retry_dead_jobs(text, bigint[], integer) from public, anon, authenticated;
grant execute on function better_supabase.retry_dead_jobs(text, bigint[], integer) to service_role;
revoke execute on function better_supabase.http_tick() from public, anon, authenticated;
grant execute on function better_supabase.http_tick() to service_role;
revoke execute on function better_supabase.claim_lease(text, text, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_lease(text, text, integer) to service_role;
revoke execute on function better_supabase.extend_lease_claim(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function better_supabase.extend_lease_claim(text, text, uuid, integer) to service_role;
revoke execute on function better_supabase.complete_lease(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function better_supabase.complete_lease(text, text, uuid, integer) to service_role;
revoke execute on function better_supabase.release_lease_claim(text, text, uuid) from public, anon, authenticated;
grant execute on function better_supabase.release_lease_claim(text, text, uuid) to service_role;

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_007_queue.sql
-- better-supabase module: queue
-- @bsb-block-data queue
-- @bsb-hash sha256:c02fb32a64f2b61affc75ef70c18c3c1f906d64718f393dc17348ea969818b0c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgmq";

-- Indexes the queues that existed before the module.
select better_supabase.index_job_queue(q.queue_name) from pgmq.list_queues() q;

insert into better_supabase.blocks (name, version, mode)
values ('queue', 18, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_007_queue.sql
-- better-supabase module: queue
-- @bsb-block queue@18 managed
-- @bsb-hash sha256:6946c0152a24e0bedfc3b6cac3d6b888f3023424df83b8b82ef7c002bf337045
-- Typed jobs on Supabase Queues (pgmq) or a plain table (blocks.queue.options.backend): leases, retries with backoff, dead letters, deduplication keys, queue stats, and schedules with pg_cron or the drain route.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Supabase Queues. Messages are {payload, max_attempts, dedupe_key?, last_error?};
-- pgmq's read_ct is the attempt number and vt the lease.
create extension if not exists pgmq;

-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function better_supabase.job_queue_notify()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', pg_catalog.json_build_object('kind', 'queue', 'queue', tg_argv[0])::text);
  end if;
  return null;
end;
$$;
revoke all on function better_supabase.job_queue_notify() from public;

-- Deduplicated enqueues look the key up under an advisory lock, so each
-- queue table and its archive (enqueue_job_once) get a partial index on it.
-- Each queue table also gets the statement trigger that notifies
-- better_supabase_work, and autovacuum settings for a table whose rows all
-- turn over.
create or replace function better_supabase.index_job_queue(queue text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  execute format(
    'create or replace trigger bsb_notify_work after insert on pgmq.%I referencing new table as new_rows for each statement execute function better_supabase.job_queue_notify(%L)',
    'q_' || queue,
    queue
  );
  -- pgmq sets no storage options. Every claim and archive leaves a dead row,
  -- so vacuum after 1,000 of them instead of after 20% of the table.
  execute format(
    'alter table pgmq.%I set (autovacuum_vacuum_scale_factor = 0, autovacuum_vacuum_threshold = 1000, autovacuum_analyze_scale_factor = 0, autovacuum_analyze_threshold = 1000)',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I ((message ->> ''dedupe_key'')) where message ? ''dedupe_key''',
    'q_' || queue || '_dedupe_idx',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (vt)',
    'q_' || queue || '_vt_idx',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I ((message ->> ''dedupe_key'')) where message ? ''dedupe_key''',
    'a_' || queue || '_dedupe_idx',
    'a_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (msg_id desc) where message ? ''dead''',
    'a_' || queue || '_dead_idx',
    'a_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (archived_at)',
    'a_' || queue || '_archived_at_idx',
    'a_' || queue
  );
end;
$$;

-- Queue names: lowercase letters, digits and underscores (pgmq's rule).
create or replace function better_supabase.ensure_job_queue(queue text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
    -- Two first enqueues can both see no queue; the slower create then fails.
    begin
      perform pgmq.create(queue);
    exception when unique_violation or duplicate_table or duplicate_object then
      if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
        raise;
      end if;
    end;
    perform better_supabase.index_job_queue(queue);
  end if;
end;
$$;

-- While a message with dedupe_key is waiting or running, enqueueing again
-- returns its id, and a waiting message moves to the earlier of its time and
-- the new delay. With dedupe_running false only a message no worker has
-- claimed yet counts, so a change made during a run queues one follow-up.
create or replace function better_supabase.enqueue_job(
  queue text,
  payload jsonb default '{}',
  delay integer default 0,
  max_attempts integer default 5,
  dedupe_key text default null,
  dedupe_running boolean default true
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing bigint;
begin
  perform better_supabase.ensure_job_queue(queue);
  if dedupe_key is not null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(queue), pg_catalog.hashtext(dedupe_key));
    execute format('select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 and ($2 or read_ct = 0) limit 1', 'q_' || queue)
      into existing using dedupe_key, dedupe_running;
    if existing is not null then
      -- A message nobody has read yet moves earlier when this enqueue is due
      -- sooner, never later.
      execute format('update pgmq.%I set vt = least(vt, clock_timestamp() + make_interval(secs => $2)) where msg_id = $1 and read_ct = 0', 'q_' || queue)
        using existing, greatest(delay, 0);
      return existing;
    end if;
  end if;
  return (
    select pgmq.send(
      queue,
      jsonb_build_object('payload', payload, 'max_attempts', max_attempts)
        || case when dedupe_key is null then '{}'::jsonb else jsonb_build_object('dedupe_key', dedupe_key) end,
      greatest(delay, 0)
    )
  );
end;
$$;

-- Enqueues once per dedupe_key: while a message with the key is waiting,
-- running or still archived (until purge_job_archive removes it), returns
-- its id with duplicate true instead.
create or replace function better_supabase.enqueue_job_once(
  queue text,
  payload jsonb,
  dedupe_key text,
  delay integer default 0,
  max_attempts integer default 5
)
returns table (id bigint, duplicate boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing bigint;
begin
  if dedupe_key is null then
    raise exception 'enqueue_job_once needs a dedupe_key' using errcode = '22004';
  end if;
  perform better_supabase.ensure_job_queue(queue);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(queue), pg_catalog.hashtext(dedupe_key));
  execute format('select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 union all select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 limit 1', 'q_' || queue, 'a_' || queue)
    into existing using dedupe_key;
  if existing is not null then
    id := existing;
    duplicate := true;
  else
    id := better_supabase.enqueue_job(queue, payload, delay, max_attempts, dedupe_key);
    duplicate := false;
  end if;
  return next;
end;
$$;

-- A message read past max_attempts lost its worker on the last attempt
-- (fail_job archives it otherwise), so the claim archives it as dead.
-- The claim goes through pgmq.read, the official Queues API. pgmq.read orders
-- by msg_id, so delayed and backed-off messages at the head make each claim
-- walk past them (5.9 ms against 0.010 ms with 100,000 delayed messages ahead);
-- pgmq/pgmq#606 tracks a (vt, msg_id) order and index in pgmq itself, which
-- this claim picks up without a change. Call it once per transaction, since
-- claims that pile up in one transaction get slower with each one (720 against
-- 78 microseconds per message at 10,000), and claim a batch for cheap handlers.
create or replace function better_supabase.claim_jobs(queue text, lease integer default 300, batch integer default 1)
returns table (id bigint, attempts integer, enqueued_at timestamptz, visible_until timestamptz, message jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  dead bigint[] := '{}';
begin
  perform better_supabase.ensure_job_queue(queue);
  for r in select * from pgmq.read(queue, lease, batch) loop
    if r.read_ct > coalesce((r.message ->> 'max_attempts')::integer, 5) then
      dead := dead || r.msg_id;
    else
      id := r.msg_id;
      attempts := r.read_ct;
      enqueued_at := r.enqueued_at;
      visible_until := r.vt;
      message := r.message;
      return next;
    end if;
  end loop;
  if cardinality(dead) > 0 then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', ''The lease ran out on the last attempt'', ''dead'', true) where msg_id = any ($1)', 'q_' || queue)
      using dead;
    perform pgmq.archive(queue, dead);
  end if;
end;
$$;

-- The queues among queues that have a message claim_jobs takes now, so a
-- drain skips the empty ones in one round trip. A queue without its pgmq
-- table has none.
create or replace function better_supabase.ready_job_queues(queues text[])
returns table (queue text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_name text;
  v_ready boolean;
begin
  foreach v_name in array coalesce(queues, '{}') loop
    if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || v_name)) is not null then
      execute format('select exists (select 1 from pgmq.%I where vt <= clock_timestamp())', 'q_' || v_name)
        into v_ready;
      if v_ready then
        queue := v_name;
        return next;
      end if;
    end if;
  end loop;
end;
$$;

-- Each claim bumps read_ct, so a stale worker (its lease expired and another
-- worker claimed the message) no longer matches and gets false / null.

create or replace function better_supabase.complete_job(
  queue text,
  job_id bigint,
  attempt integer,
  outcome text default null,
  note text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if complete_job.outcome is not null and complete_job.outcome <> 'skipped' then
    raise exception 'outcome must be skipped or null' using errcode = '22023', hint = 'QUEUE_OUTCOME_INVALID';
  end if;
  if hit is null then
    return false;
  end if;
  if complete_job.outcome is not null then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''outcome'', $2::text) || case when $3::text is null then ''{}''::jsonb else jsonb_build_object(''skip_reason'', $3::text) end where msg_id = $1', 'q_' || queue)
      using job_id, complete_job.outcome, left(complete_job.note, 4000);
  end if;
  return pgmq.archive(queue, job_id);
end;
$$;

-- Retries with exponential backoff and full jitter (a random wait up to 10s,
-- 20s, 40s, ... at most an hour) until max_attempts, then archives the
-- message with dead = true.

create or replace function better_supabase.fail_job(
  queue text,
  job_id bigint,
  attempt integer,
  error text,
  retry_in integer default null,
  permanent boolean default false
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg jsonb;
begin
  execute format('select message from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into msg using job_id, attempt;
  if msg is null then
    return null;
  end if;
  if coalesce(fail_job.permanent, false) or attempt >= coalesce((msg ->> 'max_attempts')::integer, 5) then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', $2::text, ''dead'', true, ''dead_reason'', $3::text) where msg_id = $1', 'q_' || queue)
      using job_id, left(error, 4000), case when coalesce(fail_job.permanent, false) then 'permanent' else 'attempts' end;
    perform pgmq.archive(queue, job_id);
    return 'dead';
  end if;
  execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', $2::text), vt = clock_timestamp() + make_interval(secs => $3) where msg_id = $1', 'q_' || queue)
    using job_id, left(error, 4000), coalesce(retry_in, 1 + floor(random() * least(3600, 10 * power(2, attempt - 1)))::integer);
  return 'queued';
end;
$$;

create or replace function better_supabase.extend_job_lease(queue text, job_id bigint, attempt integer, lease integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if hit is null then
    return false;
  end if;
  perform pgmq.set_vt(queue, job_id, lease);
  return true;
end;
$$;

-- pgmq keeps completed and dead messages in pgmq.a_<queue>. Deletes up to
-- batch of them archived longer than older_than, or dead_older_than for dead
-- letters, which are kept longer so they can be replayed.
create or replace function better_supabase.purge_job_archive(
  queue text,
  older_than interval default '7 days',
  batch integer default 10000,
  dead_older_than interval default '30 days'
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  purged integer;
begin
  if "better_supabase"."is_held_memo"('job_archive', (null)::text) then
    return 0;
  end if;
  older_than := coalesce("better_supabase"."retention_for_memo"('job_archive', (null)::text), older_than);
  dead_older_than := coalesce("better_supabase"."retention_for_memo"('job_archive', (null)::text), dead_older_than);
  execute format(
    'with purged as (delete from pgmq.%1$I where msg_id in (select a.msg_id from pgmq.%1$I a where a.archived_at < now() - case when a.message ? ''dead'' then $3 else $1 end order by a.msg_id limit $2) returning 1) select count(*)::integer from purged',
    'a_' || queue
  ) into purged using older_than, batch, dead_older_than;
  return purged;
end;
$$;

-- Enqueues a dead letter again with its payload, attempts and dedupe key,
-- and removes it from the archive. Returns the new id, or null when job_id
-- is not a dead letter of the queue.
create or replace function better_supabase.replay_dead_job(queue text, job_id bigint)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg jsonb;
begin
  perform better_supabase.ensure_job_queue(queue);
  execute format('delete from pgmq.%I where msg_id = $1 and message ? ''dead'' returning message', 'a_' || queue)
    into msg using job_id;
  if msg is null then
    return null;
  end if;
  return better_supabase.enqueue_job(
    queue,
    coalesce(msg -> 'payload', '{}'),
    0,
    coalesce((msg ->> 'max_attempts')::integer, 5),
    msg ->> 'dedupe_key'
  );
end;
$$;

-- Counts for an admin page: ready (visible now), in flight (claimed, or
-- waiting out a retry backoff), delayed (enqueued for later, never claimed),
-- dead letters, and the age of the oldest message not yet done.
create or replace function better_supabase.job_queue_stats(queue text)
returns table (ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
    return query select 0::bigint, 0::bigint, 0::bigint, 0::bigint, null::double precision;
    return;
  end if;
  return query execute format(
    'select count(*) filter (where q.vt <= clock_timestamp()),
       count(*) filter (where q.vt > clock_timestamp() and q.read_ct > 0),
       count(*) filter (where q.vt > clock_timestamp() and q.read_ct = 0),
       (select count(*) from pgmq.%2$I a where a.message ? ''dead''),
       extract(epoch from clock_timestamp() - min(q.enqueued_at))::double precision
     from pgmq.%1$I q',
    'q_' || queue, 'a_' || queue
  );
end;
$$;

-- One message's state without its payload: waiting, running, done or dead.
-- Null when the id is unknown or purge_job_archive removed it, and for a dead
-- letter that replay_dead_job moved to a new id.
create or replace function better_supabase.get_job(queue text, job_id bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  found jsonb;
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is not null then
    execute format($q$
      select jsonb_build_object(
        'queue', %L,
        'id', msg_id,
        'state', case when read_ct > 0 and vt > clock_timestamp() and not message ? 'last_error' then 'running' else 'waiting' end,
        'attempts', read_ct,
        'enqueuedAt', enqueued_at,
        'lastError', message ->> 'last_error',
        'maxAttempts', coalesce((message ->> 'max_attempts')::integer, 5))
      from pgmq.%I where msg_id = $1$q$, queue, 'q_' || queue)
      into found using job_id;
    if found is not null then
      return found;
    end if;
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'a_' || queue)) is not null then
    execute format($q$
      select jsonb_build_object(
        'queue', %L,
        'id', msg_id,
        'state', case when message ? 'dead' then 'dead' else 'done' end,
        'attempts', read_ct,
        'enqueuedAt', enqueued_at,
        'finishedAt', archived_at,
        'lastError', message ->> 'last_error',
        'maxAttempts', coalesce((message ->> 'max_attempts')::integer, 5),
        'outcome', message ->> 'outcome',
        'skipReason', message ->> 'skip_reason')
      from pgmq.%I where msg_id = $1$q$, queue, 'a_' || queue)
      into found using job_id;
    if found is not null then
      return found;
    end if;
  end if;
  return null;
end;
$$;

-- A queue's dead letters, newest first, before before_id when given.
create or replace function better_supabase.list_dead_jobs(queue text, max_rows integer default 100, before_id bigint default null)
returns table (id bigint, attempts integer, enqueued_at timestamptz, died_at timestamptz, message jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'a_' || queue)) is null then
    return;
  end if;
  return query execute format(
    'select a.msg_id, a.read_ct, a.enqueued_at, a.archived_at, a.message from pgmq.%I a
     where a.message ? ''dead'' and ($2 is null or a.msg_id < $2)
     order by a.msg_id desc limit least(greatest($1, 1), 1000)',
    'a_' || queue
  ) using max_rows, before_id;
end;
$$;

-- Enqueues dead letters again: the ids given, or the newest batch of them.
-- Returns how many went back on the queue.
create or replace function better_supabase.retry_dead_jobs(queue text, ids bigint[] default null, batch integer default 1000)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  dead_id bigint;
  retried integer := 0;
begin
  for dead_id in
    select d.id from better_supabase.list_dead_jobs(queue, batch) d where ids is null
    union all
    select unnest(ids) where ids is not null
  loop
    if better_supabase.replay_dead_job(queue, dead_id) is not null then
      retried := retried + 1;
    end if;
  end loop;
  return retried;
end;
$$;

-- Counts for many queues in one round trip, matching job_queue_stats(queue).
create or replace function better_supabase.job_queue_stats_many(queues text[])
returns table (queue text, ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language sql
stable
security invoker
set search_path = ''
as $$
  select q.name, s.ready, s.in_flight, s.delayed, s.dead, s.oldest_age_seconds
  from (
    select distinct u.name
    from unnest(coalesce(job_queue_stats_many.queues, '{}')) as u(name)
  ) q
  cross join lateral better_supabase.job_queue_stats(q.name) s;
$$;

create or replace function better_supabase.schedule_has_work(probe text)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  v_probe regprocedure := pg_catalog.to_regprocedure(probe || '()');
  v_work boolean;
begin
  if v_probe is null then
    return true;
  end if;
  execute format('select %s()', v_probe::oid::regproc) into v_work;
  return coalesce(v_work, true);
exception when others then
  return true;
end;
$$;

-- Whether the drain scheduler understands a schedule: five cron fields (lists,
-- ranges, steps, JAN or MON names) inside their ranges, a macro such as @daily,
-- or an interval such as 5 minutes. assertCron in TypeScript applies the same rules.
create or replace function better_supabase.cron_schedule_valid(schedule text)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_text text := btrim(coalesce(schedule, ''), E' \t\r\n');
  v_fields text[];
  v_field text;
  v_part text;
  v_match text[];
  v_min integer;
  v_max integer;
  v_from numeric;
  v_to numeric;
  v_step numeric;
  v_mins constant integer[] := array[0, 0, 1, 1, 0];
  v_maxes constant integer[] := array[59, 23, 31, 12, 7];
  v_months constant text[] := array['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  v_days constant text[] := array['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
begin
  if lower(v_text) in ('@yearly', '@annually', '@monthly', '@weekly', '@daily', '@midnight', '@hourly') then
    return true;
  end if;
  v_match := regexp_match(v_text, '^([0-9]+)[[:space:]]+(second|minute|hour)s?$', 'i');
  if v_match is not null then
    return v_match[1]::numeric >= 1;
  end if;
  v_fields := regexp_split_to_array(v_text, '[[:space:]]+');
  if cardinality(v_fields) <> 5 then
    return false;
  end if;
  for i in 1..5 loop
    v_field := lower(v_fields[i]);
    if i = 4 then
      for n in 1..12 loop
        v_field := replace(v_field, v_months[n], n::text);
      end loop;
    elsif i = 5 then
      for n in 1..7 loop
        v_field := replace(v_field, v_days[n], (n - 1)::text);
      end loop;
    end if;
    v_min := v_mins[i];
    v_max := v_maxes[i];
    foreach v_part in array string_to_array(v_field, ',') loop
      v_match := regexp_match(v_part, '^(\*|([0-9]+)(-([0-9]+))?)(/([0-9]+))?$');
      if v_match is null then
        return false;
      end if;
      v_step := coalesce(v_match[6]::numeric, 1);
      if v_match[1] = '*' then
        v_from := v_min;
        v_to := v_max;
      else
        v_from := v_match[2]::numeric;
        v_to := coalesce(v_match[4]::numeric, case when v_match[6] is null then v_from else v_max end);
      end if;
      if v_step < 1 or v_from < v_min or v_to > v_max or v_from > v_to then
        return false;
      end if;
    end loop;
  end loop;
  return true;
end;
$$;

-- Recurring jobs with pg_cron, in cron.timezone (UTC unless the project changed it):
-- select better_supabase.schedule_job('nightly-digest', '0 3 * * *', 'emails', '{"kind": "digest"}');
-- For another time zone or a tenant per schedule, set
-- blocks.queue.options.scheduler to "drain".
create or replace function better_supabase.schedule_job(
  job_name text,
  schedule text,
  queue text,
  payload jsonb default '{}',
  timezone text default 'UTC',
  next_run timestamptz default null,
  tenant text default null,
  probe text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  -- pg_cron is optional: its functions are looked up, not named, so
  -- plpgsql_check (supabase db lint) passes without the extension.
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
  v_id bigint;
begin
  if tenant is not null then
    raise exception 'pg_cron schedules have no tenant; set blocks.queue.options.scheduler to "drain" to keep one per schedule';
  end if;
  if v_schedule is null then
    raise exception 'schedule_job needs pg_cron: create extension pg_cron with schema pg_catalog, or set blocks.queue.options.scheduler to "drain"';
  end if;
  if timezone <> 'UTC' then
    raise exception 'pg_cron runs schedules in cron.timezone, not %; set blocks.queue.options.scheduler to "drain" for per-schedule time zones', timezone;
  end if;
  perform better_supabase.ensure_job_queue(queue);
  if probe is not null and not exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid = pg_catalog.to_regprocedure(probe || '()') and p.prorettype = 'boolean'::regtype
  ) then
    raise exception 'The probe % is not a function without arguments that returns boolean', probe using errcode = '22023';
  end if;
  begin
    execute format('select %s($1::text, $2::text, $3::text)', v_schedule::oid::regproc)
      into v_id
      using job_name, schedule, format('select better_supabase.enqueue_job(%L, %L::jsonb)', queue, payload::text)
        || case when probe is null then '' else format(' where better_supabase.schedule_has_work(%L)', probe) end;
  exception when others then
    if sqlerrm ilike '%invalid schedule%' then
      raise exception 'Invalid schedule %: %', schedule, sqlerrm
        using errcode = '22023', hint = 'SCHEDULE_INVALID';
    end if;
    raise;
  end;
  return v_id;
end;
$$;

create or replace function better_supabase.unschedule_job(job_name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_unschedule regprocedure := pg_catalog.to_regprocedure('cron.unschedule(text)');
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
  v_found boolean;
  v_removed boolean;
begin
  if v_unschedule is null or v_jobs is null then
    return false;
  end if;
  -- cron.unschedule raises for a name it doesn't know.
  execute format('select exists (select 1 from %s j where j.jobname = $1)', v_jobs)
    into v_found
    using job_name;
  if not v_found then
    return false;
  end if;
  execute format('select %s($1::text)', v_unschedule::oid::regproc)
    into v_removed
    using job_name;
  return v_removed;
end;
$$;

-- pg_cron enqueues the runs itself, so the drain route has no schedules to claim.
create or replace function better_supabase.claim_due_schedules(lease integer default 60, batch integer default 100)
returns table (job_name text, schedule text, timezone text, queue text, payload jsonb, next_run timestamptz, first_after timestamptz)
language sql
security definer
set search_path = ''
as $$
  select null::text, null::text, null::text, null::text, null::jsonb, null::timestamptz, null::timestamptz where false;
$$;

create or replace function better_supabase.advance_schedule(job_name text, ran timestamptz, next_run timestamptz)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select false;
$$;

-- pg_cron's jobs whose name starts with name_prefix. pg_cron keeps no queue,
-- payload, tenant or next run, so those are null.
create or replace function better_supabase.list_schedules(name_prefix text default null, for_tenant text default null)
returns table (job_name text, schedule text, timezone text, queue text, tenant text, next_run timestamptz, last_run timestamptz, lock_expires_at timestamptz, created_at timestamptz, payload jsonb, probe text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
begin
  if v_jobs is null or list_schedules.for_tenant is not null then
    return;
  end if;
  return query execute format(
    'select j.jobname::text, j.schedule::text, ''UTC''::text, null::text, null::text, null::timestamptz, null::timestamptz, null::timestamptz, null::timestamptz, null::jsonb, null::text
     from %s j where $1 is null or starts_with(j.jobname, $1) order by j.jobname', v_jobs)
    using name_prefix;
end;
$$;

-- pg_cron schedules have no tenant, so there is nothing to remove.
create or replace function better_supabase.unschedule_tenant(tenant text)
returns integer
language sql
security definer
set search_path = ''
as $$
  select 0;
$$;

-- Supabase Cron as the clock: with blocks.queue.options.httpTick, pg_cron calls
-- this every minute (job bsb_jobs_tick). It posts to the URL in the Vault secret
-- jobs_tick_url (the drain route on pgmq, jobs.schedulesRoute on Vercel Queues)
-- with the bearer token in jobs_tick_token, usually CRON_SECRET. Returns the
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
    into v_url using 'jobs_tick_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
    into v_token using 'jobs_tick_token';
  if coalesce(v_url, '') = '' or coalesce(v_token, '') = '' then
    raise warning 'http_tick skipped: set the Vault secrets jobs_tick_url and jobs_tick_token';
    return null;
  end if;
  -- 55 seconds: the drain route runs for up to a minute, and the next tick
  -- comes a minute later. A refused URL or a pg_net backlog of more than 30
  -- seconds skips this tick with a warning, as a missing secret does.
  v_id := better_supabase.http_post(
    url := v_url,
    body := '{}'::jsonb,
    headers := jsonb_build_object(
      'content-type', 'application/json',
      'authorization', 'Bearer ' || v_token
    ),
    timeout_ms := 55000,
    source := 'queue.http_tick',
    max_wait_seconds := 30,
    skip_on_reject := true
  );
  return v_id;
end;
$$;

-- Leases: claim_lease answers claimed (the caller holds it until expires_at),
-- busy (another holder does; retry_after_ms says when it ends) or completed
-- (a holder finished it, and it stays finished until its keep time ends).
create table "better_supabase"."job_leases" (
  "scope" text not null default '',
  "key" text not null,
  "holder" uuid not null,
  "state" text not null default 'held' constraint bsb_job_leases_state_check check ("state" in ('held', 'completed')),
  "expires_at" timestamptz not null,
  primary key ("scope", "key")
);
alter table "better_supabase"."job_leases" enable row level security;
revoke all on "better_supabase"."job_leases" from public, anon, authenticated;
grant all on "better_supabase"."job_leases" to service_role;

create or replace function better_supabase.claim_lease(scope text, key text, lease_seconds integer default 60)
returns table (lease_state text, lease_holder uuid, lease_expires_at timestamptz, retry_after_ms integer)
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
declare
  token uuid := gen_random_uuid();
  lease_expires_at timestamptz := now() + make_interval(secs => greatest(coalesce(lease_seconds, 60), 1));
  taken "better_supabase"."job_leases"%rowtype;
begin
  -- A held lease that ran out, or a completed one past its keep time, is taken
  -- over; the new holder token makes the former holder's calls return false.
  insert into "better_supabase"."job_leases" as l ("scope", "key", "holder", "state", "expires_at")
  values (scope, key, token, 'held', lease_expires_at)
  on conflict ("scope", "key") do update
    set "holder" = excluded."holder", "state" = 'held', "expires_at" = excluded."expires_at"
    where l."expires_at" <= now()
  returning * into taken;
  if found then
    return query select 'claimed'::text, token, lease_expires_at, 0;
    return;
  end if;

  select * into taken from "better_supabase"."job_leases" l
  where l."scope" = claim_lease.scope and l."key" = claim_lease.key;
  if not found then
    -- Released between the insert and the read: the caller can retry at once.
    return query select 'busy'::text, null::uuid, null::timestamptz, 0;
    return;
  end if;
  return query select
    case when taken."state" = 'completed' then 'completed' else 'busy' end,
    null::uuid,
    taken."expires_at",
    greatest(ceil(extract(epoch from taken."expires_at" - now()) * 1000)::integer, 0);
end;
$$;

-- Moves the expiry of a held lease the holder still has; false once it ran out
-- or another holder took it over.
create or replace function better_supabase.extend_lease_claim(scope text, key text, holder uuid, lease_seconds integer default 60)
returns boolean
language sql
set search_path = ''
as $$
  with extended as (
    update "better_supabase"."job_leases" l
    set "expires_at" = now() + make_interval(secs => greatest(coalesce(extend_lease_claim.lease_seconds, 60), 1))
    where l."scope" = extend_lease_claim.scope and l."key" = extend_lease_claim.key
      and l."holder" = extend_lease_claim.holder and l."state" = 'held'
      and l."expires_at" > now()
    returning 1
  )
  select exists (select 1 from extended)
$$;

-- Marks the work done: later claims answer completed for keep_seconds (a day by
-- default), then the key can be claimed again. False when another holder took
-- the lease over.
create or replace function better_supabase.complete_lease(scope text, key text, holder uuid, keep_seconds integer default 86400)
returns boolean
language sql
set search_path = ''
as $$
  with done as (
    update "better_supabase"."job_leases" l
    set "state" = 'completed',
        "expires_at" = now() + make_interval(secs => greatest(coalesce(complete_lease.keep_seconds, 86400), 1))
    where l."scope" = complete_lease.scope and l."key" = complete_lease.key
      and l."holder" = complete_lease.holder and l."state" = 'held'
    returning 1
  )
  select exists (select 1 from done)
$$;

-- On failure: gives the lease up so the next claim succeeds at once. False when
-- another holder has it now, or it was completed.
create or replace function better_supabase.release_lease_claim(scope text, key text, holder uuid)
returns boolean
language sql
set search_path = ''
as $$
  with released as (
    delete from "better_supabase"."job_leases" l
    where l."scope" = release_lease_claim.scope and l."key" = release_lease_claim.key
      and l."holder" = release_lease_claim.holder and l."state" = 'held'
    returning 1
  )
  select exists (select 1 from released)
$$;

revoke execute on function better_supabase.index_job_queue(text) from public, anon, authenticated;
grant execute on function better_supabase.index_job_queue(text) to service_role;
revoke execute on function better_supabase.ensure_job_queue(text) from public, anon, authenticated;
grant execute on function better_supabase.ensure_job_queue(text) to service_role;
revoke execute on function better_supabase.enqueue_job(text, jsonb, integer, integer, text, boolean) from public, anon, authenticated;
grant execute on function better_supabase.enqueue_job(text, jsonb, integer, integer, text, boolean) to service_role;
revoke execute on function better_supabase.enqueue_job_once(text, jsonb, text, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.enqueue_job_once(text, jsonb, text, integer, integer) to service_role;
revoke execute on function better_supabase.claim_jobs(text, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_jobs(text, integer, integer) to service_role;
revoke execute on function better_supabase.ready_job_queues(text[]) from public, anon, authenticated;
grant execute on function better_supabase.ready_job_queues(text[]) to service_role;
revoke execute on function better_supabase.complete_job(text, bigint, integer, text, text) from public, anon, authenticated;
grant execute on function better_supabase.complete_job(text, bigint, integer, text, text) to service_role;
revoke execute on function better_supabase.fail_job(text, bigint, integer, text, integer, boolean) from public, anon, authenticated;
grant execute on function better_supabase.fail_job(text, bigint, integer, text, integer, boolean) to service_role;
revoke execute on function better_supabase.extend_job_lease(text, bigint, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.extend_job_lease(text, bigint, integer, integer) to service_role;
revoke execute on function better_supabase.schedule_job(text, text, text, jsonb, text, timestamptz, text, text) from public, anon, authenticated;
grant execute on function better_supabase.schedule_job(text, text, text, jsonb, text, timestamptz, text, text) to service_role;
revoke execute on function better_supabase.schedule_has_work(text) from public, anon, authenticated;
grant execute on function better_supabase.schedule_has_work(text) to service_role;
revoke execute on function better_supabase.cron_schedule_valid(text) from public, anon, authenticated;
grant execute on function better_supabase.cron_schedule_valid(text) to service_role;
revoke execute on function better_supabase.unschedule_job(text) from public, anon, authenticated;
grant execute on function better_supabase.unschedule_job(text) to service_role;
revoke execute on function better_supabase.list_schedules(text, text) from public, anon, authenticated;
grant execute on function better_supabase.list_schedules(text, text) to service_role;
revoke execute on function better_supabase.unschedule_tenant(text) from public, anon, authenticated;
grant execute on function better_supabase.unschedule_tenant(text) to service_role;
revoke execute on function better_supabase.claim_due_schedules(integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_due_schedules(integer, integer) to service_role;
revoke execute on function better_supabase.advance_schedule(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function better_supabase.advance_schedule(text, timestamptz, timestamptz) to service_role;
revoke execute on function better_supabase.purge_job_archive(text, interval, integer, interval) from public, anon, authenticated;
grant execute on function better_supabase.purge_job_archive(text, interval, integer, interval) to service_role;
revoke execute on function better_supabase.replay_dead_job(text, bigint) from public, anon, authenticated;
grant execute on function better_supabase.replay_dead_job(text, bigint) to service_role;
revoke execute on function better_supabase.job_queue_stats(text) from public, anon, authenticated;
grant execute on function better_supabase.job_queue_stats(text) to service_role;
revoke execute on function better_supabase.job_queue_stats_many(text[]) from public, anon, authenticated;
grant execute on function better_supabase.job_queue_stats_many(text[]) to service_role;
revoke execute on function better_supabase.get_job(text, bigint) from public, anon, authenticated;
grant execute on function better_supabase.get_job(text, bigint) to service_role;
revoke execute on function better_supabase.list_dead_jobs(text, integer, bigint) from public, anon, authenticated;
grant execute on function better_supabase.list_dead_jobs(text, integer, bigint) to service_role;
revoke execute on function better_supabase.retry_dead_jobs(text, bigint[], integer) from public, anon, authenticated;
grant execute on function better_supabase.retry_dead_jobs(text, bigint[], integer) to service_role;
revoke execute on function better_supabase.http_tick() from public, anon, authenticated;
grant execute on function better_supabase.http_tick() to service_role;
revoke execute on function better_supabase.claim_lease(text, text, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_lease(text, text, integer) to service_role;
revoke execute on function better_supabase.extend_lease_claim(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function better_supabase.extend_lease_claim(text, text, uuid, integer) to service_role;
revoke execute on function better_supabase.complete_lease(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function better_supabase.complete_lease(text, text, uuid, integer) to service_role;
revoke execute on function better_supabase.release_lease_claim(text, text, uuid) from public, anon, authenticated;
grant execute on function better_supabase.release_lease_claim(text, text, uuid) to service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_007_queue.sql
-- better-supabase module: queue
-- @bsb-block-data queue
-- @bsb-hash sha256:c02fb32a64f2b61affc75ef70c18c3c1f906d64718f393dc17348ea969818b0c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgmq";

-- Indexes the queues that existed before the module.
select better_supabase.index_job_queue(q.queue_name) from pgmq.list_queues() q;

insert into better_supabase.blocks (name, version, mode)
values ('queue', 18, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: throws
-- blocks.queue.schema: the queue block always installs in better_supabase. Remove schema.

-- ==== api schema: schema supabase/schemas/900_better_supabase_007_queue.sql
-- better-supabase module: queue
-- @bsb-block queue@18 managed
-- @bsb-hash sha256:c190d076b2de24745ccf925dc4406538e8e98e7c4725b91bbbbc0527d480aa47
-- Typed jobs on Supabase Queues (pgmq) or a plain table (blocks.queue.options.backend): leases, retries with backoff, dead letters, deduplication keys, queue stats, and schedules with pg_cron or the drain route.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Supabase Queues. Messages are {payload, max_attempts, dedupe_key?, last_error?};
-- pgmq's read_ct is the attempt number and vt the lease.
create extension if not exists pgmq;

-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function better_supabase.job_queue_notify()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', pg_catalog.json_build_object('kind', 'queue', 'queue', tg_argv[0])::text);
  end if;
  return null;
end;
$$;
revoke all on function better_supabase.job_queue_notify() from public;

-- Deduplicated enqueues look the key up under an advisory lock, so each
-- queue table and its archive (enqueue_job_once) get a partial index on it.
-- Each queue table also gets the statement trigger that notifies
-- better_supabase_work, and autovacuum settings for a table whose rows all
-- turn over.
create or replace function better_supabase.index_job_queue(queue text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  execute format(
    'create or replace trigger bsb_notify_work after insert on pgmq.%I referencing new table as new_rows for each statement execute function better_supabase.job_queue_notify(%L)',
    'q_' || queue,
    queue
  );
  -- pgmq sets no storage options. Every claim and archive leaves a dead row,
  -- so vacuum after 1,000 of them instead of after 20% of the table.
  execute format(
    'alter table pgmq.%I set (autovacuum_vacuum_scale_factor = 0, autovacuum_vacuum_threshold = 1000, autovacuum_analyze_scale_factor = 0, autovacuum_analyze_threshold = 1000)',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I ((message ->> ''dedupe_key'')) where message ? ''dedupe_key''',
    'q_' || queue || '_dedupe_idx',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (vt)',
    'q_' || queue || '_vt_idx',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I ((message ->> ''dedupe_key'')) where message ? ''dedupe_key''',
    'a_' || queue || '_dedupe_idx',
    'a_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (msg_id desc) where message ? ''dead''',
    'a_' || queue || '_dead_idx',
    'a_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (archived_at)',
    'a_' || queue || '_archived_at_idx',
    'a_' || queue
  );
end;
$$;

-- Queue names: lowercase letters, digits and underscores (pgmq's rule).
create or replace function better_supabase.ensure_job_queue(queue text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
    -- Two first enqueues can both see no queue; the slower create then fails.
    begin
      perform pgmq.create(queue);
    exception when unique_violation or duplicate_table or duplicate_object then
      if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
        raise;
      end if;
    end;
    perform better_supabase.index_job_queue(queue);
  end if;
end;
$$;

-- While a message with dedupe_key is waiting or running, enqueueing again
-- returns its id, and a waiting message moves to the earlier of its time and
-- the new delay. With dedupe_running false only a message no worker has
-- claimed yet counts, so a change made during a run queues one follow-up.
create or replace function better_supabase.enqueue_job(
  queue text,
  payload jsonb default '{}',
  delay integer default 0,
  max_attempts integer default 5,
  dedupe_key text default null,
  dedupe_running boolean default true
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing bigint;
begin
  perform better_supabase.ensure_job_queue(queue);
  if dedupe_key is not null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(queue), pg_catalog.hashtext(dedupe_key));
    execute format('select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 and ($2 or read_ct = 0) limit 1', 'q_' || queue)
      into existing using dedupe_key, dedupe_running;
    if existing is not null then
      -- A message nobody has read yet moves earlier when this enqueue is due
      -- sooner, never later.
      execute format('update pgmq.%I set vt = least(vt, clock_timestamp() + make_interval(secs => $2)) where msg_id = $1 and read_ct = 0', 'q_' || queue)
        using existing, greatest(delay, 0);
      return existing;
    end if;
  end if;
  return (
    select pgmq.send(
      queue,
      jsonb_build_object('payload', payload, 'max_attempts', max_attempts)
        || case when dedupe_key is null then '{}'::jsonb else jsonb_build_object('dedupe_key', dedupe_key) end,
      greatest(delay, 0)
    )
  );
end;
$$;

-- Enqueues once per dedupe_key: while a message with the key is waiting,
-- running or still archived (until purge_job_archive removes it), returns
-- its id with duplicate true instead.
create or replace function better_supabase.enqueue_job_once(
  queue text,
  payload jsonb,
  dedupe_key text,
  delay integer default 0,
  max_attempts integer default 5
)
returns table (id bigint, duplicate boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing bigint;
begin
  if dedupe_key is null then
    raise exception 'enqueue_job_once needs a dedupe_key' using errcode = '22004';
  end if;
  perform better_supabase.ensure_job_queue(queue);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(queue), pg_catalog.hashtext(dedupe_key));
  execute format('select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 union all select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 limit 1', 'q_' || queue, 'a_' || queue)
    into existing using dedupe_key;
  if existing is not null then
    id := existing;
    duplicate := true;
  else
    id := better_supabase.enqueue_job(queue, payload, delay, max_attempts, dedupe_key);
    duplicate := false;
  end if;
  return next;
end;
$$;

-- A message read past max_attempts lost its worker on the last attempt
-- (fail_job archives it otherwise), so the claim archives it as dead.
-- The claim goes through pgmq.read, the official Queues API. pgmq.read orders
-- by msg_id, so delayed and backed-off messages at the head make each claim
-- walk past them (5.9 ms against 0.010 ms with 100,000 delayed messages ahead);
-- pgmq/pgmq#606 tracks a (vt, msg_id) order and index in pgmq itself, which
-- this claim picks up without a change. Call it once per transaction, since
-- claims that pile up in one transaction get slower with each one (720 against
-- 78 microseconds per message at 10,000), and claim a batch for cheap handlers.
create or replace function better_supabase.claim_jobs(queue text, lease integer default 300, batch integer default 1)
returns table (id bigint, attempts integer, enqueued_at timestamptz, visible_until timestamptz, message jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  dead bigint[] := '{}';
begin
  perform better_supabase.ensure_job_queue(queue);
  for r in select * from pgmq.read(queue, lease, batch) loop
    if r.read_ct > coalesce((r.message ->> 'max_attempts')::integer, 5) then
      dead := dead || r.msg_id;
    else
      id := r.msg_id;
      attempts := r.read_ct;
      enqueued_at := r.enqueued_at;
      visible_until := r.vt;
      message := r.message;
      return next;
    end if;
  end loop;
  if cardinality(dead) > 0 then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', ''The lease ran out on the last attempt'', ''dead'', true) where msg_id = any ($1)', 'q_' || queue)
      using dead;
    perform pgmq.archive(queue, dead);
  end if;
end;
$$;

-- The queues among queues that have a message claim_jobs takes now, so a
-- drain skips the empty ones in one round trip. A queue without its pgmq
-- table has none.
create or replace function better_supabase.ready_job_queues(queues text[])
returns table (queue text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_name text;
  v_ready boolean;
begin
  foreach v_name in array coalesce(queues, '{}') loop
    if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || v_name)) is not null then
      execute format('select exists (select 1 from pgmq.%I where vt <= clock_timestamp())', 'q_' || v_name)
        into v_ready;
      if v_ready then
        queue := v_name;
        return next;
      end if;
    end if;
  end loop;
end;
$$;

-- Each claim bumps read_ct, so a stale worker (its lease expired and another
-- worker claimed the message) no longer matches and gets false / null.

create or replace function better_supabase.complete_job(
  queue text,
  job_id bigint,
  attempt integer,
  outcome text default null,
  note text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if complete_job.outcome is not null and complete_job.outcome <> 'skipped' then
    raise exception 'outcome must be skipped or null' using errcode = '22023', hint = 'QUEUE_OUTCOME_INVALID';
  end if;
  if hit is null then
    return false;
  end if;
  if complete_job.outcome is not null then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''outcome'', $2::text) || case when $3::text is null then ''{}''::jsonb else jsonb_build_object(''skip_reason'', $3::text) end where msg_id = $1', 'q_' || queue)
      using job_id, complete_job.outcome, left(complete_job.note, 4000);
  end if;
  return pgmq.archive(queue, job_id);
end;
$$;

-- Retries with exponential backoff and full jitter (a random wait up to 10s,
-- 20s, 40s, ... at most an hour) until max_attempts, then archives the
-- message with dead = true.

create or replace function better_supabase.fail_job(
  queue text,
  job_id bigint,
  attempt integer,
  error text,
  retry_in integer default null,
  permanent boolean default false
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg jsonb;
begin
  execute format('select message from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into msg using job_id, attempt;
  if msg is null then
    return null;
  end if;
  if coalesce(fail_job.permanent, false) or attempt >= coalesce((msg ->> 'max_attempts')::integer, 5) then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', $2::text, ''dead'', true, ''dead_reason'', $3::text) where msg_id = $1', 'q_' || queue)
      using job_id, left(error, 4000), case when coalesce(fail_job.permanent, false) then 'permanent' else 'attempts' end;
    perform pgmq.archive(queue, job_id);
    return 'dead';
  end if;
  execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', $2::text), vt = clock_timestamp() + make_interval(secs => $3) where msg_id = $1', 'q_' || queue)
    using job_id, left(error, 4000), coalesce(retry_in, 1 + floor(random() * least(3600, 10 * power(2, attempt - 1)))::integer);
  return 'queued';
end;
$$;

create or replace function better_supabase.extend_job_lease(queue text, job_id bigint, attempt integer, lease integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if hit is null then
    return false;
  end if;
  perform pgmq.set_vt(queue, job_id, lease);
  return true;
end;
$$;

-- pgmq keeps completed and dead messages in pgmq.a_<queue>. Deletes up to
-- batch of them archived longer than older_than, or dead_older_than for dead
-- letters, which are kept longer so they can be replayed.
create or replace function better_supabase.purge_job_archive(
  queue text,
  older_than interval default '7 days',
  batch integer default 10000,
  dead_older_than interval default '30 days'
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  purged integer;
begin
  null;
  execute format(
    'with purged as (delete from pgmq.%1$I where msg_id in (select a.msg_id from pgmq.%1$I a where a.archived_at < now() - case when a.message ? ''dead'' then $3 else $1 end order by a.msg_id limit $2) returning 1) select count(*)::integer from purged',
    'a_' || queue
  ) into purged using older_than, batch, dead_older_than;
  return purged;
end;
$$;

-- Enqueues a dead letter again with its payload, attempts and dedupe key,
-- and removes it from the archive. Returns the new id, or null when job_id
-- is not a dead letter of the queue.
create or replace function better_supabase.replay_dead_job(queue text, job_id bigint)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg jsonb;
begin
  perform better_supabase.ensure_job_queue(queue);
  execute format('delete from pgmq.%I where msg_id = $1 and message ? ''dead'' returning message', 'a_' || queue)
    into msg using job_id;
  if msg is null then
    return null;
  end if;
  return better_supabase.enqueue_job(
    queue,
    coalesce(msg -> 'payload', '{}'),
    0,
    coalesce((msg ->> 'max_attempts')::integer, 5),
    msg ->> 'dedupe_key'
  );
end;
$$;

-- Counts for an admin page: ready (visible now), in flight (claimed, or
-- waiting out a retry backoff), delayed (enqueued for later, never claimed),
-- dead letters, and the age of the oldest message not yet done.
create or replace function better_supabase.job_queue_stats(queue text)
returns table (ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
    return query select 0::bigint, 0::bigint, 0::bigint, 0::bigint, null::double precision;
    return;
  end if;
  return query execute format(
    'select count(*) filter (where q.vt <= clock_timestamp()),
       count(*) filter (where q.vt > clock_timestamp() and q.read_ct > 0),
       count(*) filter (where q.vt > clock_timestamp() and q.read_ct = 0),
       (select count(*) from pgmq.%2$I a where a.message ? ''dead''),
       extract(epoch from clock_timestamp() - min(q.enqueued_at))::double precision
     from pgmq.%1$I q',
    'q_' || queue, 'a_' || queue
  );
end;
$$;

-- One message's state without its payload: waiting, running, done or dead.
-- Null when the id is unknown or purge_job_archive removed it, and for a dead
-- letter that replay_dead_job moved to a new id.
create or replace function better_supabase.get_job(queue text, job_id bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  found jsonb;
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is not null then
    execute format($q$
      select jsonb_build_object(
        'queue', %L,
        'id', msg_id,
        'state', case when read_ct > 0 and vt > clock_timestamp() and not message ? 'last_error' then 'running' else 'waiting' end,
        'attempts', read_ct,
        'enqueuedAt', enqueued_at,
        'lastError', message ->> 'last_error',
        'maxAttempts', coalesce((message ->> 'max_attempts')::integer, 5))
      from pgmq.%I where msg_id = $1$q$, queue, 'q_' || queue)
      into found using job_id;
    if found is not null then
      return found;
    end if;
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'a_' || queue)) is not null then
    execute format($q$
      select jsonb_build_object(
        'queue', %L,
        'id', msg_id,
        'state', case when message ? 'dead' then 'dead' else 'done' end,
        'attempts', read_ct,
        'enqueuedAt', enqueued_at,
        'finishedAt', archived_at,
        'lastError', message ->> 'last_error',
        'maxAttempts', coalesce((message ->> 'max_attempts')::integer, 5),
        'outcome', message ->> 'outcome',
        'skipReason', message ->> 'skip_reason')
      from pgmq.%I where msg_id = $1$q$, queue, 'a_' || queue)
      into found using job_id;
    if found is not null then
      return found;
    end if;
  end if;
  return null;
end;
$$;

-- A queue's dead letters, newest first, before before_id when given.
create or replace function better_supabase.list_dead_jobs(queue text, max_rows integer default 100, before_id bigint default null)
returns table (id bigint, attempts integer, enqueued_at timestamptz, died_at timestamptz, message jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'a_' || queue)) is null then
    return;
  end if;
  return query execute format(
    'select a.msg_id, a.read_ct, a.enqueued_at, a.archived_at, a.message from pgmq.%I a
     where a.message ? ''dead'' and ($2 is null or a.msg_id < $2)
     order by a.msg_id desc limit least(greatest($1, 1), 1000)',
    'a_' || queue
  ) using max_rows, before_id;
end;
$$;

-- Enqueues dead letters again: the ids given, or the newest batch of them.
-- Returns how many went back on the queue.
create or replace function better_supabase.retry_dead_jobs(queue text, ids bigint[] default null, batch integer default 1000)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  dead_id bigint;
  retried integer := 0;
begin
  for dead_id in
    select d.id from better_supabase.list_dead_jobs(queue, batch) d where ids is null
    union all
    select unnest(ids) where ids is not null
  loop
    if better_supabase.replay_dead_job(queue, dead_id) is not null then
      retried := retried + 1;
    end if;
  end loop;
  return retried;
end;
$$;

-- Counts for many queues in one round trip, matching job_queue_stats(queue).
create or replace function better_supabase.job_queue_stats_many(queues text[])
returns table (queue text, ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language sql
stable
security invoker
set search_path = ''
as $$
  select q.name, s.ready, s.in_flight, s.delayed, s.dead, s.oldest_age_seconds
  from (
    select distinct u.name
    from unnest(coalesce(job_queue_stats_many.queues, '{}')) as u(name)
  ) q
  cross join lateral better_supabase.job_queue_stats(q.name) s;
$$;

create or replace function better_supabase.schedule_has_work(probe text)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  v_probe regprocedure := pg_catalog.to_regprocedure(probe || '()');
  v_work boolean;
begin
  if v_probe is null then
    return true;
  end if;
  execute format('select %s()', v_probe::oid::regproc) into v_work;
  return coalesce(v_work, true);
exception when others then
  return true;
end;
$$;

-- Whether the drain scheduler understands a schedule: five cron fields (lists,
-- ranges, steps, JAN or MON names) inside their ranges, a macro such as @daily,
-- or an interval such as 5 minutes. assertCron in TypeScript applies the same rules.
create or replace function better_supabase.cron_schedule_valid(schedule text)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_text text := btrim(coalesce(schedule, ''), E' \t\r\n');
  v_fields text[];
  v_field text;
  v_part text;
  v_match text[];
  v_min integer;
  v_max integer;
  v_from numeric;
  v_to numeric;
  v_step numeric;
  v_mins constant integer[] := array[0, 0, 1, 1, 0];
  v_maxes constant integer[] := array[59, 23, 31, 12, 7];
  v_months constant text[] := array['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  v_days constant text[] := array['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
begin
  if lower(v_text) in ('@yearly', '@annually', '@monthly', '@weekly', '@daily', '@midnight', '@hourly') then
    return true;
  end if;
  v_match := regexp_match(v_text, '^([0-9]+)[[:space:]]+(second|minute|hour)s?$', 'i');
  if v_match is not null then
    return v_match[1]::numeric >= 1;
  end if;
  v_fields := regexp_split_to_array(v_text, '[[:space:]]+');
  if cardinality(v_fields) <> 5 then
    return false;
  end if;
  for i in 1..5 loop
    v_field := lower(v_fields[i]);
    if i = 4 then
      for n in 1..12 loop
        v_field := replace(v_field, v_months[n], n::text);
      end loop;
    elsif i = 5 then
      for n in 1..7 loop
        v_field := replace(v_field, v_days[n], (n - 1)::text);
      end loop;
    end if;
    v_min := v_mins[i];
    v_max := v_maxes[i];
    foreach v_part in array string_to_array(v_field, ',') loop
      v_match := regexp_match(v_part, '^(\*|([0-9]+)(-([0-9]+))?)(/([0-9]+))?$');
      if v_match is null then
        return false;
      end if;
      v_step := coalesce(v_match[6]::numeric, 1);
      if v_match[1] = '*' then
        v_from := v_min;
        v_to := v_max;
      else
        v_from := v_match[2]::numeric;
        v_to := coalesce(v_match[4]::numeric, case when v_match[6] is null then v_from else v_max end);
      end if;
      if v_step < 1 or v_from < v_min or v_to > v_max or v_from > v_to then
        return false;
      end if;
    end loop;
  end loop;
  return true;
end;
$$;

-- Recurring jobs with pg_cron, in cron.timezone (UTC unless the project changed it):
-- select better_supabase.schedule_job('nightly-digest', '0 3 * * *', 'emails', '{"kind": "digest"}');
-- For another time zone or a tenant per schedule, set
-- blocks.queue.options.scheduler to "drain".
create or replace function better_supabase.schedule_job(
  job_name text,
  schedule text,
  queue text,
  payload jsonb default '{}',
  timezone text default 'UTC',
  next_run timestamptz default null,
  tenant text default null,
  probe text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  -- pg_cron is optional: its functions are looked up, not named, so
  -- plpgsql_check (supabase db lint) passes without the extension.
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
  v_id bigint;
begin
  if tenant is not null then
    raise exception 'pg_cron schedules have no tenant; set blocks.queue.options.scheduler to "drain" to keep one per schedule';
  end if;
  if v_schedule is null then
    raise exception 'schedule_job needs pg_cron: create extension pg_cron with schema pg_catalog, or set blocks.queue.options.scheduler to "drain"';
  end if;
  if timezone <> 'UTC' then
    raise exception 'pg_cron runs schedules in cron.timezone, not %; set blocks.queue.options.scheduler to "drain" for per-schedule time zones', timezone;
  end if;
  perform better_supabase.ensure_job_queue(queue);
  if probe is not null and not exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid = pg_catalog.to_regprocedure(probe || '()') and p.prorettype = 'boolean'::regtype
  ) then
    raise exception 'The probe % is not a function without arguments that returns boolean', probe using errcode = '22023';
  end if;
  begin
    execute format('select %s($1::text, $2::text, $3::text)', v_schedule::oid::regproc)
      into v_id
      using job_name, schedule, format('select better_supabase.enqueue_job(%L, %L::jsonb)', queue, payload::text)
        || case when probe is null then '' else format(' where better_supabase.schedule_has_work(%L)', probe) end;
  exception when others then
    if sqlerrm ilike '%invalid schedule%' then
      raise exception 'Invalid schedule %: %', schedule, sqlerrm
        using errcode = '22023', hint = 'SCHEDULE_INVALID';
    end if;
    raise;
  end;
  return v_id;
end;
$$;

create or replace function better_supabase.unschedule_job(job_name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_unschedule regprocedure := pg_catalog.to_regprocedure('cron.unschedule(text)');
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
  v_found boolean;
  v_removed boolean;
begin
  if v_unschedule is null or v_jobs is null then
    return false;
  end if;
  -- cron.unschedule raises for a name it doesn't know.
  execute format('select exists (select 1 from %s j where j.jobname = $1)', v_jobs)
    into v_found
    using job_name;
  if not v_found then
    return false;
  end if;
  execute format('select %s($1::text)', v_unschedule::oid::regproc)
    into v_removed
    using job_name;
  return v_removed;
end;
$$;

-- pg_cron enqueues the runs itself, so the drain route has no schedules to claim.
create or replace function better_supabase.claim_due_schedules(lease integer default 60, batch integer default 100)
returns table (job_name text, schedule text, timezone text, queue text, payload jsonb, next_run timestamptz, first_after timestamptz)
language sql
security definer
set search_path = ''
as $$
  select null::text, null::text, null::text, null::text, null::jsonb, null::timestamptz, null::timestamptz where false;
$$;

create or replace function better_supabase.advance_schedule(job_name text, ran timestamptz, next_run timestamptz)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select false;
$$;

-- pg_cron's jobs whose name starts with name_prefix. pg_cron keeps no queue,
-- payload, tenant or next run, so those are null.
create or replace function better_supabase.list_schedules(name_prefix text default null, for_tenant text default null)
returns table (job_name text, schedule text, timezone text, queue text, tenant text, next_run timestamptz, last_run timestamptz, lock_expires_at timestamptz, created_at timestamptz, payload jsonb, probe text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
begin
  if v_jobs is null or list_schedules.for_tenant is not null then
    return;
  end if;
  return query execute format(
    'select j.jobname::text, j.schedule::text, ''UTC''::text, null::text, null::text, null::timestamptz, null::timestamptz, null::timestamptz, null::timestamptz, null::jsonb, null::text
     from %s j where $1 is null or starts_with(j.jobname, $1) order by j.jobname', v_jobs)
    using name_prefix;
end;
$$;

-- pg_cron schedules have no tenant, so there is nothing to remove.
create or replace function better_supabase.unschedule_tenant(tenant text)
returns integer
language sql
security definer
set search_path = ''
as $$
  select 0;
$$;

-- Supabase Cron as the clock: with blocks.queue.options.httpTick, pg_cron calls
-- this every minute (job bsb_jobs_tick). It posts to the URL in the Vault secret
-- jobs_tick_url (the drain route on pgmq, jobs.schedulesRoute on Vercel Queues)
-- with the bearer token in jobs_tick_token, usually CRON_SECRET. Returns the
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
    into v_url using 'jobs_tick_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
    into v_token using 'jobs_tick_token';
  if coalesce(v_url, '') = '' or coalesce(v_token, '') = '' then
    raise warning 'http_tick skipped: set the Vault secrets jobs_tick_url and jobs_tick_token';
    return null;
  end if;
  -- 55 seconds: the drain route runs for up to a minute, and the next tick
  -- comes a minute later. A refused URL or a pg_net backlog of more than 30
  -- seconds skips this tick with a warning, as a missing secret does.
  v_id := better_supabase.http_post(
    url := v_url,
    body := '{}'::jsonb,
    headers := jsonb_build_object(
      'content-type', 'application/json',
      'authorization', 'Bearer ' || v_token
    ),
    timeout_ms := 55000,
    source := 'queue.http_tick',
    max_wait_seconds := 30,
    skip_on_reject := true
  );
  return v_id;
end;
$$;

-- Leases: claim_lease answers claimed (the caller holds it until expires_at),
-- busy (another holder does; retry_after_ms says when it ends) or completed
-- (a holder finished it, and it stays finished until its keep time ends).
create table "better_supabase"."job_leases" (
  "scope" text not null default '',
  "key" text not null,
  "holder" uuid not null,
  "state" text not null default 'held' constraint bsb_job_leases_state_check check ("state" in ('held', 'completed')),
  "expires_at" timestamptz not null,
  primary key ("scope", "key")
);
alter table "better_supabase"."job_leases" enable row level security;
revoke all on "better_supabase"."job_leases" from public, anon, authenticated;
grant all on "better_supabase"."job_leases" to service_role;

create or replace function better_supabase.claim_lease(scope text, key text, lease_seconds integer default 60)
returns table (lease_state text, lease_holder uuid, lease_expires_at timestamptz, retry_after_ms integer)
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
declare
  token uuid := gen_random_uuid();
  lease_expires_at timestamptz := now() + make_interval(secs => greatest(coalesce(lease_seconds, 60), 1));
  taken "better_supabase"."job_leases"%rowtype;
begin
  -- A held lease that ran out, or a completed one past its keep time, is taken
  -- over; the new holder token makes the former holder's calls return false.
  insert into "better_supabase"."job_leases" as l ("scope", "key", "holder", "state", "expires_at")
  values (scope, key, token, 'held', lease_expires_at)
  on conflict ("scope", "key") do update
    set "holder" = excluded."holder", "state" = 'held', "expires_at" = excluded."expires_at"
    where l."expires_at" <= now()
  returning * into taken;
  if found then
    return query select 'claimed'::text, token, lease_expires_at, 0;
    return;
  end if;

  select * into taken from "better_supabase"."job_leases" l
  where l."scope" = claim_lease.scope and l."key" = claim_lease.key;
  if not found then
    -- Released between the insert and the read: the caller can retry at once.
    return query select 'busy'::text, null::uuid, null::timestamptz, 0;
    return;
  end if;
  return query select
    case when taken."state" = 'completed' then 'completed' else 'busy' end,
    null::uuid,
    taken."expires_at",
    greatest(ceil(extract(epoch from taken."expires_at" - now()) * 1000)::integer, 0);
end;
$$;

-- Moves the expiry of a held lease the holder still has; false once it ran out
-- or another holder took it over.
create or replace function better_supabase.extend_lease_claim(scope text, key text, holder uuid, lease_seconds integer default 60)
returns boolean
language sql
set search_path = ''
as $$
  with extended as (
    update "better_supabase"."job_leases" l
    set "expires_at" = now() + make_interval(secs => greatest(coalesce(extend_lease_claim.lease_seconds, 60), 1))
    where l."scope" = extend_lease_claim.scope and l."key" = extend_lease_claim.key
      and l."holder" = extend_lease_claim.holder and l."state" = 'held'
      and l."expires_at" > now()
    returning 1
  )
  select exists (select 1 from extended)
$$;

-- Marks the work done: later claims answer completed for keep_seconds (a day by
-- default), then the key can be claimed again. False when another holder took
-- the lease over.
create or replace function better_supabase.complete_lease(scope text, key text, holder uuid, keep_seconds integer default 86400)
returns boolean
language sql
set search_path = ''
as $$
  with done as (
    update "better_supabase"."job_leases" l
    set "state" = 'completed',
        "expires_at" = now() + make_interval(secs => greatest(coalesce(complete_lease.keep_seconds, 86400), 1))
    where l."scope" = complete_lease.scope and l."key" = complete_lease.key
      and l."holder" = complete_lease.holder and l."state" = 'held'
    returning 1
  )
  select exists (select 1 from done)
$$;

-- On failure: gives the lease up so the next claim succeeds at once. False when
-- another holder has it now, or it was completed.
create or replace function better_supabase.release_lease_claim(scope text, key text, holder uuid)
returns boolean
language sql
set search_path = ''
as $$
  with released as (
    delete from "better_supabase"."job_leases" l
    where l."scope" = release_lease_claim.scope and l."key" = release_lease_claim.key
      and l."holder" = release_lease_claim.holder and l."state" = 'held'
    returning 1
  )
  select exists (select 1 from released)
$$;

revoke execute on function better_supabase.index_job_queue(text) from public, anon, authenticated;
grant execute on function better_supabase.index_job_queue(text) to service_role;
revoke execute on function better_supabase.ensure_job_queue(text) from public, anon, authenticated;
grant execute on function better_supabase.ensure_job_queue(text) to service_role;
revoke execute on function better_supabase.enqueue_job(text, jsonb, integer, integer, text, boolean) from public, anon, authenticated;
grant execute on function better_supabase.enqueue_job(text, jsonb, integer, integer, text, boolean) to service_role;
revoke execute on function better_supabase.enqueue_job_once(text, jsonb, text, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.enqueue_job_once(text, jsonb, text, integer, integer) to service_role;
revoke execute on function better_supabase.claim_jobs(text, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_jobs(text, integer, integer) to service_role;
revoke execute on function better_supabase.ready_job_queues(text[]) from public, anon, authenticated;
grant execute on function better_supabase.ready_job_queues(text[]) to service_role;
revoke execute on function better_supabase.complete_job(text, bigint, integer, text, text) from public, anon, authenticated;
grant execute on function better_supabase.complete_job(text, bigint, integer, text, text) to service_role;
revoke execute on function better_supabase.fail_job(text, bigint, integer, text, integer, boolean) from public, anon, authenticated;
grant execute on function better_supabase.fail_job(text, bigint, integer, text, integer, boolean) to service_role;
revoke execute on function better_supabase.extend_job_lease(text, bigint, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.extend_job_lease(text, bigint, integer, integer) to service_role;
revoke execute on function better_supabase.schedule_job(text, text, text, jsonb, text, timestamptz, text, text) from public, anon, authenticated;
grant execute on function better_supabase.schedule_job(text, text, text, jsonb, text, timestamptz, text, text) to service_role;
revoke execute on function better_supabase.schedule_has_work(text) from public, anon, authenticated;
grant execute on function better_supabase.schedule_has_work(text) to service_role;
revoke execute on function better_supabase.cron_schedule_valid(text) from public, anon, authenticated;
grant execute on function better_supabase.cron_schedule_valid(text) to service_role;
revoke execute on function better_supabase.unschedule_job(text) from public, anon, authenticated;
grant execute on function better_supabase.unschedule_job(text) to service_role;
revoke execute on function better_supabase.list_schedules(text, text) from public, anon, authenticated;
grant execute on function better_supabase.list_schedules(text, text) to service_role;
revoke execute on function better_supabase.unschedule_tenant(text) from public, anon, authenticated;
grant execute on function better_supabase.unschedule_tenant(text) to service_role;
revoke execute on function better_supabase.claim_due_schedules(integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_due_schedules(integer, integer) to service_role;
revoke execute on function better_supabase.advance_schedule(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function better_supabase.advance_schedule(text, timestamptz, timestamptz) to service_role;
revoke execute on function better_supabase.purge_job_archive(text, interval, integer, interval) from public, anon, authenticated;
grant execute on function better_supabase.purge_job_archive(text, interval, integer, interval) to service_role;
revoke execute on function better_supabase.replay_dead_job(text, bigint) from public, anon, authenticated;
grant execute on function better_supabase.replay_dead_job(text, bigint) to service_role;
revoke execute on function better_supabase.job_queue_stats(text) from public, anon, authenticated;
grant execute on function better_supabase.job_queue_stats(text) to service_role;
revoke execute on function better_supabase.job_queue_stats_many(text[]) from public, anon, authenticated;
grant execute on function better_supabase.job_queue_stats_many(text[]) to service_role;
revoke execute on function better_supabase.get_job(text, bigint) from public, anon, authenticated;
grant execute on function better_supabase.get_job(text, bigint) to service_role;
revoke execute on function better_supabase.list_dead_jobs(text, integer, bigint) from public, anon, authenticated;
grant execute on function better_supabase.list_dead_jobs(text, integer, bigint) to service_role;
revoke execute on function better_supabase.retry_dead_jobs(text, bigint[], integer) from public, anon, authenticated;
grant execute on function better_supabase.retry_dead_jobs(text, bigint[], integer) to service_role;
revoke execute on function better_supabase.http_tick() from public, anon, authenticated;
grant execute on function better_supabase.http_tick() to service_role;
revoke execute on function better_supabase.claim_lease(text, text, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_lease(text, text, integer) to service_role;
revoke execute on function better_supabase.extend_lease_claim(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function better_supabase.extend_lease_claim(text, text, uuid, integer) to service_role;
revoke execute on function better_supabase.complete_lease(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function better_supabase.complete_lease(text, text, uuid, integer) to service_role;
revoke execute on function better_supabase.release_lease_claim(text, text, uuid) from public, anon, authenticated;
grant execute on function better_supabase.release_lease_claim(text, text, uuid) to service_role;

-- blocks.queue.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."index_job_queue"(queue text)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."index_job_queue"($1) $$;
revoke execute on function "api"."index_job_queue"(text) from public, anon, authenticated;
grant execute on function "api"."index_job_queue"(text) to service_role;

create or replace function "api"."ensure_job_queue"(queue text)
returns void
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."ensure_job_queue"($1) $$;
revoke execute on function "api"."ensure_job_queue"(text) from public, anon, authenticated;
grant execute on function "api"."ensure_job_queue"(text) to service_role;

create or replace function "api"."enqueue_job"(queue text, payload jsonb default '{}', delay integer default 0, max_attempts integer default 5, dedupe_key text default null, dedupe_running boolean default true)
returns bigint
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."enqueue_job"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."enqueue_job"(text, jsonb, integer, integer, text, boolean) from public, anon, authenticated;
grant execute on function "api"."enqueue_job"(text, jsonb, integer, integer, text, boolean) to service_role;

create or replace function "api"."enqueue_job_once"(queue text, payload jsonb, dedupe_key text, delay integer default 0, max_attempts integer default 5)
returns table (id bigint, duplicate boolean)
language sql
security invoker
set search_path = ''
as $$ select * from "better_supabase"."enqueue_job_once"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."enqueue_job_once"(text, jsonb, text, integer, integer) from public, anon, authenticated;
grant execute on function "api"."enqueue_job_once"(text, jsonb, text, integer, integer) to service_role;

create or replace function "api"."claim_jobs"(queue text, lease integer default 300, batch integer default 1)
returns table (id bigint, attempts integer, enqueued_at timestamptz, visible_until timestamptz, message jsonb)
language sql
security invoker
set search_path = ''
as $$ select * from "better_supabase"."claim_jobs"($1, $2, $3) $$;
revoke execute on function "api"."claim_jobs"(text, integer, integer) from public, anon, authenticated;
grant execute on function "api"."claim_jobs"(text, integer, integer) to service_role;

create or replace function "api"."ready_job_queues"(queues text[])
returns table (queue text)
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."ready_job_queues"($1) $$;
revoke execute on function "api"."ready_job_queues"(text[]) from public, anon, authenticated;
grant execute on function "api"."ready_job_queues"(text[]) to service_role;

create or replace function "api"."complete_job"(queue text, job_id bigint, attempt integer, outcome text default null, note text default null)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_job"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."complete_job"(text, bigint, integer, text, text) from public, anon, authenticated;
grant execute on function "api"."complete_job"(text, bigint, integer, text, text) to service_role;

create or replace function "api"."fail_job"(queue text, job_id bigint, attempt integer, error text, retry_in integer default null, permanent boolean default false)
returns text
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."fail_job"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."fail_job"(text, bigint, integer, text, integer, boolean) from public, anon, authenticated;
grant execute on function "api"."fail_job"(text, bigint, integer, text, integer, boolean) to service_role;

create or replace function "api"."extend_job_lease"(queue text, job_id bigint, attempt integer, lease integer)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."extend_job_lease"($1, $2, $3, $4) $$;
revoke execute on function "api"."extend_job_lease"(text, bigint, integer, integer) from public, anon, authenticated;
grant execute on function "api"."extend_job_lease"(text, bigint, integer, integer) to service_role;

create or replace function "api"."schedule_job"(job_name text, schedule text, queue text, payload jsonb default '{}', timezone text default 'UTC', next_run timestamptz default null, tenant text default null, probe text default null)
returns bigint
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."schedule_job"($1, $2, $3, $4, $5, $6, $7, $8) $$;
revoke execute on function "api"."schedule_job"(text, text, text, jsonb, text, timestamptz, text, text) from public, anon, authenticated;
grant execute on function "api"."schedule_job"(text, text, text, jsonb, text, timestamptz, text, text) to service_role;

create or replace function "api"."schedule_has_work"(probe text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."schedule_has_work"($1) $$;
revoke execute on function "api"."schedule_has_work"(text) from public, anon, authenticated;
grant execute on function "api"."schedule_has_work"(text) to service_role;

create or replace function "api"."cron_schedule_valid"(schedule text)
returns boolean
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."cron_schedule_valid"($1) $$;
revoke execute on function "api"."cron_schedule_valid"(text) from public, anon, authenticated;
grant execute on function "api"."cron_schedule_valid"(text) to service_role;

create or replace function "api"."unschedule_job"(job_name text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."unschedule_job"($1) $$;
revoke execute on function "api"."unschedule_job"(text) from public, anon, authenticated;
grant execute on function "api"."unschedule_job"(text) to service_role;

create or replace function "api"."list_schedules"(name_prefix text default null, for_tenant text default null)
returns table (job_name text, schedule text, timezone text, queue text, tenant text, next_run timestamptz, last_run timestamptz, lock_expires_at timestamptz, created_at timestamptz, payload jsonb, probe text)
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."list_schedules"($1, $2) $$;
revoke execute on function "api"."list_schedules"(text, text) from public, anon, authenticated;
grant execute on function "api"."list_schedules"(text, text) to service_role;

create or replace function "api"."unschedule_tenant"(tenant text)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."unschedule_tenant"($1) $$;
revoke execute on function "api"."unschedule_tenant"(text) from public, anon, authenticated;
grant execute on function "api"."unschedule_tenant"(text) to service_role;

create or replace function "api"."claim_due_schedules"(lease integer default 60, batch integer default 100)
returns table (job_name text, schedule text, timezone text, queue text, payload jsonb, next_run timestamptz, first_after timestamptz)
language sql
security invoker
set search_path = ''
as $$ select * from "better_supabase"."claim_due_schedules"($1, $2) $$;
revoke execute on function "api"."claim_due_schedules"(integer, integer) from public, anon, authenticated;
grant execute on function "api"."claim_due_schedules"(integer, integer) to service_role;

create or replace function "api"."advance_schedule"(job_name text, ran timestamptz, next_run timestamptz)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."advance_schedule"($1, $2, $3) $$;
revoke execute on function "api"."advance_schedule"(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function "api"."advance_schedule"(text, timestamptz, timestamptz) to service_role;

create or replace function "api"."purge_job_archive"(queue text, older_than interval default '7 days', batch integer default 10000, dead_older_than interval default '30 days')
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."purge_job_archive"($1, $2, $3, $4) $$;
revoke execute on function "api"."purge_job_archive"(text, interval, integer, interval) from public, anon, authenticated;
grant execute on function "api"."purge_job_archive"(text, interval, integer, interval) to service_role;

create or replace function "api"."replay_dead_job"(queue text, job_id bigint)
returns bigint
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."replay_dead_job"($1, $2) $$;
revoke execute on function "api"."replay_dead_job"(text, bigint) from public, anon, authenticated;
grant execute on function "api"."replay_dead_job"(text, bigint) to service_role;

create or replace function "api"."job_queue_stats"(queue text)
returns table (ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."job_queue_stats"($1) $$;
revoke execute on function "api"."job_queue_stats"(text) from public, anon, authenticated;
grant execute on function "api"."job_queue_stats"(text) to service_role;

create or replace function "api"."job_queue_stats_many"(queues text[])
returns table (queue text, ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."job_queue_stats_many"($1) $$;
revoke execute on function "api"."job_queue_stats_many"(text[]) from public, anon, authenticated;
grant execute on function "api"."job_queue_stats_many"(text[]) to service_role;

create or replace function "api"."get_job"(queue text, job_id bigint)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_job"($1, $2) $$;
revoke execute on function "api"."get_job"(text, bigint) from public, anon, authenticated;
grant execute on function "api"."get_job"(text, bigint) to service_role;

create or replace function "api"."list_dead_jobs"(queue text, max_rows integer default 100, before_id bigint default null)
returns table (id bigint, attempts integer, enqueued_at timestamptz, died_at timestamptz, message jsonb)
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."list_dead_jobs"($1, $2, $3) $$;
revoke execute on function "api"."list_dead_jobs"(text, integer, bigint) from public, anon, authenticated;
grant execute on function "api"."list_dead_jobs"(text, integer, bigint) to service_role;

create or replace function "api"."retry_dead_jobs"(queue text, ids bigint[] default null, batch integer default 1000)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."retry_dead_jobs"($1, $2, $3) $$;
revoke execute on function "api"."retry_dead_jobs"(text, bigint[], integer) from public, anon, authenticated;
grant execute on function "api"."retry_dead_jobs"(text, bigint[], integer) to service_role;

create or replace function "api"."http_tick"()
returns bigint
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."http_tick"() $$;
revoke execute on function "api"."http_tick"() from public, anon, authenticated;
grant execute on function "api"."http_tick"() to service_role;

create or replace function "api"."claim_lease"(scope text, key text, lease_seconds integer default 60)
returns table (lease_state text, lease_holder uuid, lease_expires_at timestamptz, retry_after_ms integer)
language sql
security invoker
set search_path = ''
as $$ select * from "better_supabase"."claim_lease"($1, $2, $3) $$;
revoke execute on function "api"."claim_lease"(text, text, integer) from public, anon, authenticated;
grant execute on function "api"."claim_lease"(text, text, integer) to service_role;

create or replace function "api"."extend_lease_claim"(scope text, key text, holder uuid, lease_seconds integer default 60)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."extend_lease_claim"($1, $2, $3, $4) $$;
revoke execute on function "api"."extend_lease_claim"(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function "api"."extend_lease_claim"(text, text, uuid, integer) to service_role;

create or replace function "api"."complete_lease"(scope text, key text, holder uuid, keep_seconds integer default 86400)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."complete_lease"($1, $2, $3, $4) $$;
revoke execute on function "api"."complete_lease"(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function "api"."complete_lease"(text, text, uuid, integer) to service_role;

create or replace function "api"."release_lease_claim"(scope text, key text, holder uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."release_lease_claim"($1, $2, $3) $$;
revoke execute on function "api"."release_lease_claim"(text, text, uuid) from public, anon, authenticated;
grant execute on function "api"."release_lease_claim"(text, text, uuid) to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_007_queue.sql
-- better-supabase module: queue
-- @bsb-block-data queue
-- @bsb-hash sha256:c02fb32a64f2b61affc75ef70c18c3c1f906d64718f393dc17348ea969818b0c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgmq";

-- Indexes the queues that existed before the module.
select better_supabase.index_job_queue(q.queue_name) from pgmq.list_queues() q;

insert into better_supabase.blocks (name, version, mode)
values ('queue', 18, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_007_queue.sql
-- better-supabase module: queue
-- @bsb-block queue@18 managed
-- @bsb-hash sha256:0875038076a3dad799177775bf8ebafb484985eacdcda2b3d7989de4143733ee
-- Typed jobs on Supabase Queues (pgmq) or a plain table (blocks.queue.options.backend): leases, retries with backoff, dead letters, deduplication keys, queue stats, and schedules with pg_cron or the drain route.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Supabase Queues. Messages are {payload, max_attempts, dedupe_key?, last_error?};
-- pgmq's read_ct is the attempt number and vt the lease.
create extension if not exists pgmq;

-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function better_supabase.job_queue_notify()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', pg_catalog.json_build_object('kind', 'queue', 'queue', tg_argv[0])::text);
  end if;
  return null;
end;
$$;
revoke all on function better_supabase.job_queue_notify() from public;

-- Deduplicated enqueues look the key up under an advisory lock, so each
-- queue table and its archive (enqueue_job_once) get a partial index on it.
-- Each queue table also gets the statement trigger that notifies
-- better_supabase_work, and autovacuum settings for a table whose rows all
-- turn over.
create or replace function better_supabase.index_job_queue(queue text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  execute format(
    'create or replace trigger bsb_notify_work after insert on pgmq.%I referencing new table as new_rows for each statement execute function better_supabase.job_queue_notify(%L)',
    'q_' || queue,
    queue
  );
  -- pgmq sets no storage options. Every claim and archive leaves a dead row,
  -- so vacuum after 1,000 of them instead of after 20% of the table.
  execute format(
    'alter table pgmq.%I set (autovacuum_vacuum_scale_factor = 0, autovacuum_vacuum_threshold = 1000, autovacuum_analyze_scale_factor = 0, autovacuum_analyze_threshold = 1000)',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I ((message ->> ''dedupe_key'')) where message ? ''dedupe_key''',
    'q_' || queue || '_dedupe_idx',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (vt)',
    'q_' || queue || '_vt_idx',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I ((message ->> ''dedupe_key'')) where message ? ''dedupe_key''',
    'a_' || queue || '_dedupe_idx',
    'a_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (msg_id desc) where message ? ''dead''',
    'a_' || queue || '_dead_idx',
    'a_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (archived_at)',
    'a_' || queue || '_archived_at_idx',
    'a_' || queue
  );
end;
$$;

-- Queue names: lowercase letters, digits and underscores (pgmq's rule).
create or replace function better_supabase.ensure_job_queue(queue text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
    -- Two first enqueues can both see no queue; the slower create then fails.
    begin
      perform pgmq.create(queue);
    exception when unique_violation or duplicate_table or duplicate_object then
      if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
        raise;
      end if;
    end;
    perform better_supabase.index_job_queue(queue);
  end if;
end;
$$;

-- While a message with dedupe_key is waiting or running, enqueueing again
-- returns its id, and a waiting message moves to the earlier of its time and
-- the new delay. With dedupe_running false only a message no worker has
-- claimed yet counts, so a change made during a run queues one follow-up.
create or replace function better_supabase.enqueue_job(
  queue text,
  payload jsonb default '{}',
  delay integer default 0,
  max_attempts integer default 5,
  dedupe_key text default null,
  dedupe_running boolean default true
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing bigint;
begin
  perform better_supabase.ensure_job_queue(queue);
  if dedupe_key is not null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(queue), pg_catalog.hashtext(dedupe_key));
    execute format('select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 and ($2 or read_ct = 0) limit 1', 'q_' || queue)
      into existing using dedupe_key, dedupe_running;
    if existing is not null then
      -- A message nobody has read yet moves earlier when this enqueue is due
      -- sooner, never later.
      execute format('update pgmq.%I set vt = least(vt, clock_timestamp() + make_interval(secs => $2)) where msg_id = $1 and read_ct = 0', 'q_' || queue)
        using existing, greatest(delay, 0);
      return existing;
    end if;
  end if;
  return (
    select pgmq.send(
      queue,
      jsonb_build_object('payload', payload, 'max_attempts', max_attempts)
        || case when dedupe_key is null then '{}'::jsonb else jsonb_build_object('dedupe_key', dedupe_key) end,
      greatest(delay, 0)
    )
  );
end;
$$;

-- Enqueues once per dedupe_key: while a message with the key is waiting,
-- running or still archived (until purge_job_archive removes it), returns
-- its id with duplicate true instead.
create or replace function better_supabase.enqueue_job_once(
  queue text,
  payload jsonb,
  dedupe_key text,
  delay integer default 0,
  max_attempts integer default 5
)
returns table (id bigint, duplicate boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing bigint;
begin
  if dedupe_key is null then
    raise exception 'enqueue_job_once needs a dedupe_key' using errcode = '22004';
  end if;
  perform better_supabase.ensure_job_queue(queue);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(queue), pg_catalog.hashtext(dedupe_key));
  execute format('select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 union all select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 limit 1', 'q_' || queue, 'a_' || queue)
    into existing using dedupe_key;
  if existing is not null then
    id := existing;
    duplicate := true;
  else
    id := better_supabase.enqueue_job(queue, payload, delay, max_attempts, dedupe_key);
    duplicate := false;
  end if;
  return next;
end;
$$;

-- A message read past max_attempts lost its worker on the last attempt
-- (fail_job archives it otherwise), so the claim archives it as dead.
-- The claim goes through pgmq.read, the official Queues API. pgmq.read orders
-- by msg_id, so delayed and backed-off messages at the head make each claim
-- walk past them (5.9 ms against 0.010 ms with 100,000 delayed messages ahead);
-- pgmq/pgmq#606 tracks a (vt, msg_id) order and index in pgmq itself, which
-- this claim picks up without a change. Call it once per transaction, since
-- claims that pile up in one transaction get slower with each one (720 against
-- 78 microseconds per message at 10,000), and claim a batch for cheap handlers.
create or replace function better_supabase.claim_jobs(queue text, lease integer default 300, batch integer default 1)
returns table (id bigint, attempts integer, enqueued_at timestamptz, visible_until timestamptz, message jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  dead bigint[] := '{}';
begin
  perform better_supabase.ensure_job_queue(queue);
  for r in select * from pgmq.read(queue, lease, batch) loop
    if r.read_ct > coalesce((r.message ->> 'max_attempts')::integer, 5) then
      dead := dead || r.msg_id;
    else
      id := r.msg_id;
      attempts := r.read_ct;
      enqueued_at := r.enqueued_at;
      visible_until := r.vt;
      message := r.message;
      return next;
    end if;
  end loop;
  if cardinality(dead) > 0 then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', ''The lease ran out on the last attempt'', ''dead'', true) where msg_id = any ($1)', 'q_' || queue)
      using dead;
    perform pgmq.archive(queue, dead);
  end if;
end;
$$;

-- The queues among queues that have a message claim_jobs takes now, so a
-- drain skips the empty ones in one round trip. A queue without its pgmq
-- table has none.
create or replace function better_supabase.ready_job_queues(queues text[])
returns table (queue text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_name text;
  v_ready boolean;
begin
  foreach v_name in array coalesce(queues, '{}') loop
    if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || v_name)) is not null then
      execute format('select exists (select 1 from pgmq.%I where vt <= clock_timestamp())', 'q_' || v_name)
        into v_ready;
      if v_ready then
        queue := v_name;
        return next;
      end if;
    end if;
  end loop;
end;
$$;

-- Each claim bumps read_ct, so a stale worker (its lease expired and another
-- worker claimed the message) no longer matches and gets false / null.

create or replace function better_supabase.complete_job(
  queue text,
  job_id bigint,
  attempt integer,
  outcome text default null,
  note text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if complete_job.outcome is not null and complete_job.outcome <> 'skipped' then
    raise exception 'outcome must be skipped or null' using errcode = '22023', hint = 'QUEUE_OUTCOME_INVALID';
  end if;
  if hit is null then
    return false;
  end if;
  if complete_job.outcome is not null then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''outcome'', $2::text) || case when $3::text is null then ''{}''::jsonb else jsonb_build_object(''skip_reason'', $3::text) end where msg_id = $1', 'q_' || queue)
      using job_id, complete_job.outcome, left(complete_job.note, 4000);
  end if;
  return pgmq.archive(queue, job_id);
end;
$$;

-- Retries with exponential backoff and full jitter (a random wait up to 10s,
-- 20s, 40s, ... at most an hour) until max_attempts, then archives the
-- message with dead = true.

create or replace function better_supabase.fail_job(
  queue text,
  job_id bigint,
  attempt integer,
  error text,
  retry_in integer default null,
  permanent boolean default false
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg jsonb;
begin
  execute format('select message from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into msg using job_id, attempt;
  if msg is null then
    return null;
  end if;
  if coalesce(fail_job.permanent, false) or attempt >= coalesce((msg ->> 'max_attempts')::integer, 5) then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', $2::text, ''dead'', true, ''dead_reason'', $3::text) where msg_id = $1', 'q_' || queue)
      using job_id, left(error, 4000), case when coalesce(fail_job.permanent, false) then 'permanent' else 'attempts' end;
    perform pgmq.archive(queue, job_id);
    return 'dead';
  end if;
  execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', $2::text), vt = clock_timestamp() + make_interval(secs => $3) where msg_id = $1', 'q_' || queue)
    using job_id, left(error, 4000), coalesce(retry_in, 1 + floor(random() * least(3600, 10 * power(2, attempt - 1)))::integer);
  return 'queued';
end;
$$;

create or replace function better_supabase.extend_job_lease(queue text, job_id bigint, attempt integer, lease integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if hit is null then
    return false;
  end if;
  perform pgmq.set_vt(queue, job_id, lease);
  return true;
end;
$$;

-- pgmq keeps completed and dead messages in pgmq.a_<queue>. Deletes up to
-- batch of them archived longer than older_than, or dead_older_than for dead
-- letters, which are kept longer so they can be replayed.
create or replace function better_supabase.purge_job_archive(
  queue text,
  older_than interval default '7 days',
  batch integer default 10000,
  dead_older_than interval default '30 days'
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  purged integer;
begin
  null;
  execute format(
    'with purged as (delete from pgmq.%1$I where msg_id in (select a.msg_id from pgmq.%1$I a where a.archived_at < now() - case when a.message ? ''dead'' then $3 else $1 end order by a.msg_id limit $2) returning 1) select count(*)::integer from purged',
    'a_' || queue
  ) into purged using older_than, batch, dead_older_than;
  return purged;
end;
$$;

-- Enqueues a dead letter again with its payload, attempts and dedupe key,
-- and removes it from the archive. Returns the new id, or null when job_id
-- is not a dead letter of the queue.
create or replace function better_supabase.replay_dead_job(queue text, job_id bigint)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg jsonb;
begin
  perform better_supabase.ensure_job_queue(queue);
  execute format('delete from pgmq.%I where msg_id = $1 and message ? ''dead'' returning message', 'a_' || queue)
    into msg using job_id;
  if msg is null then
    return null;
  end if;
  return better_supabase.enqueue_job(
    queue,
    coalesce(msg -> 'payload', '{}'),
    0,
    coalesce((msg ->> 'max_attempts')::integer, 5),
    msg ->> 'dedupe_key'
  );
end;
$$;

-- Counts for an admin page: ready (visible now), in flight (claimed, or
-- waiting out a retry backoff), delayed (enqueued for later, never claimed),
-- dead letters, and the age of the oldest message not yet done.
create or replace function better_supabase.job_queue_stats(queue text)
returns table (ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
    return query select 0::bigint, 0::bigint, 0::bigint, 0::bigint, null::double precision;
    return;
  end if;
  return query execute format(
    'select count(*) filter (where q.vt <= clock_timestamp()),
       count(*) filter (where q.vt > clock_timestamp() and q.read_ct > 0),
       count(*) filter (where q.vt > clock_timestamp() and q.read_ct = 0),
       (select count(*) from pgmq.%2$I a where a.message ? ''dead''),
       extract(epoch from clock_timestamp() - min(q.enqueued_at))::double precision
     from pgmq.%1$I q',
    'q_' || queue, 'a_' || queue
  );
end;
$$;

-- One message's state without its payload: waiting, running, done or dead.
-- Null when the id is unknown or purge_job_archive removed it, and for a dead
-- letter that replay_dead_job moved to a new id.
create or replace function better_supabase.get_job(queue text, job_id bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  found jsonb;
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is not null then
    execute format($q$
      select jsonb_build_object(
        'queue', %L,
        'id', msg_id,
        'state', case when read_ct > 0 and vt > clock_timestamp() and not message ? 'last_error' then 'running' else 'waiting' end,
        'attempts', read_ct,
        'enqueuedAt', enqueued_at,
        'lastError', message ->> 'last_error',
        'maxAttempts', coalesce((message ->> 'max_attempts')::integer, 5))
      from pgmq.%I where msg_id = $1$q$, queue, 'q_' || queue)
      into found using job_id;
    if found is not null then
      return found;
    end if;
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'a_' || queue)) is not null then
    execute format($q$
      select jsonb_build_object(
        'queue', %L,
        'id', msg_id,
        'state', case when message ? 'dead' then 'dead' else 'done' end,
        'attempts', read_ct,
        'enqueuedAt', enqueued_at,
        'finishedAt', archived_at,
        'lastError', message ->> 'last_error',
        'maxAttempts', coalesce((message ->> 'max_attempts')::integer, 5),
        'outcome', message ->> 'outcome',
        'skipReason', message ->> 'skip_reason')
      from pgmq.%I where msg_id = $1$q$, queue, 'a_' || queue)
      into found using job_id;
    if found is not null then
      return found;
    end if;
  end if;
  return null;
end;
$$;

-- A queue's dead letters, newest first, before before_id when given.
create or replace function better_supabase.list_dead_jobs(queue text, max_rows integer default 100, before_id bigint default null)
returns table (id bigint, attempts integer, enqueued_at timestamptz, died_at timestamptz, message jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'a_' || queue)) is null then
    return;
  end if;
  return query execute format(
    'select a.msg_id, a.read_ct, a.enqueued_at, a.archived_at, a.message from pgmq.%I a
     where a.message ? ''dead'' and ($2 is null or a.msg_id < $2)
     order by a.msg_id desc limit least(greatest($1, 1), 1000)',
    'a_' || queue
  ) using max_rows, before_id;
end;
$$;

-- Enqueues dead letters again: the ids given, or the newest batch of them.
-- Returns how many went back on the queue.
create or replace function better_supabase.retry_dead_jobs(queue text, ids bigint[] default null, batch integer default 1000)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  dead_id bigint;
  retried integer := 0;
begin
  for dead_id in
    select d.id from better_supabase.list_dead_jobs(queue, batch) d where ids is null
    union all
    select unnest(ids) where ids is not null
  loop
    if better_supabase.replay_dead_job(queue, dead_id) is not null then
      retried := retried + 1;
    end if;
  end loop;
  return retried;
end;
$$;

-- Counts for many queues in one round trip, matching job_queue_stats(queue).
create or replace function better_supabase.job_queue_stats_many(queues text[])
returns table (queue text, ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language sql
stable
security invoker
set search_path = ''
as $$
  select q.name, s.ready, s.in_flight, s.delayed, s.dead, s.oldest_age_seconds
  from (
    select distinct u.name
    from unnest(coalesce(job_queue_stats_many.queues, '{}')) as u(name)
  ) q
  cross join lateral better_supabase.job_queue_stats(q.name) s;
$$;

create or replace function better_supabase.schedule_has_work(probe text)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  v_probe regprocedure := pg_catalog.to_regprocedure(probe || '()');
  v_work boolean;
begin
  if v_probe is null then
    return true;
  end if;
  execute format('select %s()', v_probe::oid::regproc) into v_work;
  return coalesce(v_work, true);
exception when others then
  return true;
end;
$$;

-- Whether the drain scheduler understands a schedule: five cron fields (lists,
-- ranges, steps, JAN or MON names) inside their ranges, a macro such as @daily,
-- or an interval such as 5 minutes. assertCron in TypeScript applies the same rules.
create or replace function better_supabase.cron_schedule_valid(schedule text)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_text text := btrim(coalesce(schedule, ''), E' \t\r\n');
  v_fields text[];
  v_field text;
  v_part text;
  v_match text[];
  v_min integer;
  v_max integer;
  v_from numeric;
  v_to numeric;
  v_step numeric;
  v_mins constant integer[] := array[0, 0, 1, 1, 0];
  v_maxes constant integer[] := array[59, 23, 31, 12, 7];
  v_months constant text[] := array['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  v_days constant text[] := array['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
begin
  if lower(v_text) in ('@yearly', '@annually', '@monthly', '@weekly', '@daily', '@midnight', '@hourly') then
    return true;
  end if;
  v_match := regexp_match(v_text, '^([0-9]+)[[:space:]]+(second|minute|hour)s?$', 'i');
  if v_match is not null then
    return v_match[1]::numeric >= 1;
  end if;
  v_fields := regexp_split_to_array(v_text, '[[:space:]]+');
  if cardinality(v_fields) <> 5 then
    return false;
  end if;
  for i in 1..5 loop
    v_field := lower(v_fields[i]);
    if i = 4 then
      for n in 1..12 loop
        v_field := replace(v_field, v_months[n], n::text);
      end loop;
    elsif i = 5 then
      for n in 1..7 loop
        v_field := replace(v_field, v_days[n], (n - 1)::text);
      end loop;
    end if;
    v_min := v_mins[i];
    v_max := v_maxes[i];
    foreach v_part in array string_to_array(v_field, ',') loop
      v_match := regexp_match(v_part, '^(\*|([0-9]+)(-([0-9]+))?)(/([0-9]+))?$');
      if v_match is null then
        return false;
      end if;
      v_step := coalesce(v_match[6]::numeric, 1);
      if v_match[1] = '*' then
        v_from := v_min;
        v_to := v_max;
      else
        v_from := v_match[2]::numeric;
        v_to := coalesce(v_match[4]::numeric, case when v_match[6] is null then v_from else v_max end);
      end if;
      if v_step < 1 or v_from < v_min or v_to > v_max or v_from > v_to then
        return false;
      end if;
    end loop;
  end loop;
  return true;
end;
$$;

-- Recurring jobs with pg_cron, in cron.timezone (UTC unless the project changed it):
-- select better_supabase.schedule_job('nightly-digest', '0 3 * * *', 'emails', '{"kind": "digest"}');
-- For another time zone or a tenant per schedule, set
-- blocks.queue.options.scheduler to "drain".
create or replace function better_supabase.schedule_job(
  job_name text,
  schedule text,
  queue text,
  payload jsonb default '{}',
  timezone text default 'UTC',
  next_run timestamptz default null,
  tenant text default null,
  probe text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  -- pg_cron is optional: its functions are looked up, not named, so
  -- plpgsql_check (supabase db lint) passes without the extension.
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
  v_id bigint;
begin
  if tenant is not null then
    raise exception 'pg_cron schedules have no tenant; set blocks.queue.options.scheduler to "drain" to keep one per schedule';
  end if;
  if v_schedule is null then
    raise exception 'schedule_job needs pg_cron: create extension pg_cron with schema pg_catalog, or set blocks.queue.options.scheduler to "drain"';
  end if;
  if timezone <> 'UTC' then
    raise exception 'pg_cron runs schedules in cron.timezone, not %; set blocks.queue.options.scheduler to "drain" for per-schedule time zones', timezone;
  end if;
  perform better_supabase.ensure_job_queue(queue);
  if probe is not null and not exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid = pg_catalog.to_regprocedure(probe || '()') and p.prorettype = 'boolean'::regtype
  ) then
    raise exception 'The probe % is not a function without arguments that returns boolean', probe using errcode = '22023';
  end if;
  begin
    execute format('select %s($1::text, $2::text, $3::text)', v_schedule::oid::regproc)
      into v_id
      using job_name, schedule, format('select better_supabase.enqueue_job(%L, %L::jsonb)', queue, payload::text)
        || case when probe is null then '' else format(' where better_supabase.schedule_has_work(%L)', probe) end;
  exception when others then
    if sqlerrm ilike '%invalid schedule%' then
      raise exception 'Invalid schedule %: %', schedule, sqlerrm
        using errcode = '22023', hint = 'SCHEDULE_INVALID';
    end if;
    raise;
  end;
  return v_id;
end;
$$;

create or replace function better_supabase.unschedule_job(job_name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_unschedule regprocedure := pg_catalog.to_regprocedure('cron.unschedule(text)');
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
  v_found boolean;
  v_removed boolean;
begin
  if v_unschedule is null or v_jobs is null then
    return false;
  end if;
  -- cron.unschedule raises for a name it doesn't know.
  execute format('select exists (select 1 from %s j where j.jobname = $1)', v_jobs)
    into v_found
    using job_name;
  if not v_found then
    return false;
  end if;
  execute format('select %s($1::text)', v_unschedule::oid::regproc)
    into v_removed
    using job_name;
  return v_removed;
end;
$$;

-- pg_cron enqueues the runs itself, so the drain route has no schedules to claim.
create or replace function better_supabase.claim_due_schedules(lease integer default 60, batch integer default 100)
returns table (job_name text, schedule text, timezone text, queue text, payload jsonb, next_run timestamptz, first_after timestamptz)
language sql
security definer
set search_path = ''
as $$
  select null::text, null::text, null::text, null::text, null::jsonb, null::timestamptz, null::timestamptz where false;
$$;

create or replace function better_supabase.advance_schedule(job_name text, ran timestamptz, next_run timestamptz)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select false;
$$;

-- pg_cron's jobs whose name starts with name_prefix. pg_cron keeps no queue,
-- payload, tenant or next run, so those are null.
create or replace function better_supabase.list_schedules(name_prefix text default null, for_tenant text default null)
returns table (job_name text, schedule text, timezone text, queue text, tenant text, next_run timestamptz, last_run timestamptz, lock_expires_at timestamptz, created_at timestamptz, payload jsonb, probe text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
begin
  if v_jobs is null or list_schedules.for_tenant is not null then
    return;
  end if;
  return query execute format(
    'select j.jobname::text, j.schedule::text, ''UTC''::text, null::text, null::text, null::timestamptz, null::timestamptz, null::timestamptz, null::timestamptz, null::jsonb, null::text
     from %s j where $1 is null or starts_with(j.jobname, $1) order by j.jobname', v_jobs)
    using name_prefix;
end;
$$;

-- pg_cron schedules have no tenant, so there is nothing to remove.
create or replace function better_supabase.unschedule_tenant(tenant text)
returns integer
language sql
security definer
set search_path = ''
as $$
  select 0;
$$;

-- Supabase Cron as the clock: with blocks.queue.options.httpTick, pg_cron calls
-- this every minute (job bsb_jobs_tick). It posts to the URL in the Vault secret
-- jobs_tick_url (the drain route on pgmq, jobs.schedulesRoute on Vercel Queues)
-- with the bearer token in jobs_tick_token, usually CRON_SECRET. Returns the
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
    into v_url using 'jobs_tick_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
    into v_token using 'jobs_tick_token';
  if coalesce(v_url, '') = '' or coalesce(v_token, '') = '' then
    raise warning 'http_tick skipped: set the Vault secrets jobs_tick_url and jobs_tick_token';
    return null;
  end if;
  -- 55 seconds: the drain route runs for up to a minute, and the next tick
  -- comes a minute later. A refused URL or a pg_net backlog of more than 30
  -- seconds skips this tick with a warning, as a missing secret does.
  v_id := better_supabase.http_post(
    url := v_url,
    body := '{}'::jsonb,
    headers := jsonb_build_object(
      'content-type', 'application/json',
      'authorization', 'Bearer ' || v_token
    ),
    timeout_ms := 55000,
    source := 'queue.http_tick',
    max_wait_seconds := 30,
    skip_on_reject := true
  );
  return v_id;
end;
$$;

-- Leases: claim_lease answers claimed (the caller holds it until expires_at),
-- busy (another holder does; retry_after_ms says when it ends) or completed
-- (a holder finished it, and it stays finished until its keep time ends).
-- better_supabase.job_leases is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."job_leases" add column if not exists "scope" text not null default '';
alter table "better_supabase"."job_leases" add column if not exists "key" text;
alter table "better_supabase"."job_leases" add column if not exists "holder" uuid;
alter table "better_supabase"."job_leases" add column if not exists "state" text not null default 'held' constraint bsb_job_leases_state_check check ("state" in ('held', 'completed'));
alter table "better_supabase"."job_leases" add column if not exists "expires_at" timestamptz;
alter table "better_supabase"."job_leases" enable row level security;
grant all on "better_supabase"."job_leases" to service_role;
create unique index if not exists "job_leases_scope_key_key" on "better_supabase"."job_leases" ("scope", "key");

create or replace function better_supabase.claim_lease(scope text, key text, lease_seconds integer default 60)
returns table (lease_state text, lease_holder uuid, lease_expires_at timestamptz, retry_after_ms integer)
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
declare
  token uuid := gen_random_uuid();
  lease_expires_at timestamptz := now() + make_interval(secs => greatest(coalesce(lease_seconds, 60), 1));
  taken "better_supabase"."job_leases"%rowtype;
begin
  -- A held lease that ran out, or a completed one past its keep time, is taken
  -- over; the new holder token makes the former holder's calls return false.
  insert into "better_supabase"."job_leases" as l ("scope", "key", "holder", "state", "expires_at")
  values (scope, key, token, 'held', lease_expires_at)
  on conflict ("scope", "key") do update
    set "holder" = excluded."holder", "state" = 'held', "expires_at" = excluded."expires_at"
    where l."expires_at" <= now()
  returning * into taken;
  if found then
    return query select 'claimed'::text, token, lease_expires_at, 0;
    return;
  end if;

  select * into taken from "better_supabase"."job_leases" l
  where l."scope" = claim_lease.scope and l."key" = claim_lease.key;
  if not found then
    -- Released between the insert and the read: the caller can retry at once.
    return query select 'busy'::text, null::uuid, null::timestamptz, 0;
    return;
  end if;
  return query select
    case when taken."state" = 'completed' then 'completed' else 'busy' end,
    null::uuid,
    taken."expires_at",
    greatest(ceil(extract(epoch from taken."expires_at" - now()) * 1000)::integer, 0);
end;
$$;

-- Moves the expiry of a held lease the holder still has; false once it ran out
-- or another holder took it over.
create or replace function better_supabase.extend_lease_claim(scope text, key text, holder uuid, lease_seconds integer default 60)
returns boolean
language sql
set search_path = ''
as $$
  with extended as (
    update "better_supabase"."job_leases" l
    set "expires_at" = now() + make_interval(secs => greatest(coalesce(extend_lease_claim.lease_seconds, 60), 1))
    where l."scope" = extend_lease_claim.scope and l."key" = extend_lease_claim.key
      and l."holder" = extend_lease_claim.holder and l."state" = 'held'
      and l."expires_at" > now()
    returning 1
  )
  select exists (select 1 from extended)
$$;

-- Marks the work done: later claims answer completed for keep_seconds (a day by
-- default), then the key can be claimed again. False when another holder took
-- the lease over.
create or replace function better_supabase.complete_lease(scope text, key text, holder uuid, keep_seconds integer default 86400)
returns boolean
language sql
set search_path = ''
as $$
  with done as (
    update "better_supabase"."job_leases" l
    set "state" = 'completed',
        "expires_at" = now() + make_interval(secs => greatest(coalesce(complete_lease.keep_seconds, 86400), 1))
    where l."scope" = complete_lease.scope and l."key" = complete_lease.key
      and l."holder" = complete_lease.holder and l."state" = 'held'
    returning 1
  )
  select exists (select 1 from done)
$$;

-- On failure: gives the lease up so the next claim succeeds at once. False when
-- another holder has it now, or it was completed.
create or replace function better_supabase.release_lease_claim(scope text, key text, holder uuid)
returns boolean
language sql
set search_path = ''
as $$
  with released as (
    delete from "better_supabase"."job_leases" l
    where l."scope" = release_lease_claim.scope and l."key" = release_lease_claim.key
      and l."holder" = release_lease_claim.holder and l."state" = 'held'
    returning 1
  )
  select exists (select 1 from released)
$$;

revoke execute on function better_supabase.index_job_queue(text) from public, anon, authenticated;
grant execute on function better_supabase.index_job_queue(text) to service_role;
revoke execute on function better_supabase.ensure_job_queue(text) from public, anon, authenticated;
grant execute on function better_supabase.ensure_job_queue(text) to service_role;
revoke execute on function better_supabase.enqueue_job(text, jsonb, integer, integer, text, boolean) from public, anon, authenticated;
grant execute on function better_supabase.enqueue_job(text, jsonb, integer, integer, text, boolean) to service_role;
revoke execute on function better_supabase.enqueue_job_once(text, jsonb, text, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.enqueue_job_once(text, jsonb, text, integer, integer) to service_role;
revoke execute on function better_supabase.claim_jobs(text, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_jobs(text, integer, integer) to service_role;
revoke execute on function better_supabase.ready_job_queues(text[]) from public, anon, authenticated;
grant execute on function better_supabase.ready_job_queues(text[]) to service_role;
revoke execute on function better_supabase.complete_job(text, bigint, integer, text, text) from public, anon, authenticated;
grant execute on function better_supabase.complete_job(text, bigint, integer, text, text) to service_role;
revoke execute on function better_supabase.fail_job(text, bigint, integer, text, integer, boolean) from public, anon, authenticated;
grant execute on function better_supabase.fail_job(text, bigint, integer, text, integer, boolean) to service_role;
revoke execute on function better_supabase.extend_job_lease(text, bigint, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.extend_job_lease(text, bigint, integer, integer) to service_role;
revoke execute on function better_supabase.schedule_job(text, text, text, jsonb, text, timestamptz, text, text) from public, anon, authenticated;
grant execute on function better_supabase.schedule_job(text, text, text, jsonb, text, timestamptz, text, text) to service_role;
revoke execute on function better_supabase.schedule_has_work(text) from public, anon, authenticated;
grant execute on function better_supabase.schedule_has_work(text) to service_role;
revoke execute on function better_supabase.cron_schedule_valid(text) from public, anon, authenticated;
grant execute on function better_supabase.cron_schedule_valid(text) to service_role;
revoke execute on function better_supabase.unschedule_job(text) from public, anon, authenticated;
grant execute on function better_supabase.unschedule_job(text) to service_role;
revoke execute on function better_supabase.list_schedules(text, text) from public, anon, authenticated;
grant execute on function better_supabase.list_schedules(text, text) to service_role;
revoke execute on function better_supabase.unschedule_tenant(text) from public, anon, authenticated;
grant execute on function better_supabase.unschedule_tenant(text) to service_role;
revoke execute on function better_supabase.claim_due_schedules(integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_due_schedules(integer, integer) to service_role;
revoke execute on function better_supabase.advance_schedule(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function better_supabase.advance_schedule(text, timestamptz, timestamptz) to service_role;
revoke execute on function better_supabase.purge_job_archive(text, interval, integer, interval) from public, anon, authenticated;
grant execute on function better_supabase.purge_job_archive(text, interval, integer, interval) to service_role;
revoke execute on function better_supabase.replay_dead_job(text, bigint) from public, anon, authenticated;
grant execute on function better_supabase.replay_dead_job(text, bigint) to service_role;
revoke execute on function better_supabase.job_queue_stats(text) from public, anon, authenticated;
grant execute on function better_supabase.job_queue_stats(text) to service_role;
revoke execute on function better_supabase.job_queue_stats_many(text[]) from public, anon, authenticated;
grant execute on function better_supabase.job_queue_stats_many(text[]) to service_role;
revoke execute on function better_supabase.get_job(text, bigint) from public, anon, authenticated;
grant execute on function better_supabase.get_job(text, bigint) to service_role;
revoke execute on function better_supabase.list_dead_jobs(text, integer, bigint) from public, anon, authenticated;
grant execute on function better_supabase.list_dead_jobs(text, integer, bigint) to service_role;
revoke execute on function better_supabase.retry_dead_jobs(text, bigint[], integer) from public, anon, authenticated;
grant execute on function better_supabase.retry_dead_jobs(text, bigint[], integer) to service_role;
revoke execute on function better_supabase.http_tick() from public, anon, authenticated;
grant execute on function better_supabase.http_tick() to service_role;
revoke execute on function better_supabase.claim_lease(text, text, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_lease(text, text, integer) to service_role;
revoke execute on function better_supabase.extend_lease_claim(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function better_supabase.extend_lease_claim(text, text, uuid, integer) to service_role;
revoke execute on function better_supabase.complete_lease(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function better_supabase.complete_lease(text, text, uuid, integer) to service_role;
revoke execute on function better_supabase.release_lease_claim(text, text, uuid) from public, anon, authenticated;
grant execute on function better_supabase.release_lease_claim(text, text, uuid) to service_role;

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_007_queue.sql
-- better-supabase module: queue
-- @bsb-block-data queue
-- @bsb-hash sha256:c02fb32a64f2b61affc75ef70c18c3c1f906d64718f393dc17348ea969818b0c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgmq";

-- Indexes the queues that existed before the module.
select better_supabase.index_job_queue(q.queue_name) from pgmq.list_queues() q;

insert into better_supabase.blocks (name, version, mode)
values ('queue', 18, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_007_queue.sql
-- better-supabase module: queue
-- @bsb-block queue@18 managed
-- @bsb-hash sha256:18dd497175d7d2a414f4dcae0402c95091d8ba71f84dcb2e2dedadfeb4446026
-- Typed jobs on Supabase Queues (pgmq) or a plain table (blocks.queue.options.backend): leases, retries with backoff, dead letters, deduplication keys, queue stats, and schedules with pg_cron or the drain route.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Supabase Queues. Messages are {payload, max_attempts, dedupe_key?, last_error?};
-- pgmq's read_ct is the attempt number and vt the lease.
create extension if not exists pgmq;

-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function better_supabase.job_queue_notify()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', pg_catalog.json_build_object('kind', 'queue', 'queue', tg_argv[0])::text);
  end if;
  return null;
end;
$$;
revoke all on function better_supabase.job_queue_notify() from public;

-- Deduplicated enqueues look the key up under an advisory lock, so each
-- queue table and its archive (enqueue_job_once) get a partial index on it.
-- Each queue table also gets the statement trigger that notifies
-- better_supabase_work, and autovacuum settings for a table whose rows all
-- turn over.
create or replace function better_supabase.index_job_queue(queue text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  execute format(
    'create or replace trigger bsb_notify_work after insert on pgmq.%I referencing new table as new_rows for each statement execute function better_supabase.job_queue_notify(%L)',
    'q_' || queue,
    queue
  );
  -- pgmq sets no storage options. Every claim and archive leaves a dead row,
  -- so vacuum after 1,000 of them instead of after 20% of the table.
  execute format(
    'alter table pgmq.%I set (autovacuum_vacuum_scale_factor = 0, autovacuum_vacuum_threshold = 1000, autovacuum_analyze_scale_factor = 0, autovacuum_analyze_threshold = 1000)',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I ((message ->> ''dedupe_key'')) where message ? ''dedupe_key''',
    'q_' || queue || '_dedupe_idx',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (vt)',
    'q_' || queue || '_vt_idx',
    'q_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I ((message ->> ''dedupe_key'')) where message ? ''dedupe_key''',
    'a_' || queue || '_dedupe_idx',
    'a_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (msg_id desc) where message ? ''dead''',
    'a_' || queue || '_dead_idx',
    'a_' || queue
  );
  execute format(
    'create index if not exists %I on pgmq.%I (archived_at)',
    'a_' || queue || '_archived_at_idx',
    'a_' || queue
  );
end;
$$;

-- Queue names: lowercase letters, digits and underscores (pgmq's rule).
create or replace function better_supabase.ensure_job_queue(queue text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
    -- Two first enqueues can both see no queue; the slower create then fails.
    begin
      perform pgmq.create(queue);
    exception when unique_violation or duplicate_table or duplicate_object then
      if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
        raise;
      end if;
    end;
    perform better_supabase.index_job_queue(queue);
  end if;
end;
$$;

-- While a message with dedupe_key is waiting or running, enqueueing again
-- returns its id, and a waiting message moves to the earlier of its time and
-- the new delay. With dedupe_running false only a message no worker has
-- claimed yet counts, so a change made during a run queues one follow-up.
create or replace function better_supabase.enqueue_job(
  queue text,
  payload jsonb default '{}',
  delay integer default 0,
  max_attempts integer default 5,
  dedupe_key text default null,
  dedupe_running boolean default true
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing bigint;
begin
  perform better_supabase.ensure_job_queue(queue);
  if dedupe_key is not null then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(queue), pg_catalog.hashtext(dedupe_key));
    execute format('select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 and ($2 or read_ct = 0) limit 1', 'q_' || queue)
      into existing using dedupe_key, dedupe_running;
    if existing is not null then
      -- A message nobody has read yet moves earlier when this enqueue is due
      -- sooner, never later.
      execute format('update pgmq.%I set vt = least(vt, clock_timestamp() + make_interval(secs => $2)) where msg_id = $1 and read_ct = 0', 'q_' || queue)
        using existing, greatest(delay, 0);
      return existing;
    end if;
  end if;
  return (
    select pgmq.send(
      queue,
      jsonb_build_object('payload', payload, 'max_attempts', max_attempts)
        || case when dedupe_key is null then '{}'::jsonb else jsonb_build_object('dedupe_key', dedupe_key) end,
      greatest(delay, 0)
    )
  );
end;
$$;

-- Enqueues once per dedupe_key: while a message with the key is waiting,
-- running or still archived (until purge_job_archive removes it), returns
-- its id with duplicate true instead.
create or replace function better_supabase.enqueue_job_once(
  queue text,
  payload jsonb,
  dedupe_key text,
  delay integer default 0,
  max_attempts integer default 5
)
returns table (id bigint, duplicate boolean)
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing bigint;
begin
  if dedupe_key is null then
    raise exception 'enqueue_job_once needs a dedupe_key' using errcode = '22004';
  end if;
  perform better_supabase.ensure_job_queue(queue);
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(queue), pg_catalog.hashtext(dedupe_key));
  execute format('select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 union all select msg_id from pgmq.%I where message ? ''dedupe_key'' and message ->> ''dedupe_key'' = $1 limit 1', 'q_' || queue, 'a_' || queue)
    into existing using dedupe_key;
  if existing is not null then
    id := existing;
    duplicate := true;
  else
    id := better_supabase.enqueue_job(queue, payload, delay, max_attempts, dedupe_key);
    duplicate := false;
  end if;
  return next;
end;
$$;

-- A message read past max_attempts lost its worker on the last attempt
-- (fail_job archives it otherwise), so the claim archives it as dead.
-- The claim goes through pgmq.read, the official Queues API. pgmq.read orders
-- by msg_id, so delayed and backed-off messages at the head make each claim
-- walk past them (5.9 ms against 0.010 ms with 100,000 delayed messages ahead);
-- pgmq/pgmq#606 tracks a (vt, msg_id) order and index in pgmq itself, which
-- this claim picks up without a change. Call it once per transaction, since
-- claims that pile up in one transaction get slower with each one (720 against
-- 78 microseconds per message at 10,000), and claim a batch for cheap handlers.
create or replace function better_supabase.claim_jobs(queue text, lease integer default 300, batch integer default 1)
returns table (id bigint, attempts integer, enqueued_at timestamptz, visible_until timestamptz, message jsonb)
language plpgsql
security definer
set search_path = ''
as $$
declare
  r record;
  dead bigint[] := '{}';
begin
  perform better_supabase.ensure_job_queue(queue);
  for r in select * from pgmq.read(queue, lease, batch) loop
    if r.read_ct > coalesce((r.message ->> 'max_attempts')::integer, 5) then
      dead := dead || r.msg_id;
    else
      id := r.msg_id;
      attempts := r.read_ct;
      enqueued_at := r.enqueued_at;
      visible_until := r.vt;
      message := r.message;
      return next;
    end if;
  end loop;
  if cardinality(dead) > 0 then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', ''The lease ran out on the last attempt'', ''dead'', true) where msg_id = any ($1)', 'q_' || queue)
      using dead;
    perform pgmq.archive(queue, dead);
  end if;
end;
$$;

-- The queues among queues that have a message claim_jobs takes now, so a
-- drain skips the empty ones in one round trip. A queue without its pgmq
-- table has none.
create or replace function better_supabase.ready_job_queues(queues text[])
returns table (queue text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_name text;
  v_ready boolean;
begin
  foreach v_name in array coalesce(queues, '{}') loop
    if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || v_name)) is not null then
      execute format('select exists (select 1 from pgmq.%I where vt <= clock_timestamp())', 'q_' || v_name)
        into v_ready;
      if v_ready then
        queue := v_name;
        return next;
      end if;
    end if;
  end loop;
end;
$$;

-- Each claim bumps read_ct, so a stale worker (its lease expired and another
-- worker claimed the message) no longer matches and gets false / null.

create or replace function better_supabase.complete_job(
  queue text,
  job_id bigint,
  attempt integer,
  outcome text default null,
  note text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if complete_job.outcome is not null and complete_job.outcome <> 'skipped' then
    raise exception 'outcome must be skipped or null' using errcode = '22023', hint = 'QUEUE_OUTCOME_INVALID';
  end if;
  if hit is null then
    return false;
  end if;
  if complete_job.outcome is not null then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''outcome'', $2::text) || case when $3::text is null then ''{}''::jsonb else jsonb_build_object(''skip_reason'', $3::text) end where msg_id = $1', 'q_' || queue)
      using job_id, complete_job.outcome, left(complete_job.note, 4000);
  end if;
  return pgmq.archive(queue, job_id);
end;
$$;

-- Retries with exponential backoff and full jitter (a random wait up to 10s,
-- 20s, 40s, ... at most an hour) until max_attempts, then archives the
-- message with dead = true.

create or replace function better_supabase.fail_job(
  queue text,
  job_id bigint,
  attempt integer,
  error text,
  retry_in integer default null,
  permanent boolean default false
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg jsonb;
begin
  execute format('select message from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into msg using job_id, attempt;
  if msg is null then
    return null;
  end if;
  if coalesce(fail_job.permanent, false) or attempt >= coalesce((msg ->> 'max_attempts')::integer, 5) then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', $2::text, ''dead'', true, ''dead_reason'', $3::text) where msg_id = $1', 'q_' || queue)
      using job_id, left(error, 4000), case when coalesce(fail_job.permanent, false) then 'permanent' else 'attempts' end;
    perform pgmq.archive(queue, job_id);
    return 'dead';
  end if;
  execute format('update pgmq.%I set message = message || jsonb_build_object(''last_error'', $2::text), vt = clock_timestamp() + make_interval(secs => $3) where msg_id = $1', 'q_' || queue)
    using job_id, left(error, 4000), coalesce(retry_in, 1 + floor(random() * least(3600, 10 * power(2, attempt - 1)))::integer);
  return 'queued';
end;
$$;

create or replace function better_supabase.extend_job_lease(queue text, job_id bigint, attempt integer, lease integer)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if hit is null then
    return false;
  end if;
  perform pgmq.set_vt(queue, job_id, lease);
  return true;
end;
$$;

-- pgmq keeps completed and dead messages in pgmq.a_<queue>. Deletes up to
-- batch of them archived longer than older_than, or dead_older_than for dead
-- letters, which are kept longer so they can be replayed.
create or replace function better_supabase.purge_job_archive(
  queue text,
  older_than interval default '7 days',
  batch integer default 10000,
  dead_older_than interval default '30 days'
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  purged integer;
begin
  null;
  execute format(
    'with purged as (delete from pgmq.%1$I where msg_id in (select a.msg_id from pgmq.%1$I a where a.archived_at < now() - case when a.message ? ''dead'' then $3 else $1 end order by a.msg_id limit $2) returning 1) select count(*)::integer from purged',
    'a_' || queue
  ) into purged using older_than, batch, dead_older_than;
  return purged;
end;
$$;

-- Enqueues a dead letter again with its payload, attempts and dedupe key,
-- and removes it from the archive. Returns the new id, or null when job_id
-- is not a dead letter of the queue.
create or replace function better_supabase.replay_dead_job(queue text, job_id bigint)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  msg jsonb;
begin
  perform better_supabase.ensure_job_queue(queue);
  execute format('delete from pgmq.%I where msg_id = $1 and message ? ''dead'' returning message', 'a_' || queue)
    into msg using job_id;
  if msg is null then
    return null;
  end if;
  return better_supabase.enqueue_job(
    queue,
    coalesce(msg -> 'payload', '{}'),
    0,
    coalesce((msg ->> 'max_attempts')::integer, 5),
    msg ->> 'dedupe_key'
  );
end;
$$;

-- Counts for an admin page: ready (visible now), in flight (claimed, or
-- waiting out a retry backoff), delayed (enqueued for later, never claimed),
-- dead letters, and the age of the oldest message not yet done.
create or replace function better_supabase.job_queue_stats(queue text)
returns table (ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is null then
    return query select 0::bigint, 0::bigint, 0::bigint, 0::bigint, null::double precision;
    return;
  end if;
  return query execute format(
    'select count(*) filter (where q.vt <= clock_timestamp()),
       count(*) filter (where q.vt > clock_timestamp() and q.read_ct > 0),
       count(*) filter (where q.vt > clock_timestamp() and q.read_ct = 0),
       (select count(*) from pgmq.%2$I a where a.message ? ''dead''),
       extract(epoch from clock_timestamp() - min(q.enqueued_at))::double precision
     from pgmq.%1$I q',
    'q_' || queue, 'a_' || queue
  );
end;
$$;

-- One message's state without its payload: waiting, running, done or dead.
-- Null when the id is unknown or purge_job_archive removed it, and for a dead
-- letter that replay_dead_job moved to a new id.
create or replace function better_supabase.get_job(queue text, job_id bigint)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  found jsonb;
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'q_' || queue)) is not null then
    execute format($q$
      select jsonb_build_object(
        'queue', %L,
        'id', msg_id,
        'state', case when read_ct > 0 and vt > clock_timestamp() and not message ? 'last_error' then 'running' else 'waiting' end,
        'attempts', read_ct,
        'enqueuedAt', enqueued_at,
        'lastError', message ->> 'last_error',
        'maxAttempts', coalesce((message ->> 'max_attempts')::integer, 5))
      from pgmq.%I where msg_id = $1$q$, queue, 'q_' || queue)
      into found using job_id;
    if found is not null then
      return found;
    end if;
  end if;
  if pg_catalog.to_regclass(format('pgmq.%I', 'a_' || queue)) is not null then
    execute format($q$
      select jsonb_build_object(
        'queue', %L,
        'id', msg_id,
        'state', case when message ? 'dead' then 'dead' else 'done' end,
        'attempts', read_ct,
        'enqueuedAt', enqueued_at,
        'finishedAt', archived_at,
        'lastError', message ->> 'last_error',
        'maxAttempts', coalesce((message ->> 'max_attempts')::integer, 5),
        'outcome', message ->> 'outcome',
        'skipReason', message ->> 'skip_reason')
      from pgmq.%I where msg_id = $1$q$, queue, 'a_' || queue)
      into found using job_id;
    if found is not null then
      return found;
    end if;
  end if;
  return null;
end;
$$;

-- A queue's dead letters, newest first, before before_id when given.
create or replace function better_supabase.list_dead_jobs(queue text, max_rows integer default 100, before_id bigint default null)
returns table (id bigint, attempts integer, enqueued_at timestamptz, died_at timestamptz, message jsonb)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if pg_catalog.to_regclass(format('pgmq.%I', 'a_' || queue)) is null then
    return;
  end if;
  return query execute format(
    'select a.msg_id, a.read_ct, a.enqueued_at, a.archived_at, a.message from pgmq.%I a
     where a.message ? ''dead'' and ($2 is null or a.msg_id < $2)
     order by a.msg_id desc limit least(greatest($1, 1), 1000)',
    'a_' || queue
  ) using max_rows, before_id;
end;
$$;

-- Enqueues dead letters again: the ids given, or the newest batch of them.
-- Returns how many went back on the queue.
create or replace function better_supabase.retry_dead_jobs(queue text, ids bigint[] default null, batch integer default 1000)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  dead_id bigint;
  retried integer := 0;
begin
  for dead_id in
    select d.id from better_supabase.list_dead_jobs(queue, batch) d where ids is null
    union all
    select unnest(ids) where ids is not null
  loop
    if better_supabase.replay_dead_job(queue, dead_id) is not null then
      retried := retried + 1;
    end if;
  end loop;
  return retried;
end;
$$;

-- Counts for many queues in one round trip, matching job_queue_stats(queue).
create or replace function better_supabase.job_queue_stats_many(queues text[])
returns table (queue text, ready bigint, in_flight bigint, delayed bigint, dead bigint, oldest_age_seconds double precision)
language sql
stable
security invoker
set search_path = ''
as $$
  select q.name, s.ready, s.in_flight, s.delayed, s.dead, s.oldest_age_seconds
  from (
    select distinct u.name
    from unnest(coalesce(job_queue_stats_many.queues, '{}')) as u(name)
  ) q
  cross join lateral better_supabase.job_queue_stats(q.name) s;
$$;

create or replace function better_supabase.schedule_has_work(probe text)
returns boolean
language plpgsql
set search_path = ''
as $$
declare
  v_probe regprocedure := pg_catalog.to_regprocedure(probe || '()');
  v_work boolean;
begin
  if v_probe is null then
    return true;
  end if;
  execute format('select %s()', v_probe::oid::regproc) into v_work;
  return coalesce(v_work, true);
exception when others then
  return true;
end;
$$;

-- Whether the drain scheduler understands a schedule: five cron fields (lists,
-- ranges, steps, JAN or MON names) inside their ranges, a macro such as @daily,
-- or an interval such as 5 minutes. assertCron in TypeScript applies the same rules.
create or replace function better_supabase.cron_schedule_valid(schedule text)
returns boolean
language plpgsql
immutable
set search_path = ''
as $$
declare
  v_text text := btrim(coalesce(schedule, ''), E' \t\r\n');
  v_fields text[];
  v_field text;
  v_part text;
  v_match text[];
  v_min integer;
  v_max integer;
  v_from numeric;
  v_to numeric;
  v_step numeric;
  v_mins constant integer[] := array[0, 0, 1, 1, 0];
  v_maxes constant integer[] := array[59, 23, 31, 12, 7];
  v_months constant text[] := array['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
  v_days constant text[] := array['sun', 'mon', 'tue', 'wed', 'thu', 'fri', 'sat'];
begin
  if lower(v_text) in ('@yearly', '@annually', '@monthly', '@weekly', '@daily', '@midnight', '@hourly') then
    return true;
  end if;
  v_match := regexp_match(v_text, '^([0-9]+)[[:space:]]+(second|minute|hour)s?$', 'i');
  if v_match is not null then
    return v_match[1]::numeric >= 1;
  end if;
  v_fields := regexp_split_to_array(v_text, '[[:space:]]+');
  if cardinality(v_fields) <> 5 then
    return false;
  end if;
  for i in 1..5 loop
    v_field := lower(v_fields[i]);
    if i = 4 then
      for n in 1..12 loop
        v_field := replace(v_field, v_months[n], n::text);
      end loop;
    elsif i = 5 then
      for n in 1..7 loop
        v_field := replace(v_field, v_days[n], (n - 1)::text);
      end loop;
    end if;
    v_min := v_mins[i];
    v_max := v_maxes[i];
    foreach v_part in array string_to_array(v_field, ',') loop
      v_match := regexp_match(v_part, '^(\*|([0-9]+)(-([0-9]+))?)(/([0-9]+))?$');
      if v_match is null then
        return false;
      end if;
      v_step := coalesce(v_match[6]::numeric, 1);
      if v_match[1] = '*' then
        v_from := v_min;
        v_to := v_max;
      else
        v_from := v_match[2]::numeric;
        v_to := coalesce(v_match[4]::numeric, case when v_match[6] is null then v_from else v_max end);
      end if;
      if v_step < 1 or v_from < v_min or v_to > v_max or v_from > v_to then
        return false;
      end if;
    end loop;
  end loop;
  return true;
end;
$$;

-- Recurring jobs with pg_cron, in cron.timezone (UTC unless the project changed it):
-- select better_supabase.schedule_job('nightly-digest', '0 3 * * *', 'emails', '{"kind": "digest"}');
-- For another time zone or a tenant per schedule, set
-- blocks.queue.options.scheduler to "drain".
create or replace function better_supabase.schedule_job(
  job_name text,
  schedule text,
  queue text,
  payload jsonb default '{}',
  timezone text default 'UTC',
  next_run timestamptz default null,
  tenant text default null,
  probe text default null
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  -- pg_cron is optional: its functions are looked up, not named, so
  -- plpgsql_check (supabase db lint) passes without the extension.
  v_schedule regprocedure := pg_catalog.to_regprocedure('cron.schedule(text, text, text)');
  v_id bigint;
begin
  if tenant is not null then
    raise exception 'pg_cron schedules have no tenant; set blocks.queue.options.scheduler to "drain" to keep one per schedule';
  end if;
  if v_schedule is null then
    raise exception 'schedule_job needs pg_cron: create extension pg_cron with schema pg_catalog, or set blocks.queue.options.scheduler to "drain"';
  end if;
  if timezone <> 'UTC' then
    raise exception 'pg_cron runs schedules in cron.timezone, not %; set blocks.queue.options.scheduler to "drain" for per-schedule time zones', timezone;
  end if;
  perform better_supabase.ensure_job_queue(queue);
  if probe is not null and not exists (
    select 1 from pg_catalog.pg_proc p
    where p.oid = pg_catalog.to_regprocedure(probe || '()') and p.prorettype = 'boolean'::regtype
  ) then
    raise exception 'The probe % is not a function without arguments that returns boolean', probe using errcode = '22023';
  end if;
  begin
    execute format('select %s($1::text, $2::text, $3::text)', v_schedule::oid::regproc)
      into v_id
      using job_name, schedule, format('select better_supabase.enqueue_job(%L, %L::jsonb)', queue, payload::text)
        || case when probe is null then '' else format(' where better_supabase.schedule_has_work(%L)', probe) end;
  exception when others then
    if sqlerrm ilike '%invalid schedule%' then
      raise exception 'Invalid schedule %: %', schedule, sqlerrm
        using errcode = '22023', hint = 'SCHEDULE_INVALID';
    end if;
    raise;
  end;
  return v_id;
end;
$$;

create or replace function better_supabase.unschedule_job(job_name text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_unschedule regprocedure := pg_catalog.to_regprocedure('cron.unschedule(text)');
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
  v_found boolean;
  v_removed boolean;
begin
  if v_unschedule is null or v_jobs is null then
    return false;
  end if;
  -- cron.unschedule raises for a name it doesn't know.
  execute format('select exists (select 1 from %s j where j.jobname = $1)', v_jobs)
    into v_found
    using job_name;
  if not v_found then
    return false;
  end if;
  execute format('select %s($1::text)', v_unschedule::oid::regproc)
    into v_removed
    using job_name;
  return v_removed;
end;
$$;

-- pg_cron enqueues the runs itself, so the drain route has no schedules to claim.
create or replace function better_supabase.claim_due_schedules(lease integer default 60, batch integer default 100)
returns table (job_name text, schedule text, timezone text, queue text, payload jsonb, next_run timestamptz, first_after timestamptz)
language sql
security definer
set search_path = ''
as $$
  select null::text, null::text, null::text, null::text, null::jsonb, null::timestamptz, null::timestamptz where false;
$$;

create or replace function better_supabase.advance_schedule(job_name text, ran timestamptz, next_run timestamptz)
returns boolean
language sql
security definer
set search_path = ''
as $$
  select false;
$$;

-- pg_cron's jobs whose name starts with name_prefix. pg_cron keeps no queue,
-- payload, tenant or next run, so those are null.
create or replace function better_supabase.list_schedules(name_prefix text default null, for_tenant text default null)
returns table (job_name text, schedule text, timezone text, queue text, tenant text, next_run timestamptz, last_run timestamptz, lock_expires_at timestamptz, created_at timestamptz, payload jsonb, probe text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_jobs regclass := pg_catalog.to_regclass('cron.job');
begin
  if v_jobs is null or list_schedules.for_tenant is not null then
    return;
  end if;
  return query execute format(
    'select j.jobname::text, j.schedule::text, ''UTC''::text, null::text, null::text, null::timestamptz, null::timestamptz, null::timestamptz, null::timestamptz, null::jsonb, null::text
     from %s j where $1 is null or starts_with(j.jobname, $1) order by j.jobname', v_jobs)
    using name_prefix;
end;
$$;

-- pg_cron schedules have no tenant, so there is nothing to remove.
create or replace function better_supabase.unschedule_tenant(tenant text)
returns integer
language sql
security definer
set search_path = ''
as $$
  select 0;
$$;

-- Supabase Cron as the clock: with blocks.queue.options.httpTick, pg_cron calls
-- this every minute (job bsb_jobs_tick). It posts to the URL in the Vault secret
-- jobs_tick_url (the drain route on pgmq, jobs.schedulesRoute on Vercel Queues)
-- with the bearer token in jobs_tick_token, usually CRON_SECRET. Returns the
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
    into v_url using 'jobs_tick_url';
  execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
    into v_token using 'jobs_tick_token';
  if coalesce(v_url, '') = '' or coalesce(v_token, '') = '' then
    raise warning 'http_tick skipped: set the Vault secrets jobs_tick_url and jobs_tick_token';
    return null;
  end if;
  -- 55 seconds: the drain route runs for up to a minute, and the next tick
  -- comes a minute later. A refused URL or a pg_net backlog of more than 30
  -- seconds skips this tick with a warning, as a missing secret does.
  v_id := better_supabase.http_post(
    url := v_url,
    body := '{}'::jsonb,
    headers := jsonb_build_object(
      'content-type', 'application/json',
      'authorization', 'Bearer ' || v_token
    ),
    timeout_ms := 55000,
    source := 'queue.http_tick',
    max_wait_seconds := 30,
    skip_on_reject := true
  );
  return v_id;
end;
$$;

-- Leases: claim_lease answers claimed (the caller holds it until expires_at),
-- busy (another holder does; retry_after_ms says when it ends) or completed
-- (a holder finished it, and it stays finished until its keep time ends).
create table "better_supabase"."job_leases" (
  "scope" text not null default '',
  "key" text not null,
  "holder" uuid not null,
  "state" text not null default 'held' constraint bsb_job_leases_state_check check ("state" in ('held', 'completed')),
  "expires_at" timestamptz not null,
  primary key ("scope", "key")
);
alter table "better_supabase"."job_leases" enable row level security;
revoke all on "better_supabase"."job_leases" from public, anon, authenticated;
grant all on "better_supabase"."job_leases" to service_role;

create or replace function better_supabase.claim_lease(scope text, key text, lease_seconds integer default 60)
returns table (lease_state text, lease_holder uuid, lease_expires_at timestamptz, retry_after_ms integer)
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
declare
  token uuid := gen_random_uuid();
  lease_expires_at timestamptz := now() + make_interval(secs => greatest(coalesce(lease_seconds, 60), 1));
  taken "better_supabase"."job_leases"%rowtype;
begin
  -- A held lease that ran out, or a completed one past its keep time, is taken
  -- over; the new holder token makes the former holder's calls return false.
  insert into "better_supabase"."job_leases" as l ("scope", "key", "holder", "state", "expires_at")
  values (scope, key, token, 'held', lease_expires_at)
  on conflict ("scope", "key") do update
    set "holder" = excluded."holder", "state" = 'held', "expires_at" = excluded."expires_at"
    where l."expires_at" <= now()
  returning * into taken;
  if found then
    return query select 'claimed'::text, token, lease_expires_at, 0;
    return;
  end if;

  select * into taken from "better_supabase"."job_leases" l
  where l."scope" = claim_lease.scope and l."key" = claim_lease.key;
  if not found then
    -- Released between the insert and the read: the caller can retry at once.
    return query select 'busy'::text, null::uuid, null::timestamptz, 0;
    return;
  end if;
  return query select
    case when taken."state" = 'completed' then 'completed' else 'busy' end,
    null::uuid,
    taken."expires_at",
    greatest(ceil(extract(epoch from taken."expires_at" - now()) * 1000)::integer, 0);
end;
$$;

-- Moves the expiry of a held lease the holder still has; false once it ran out
-- or another holder took it over.
create or replace function better_supabase.extend_lease_claim(scope text, key text, holder uuid, lease_seconds integer default 60)
returns boolean
language sql
set search_path = ''
as $$
  with extended as (
    update "better_supabase"."job_leases" l
    set "expires_at" = now() + make_interval(secs => greatest(coalesce(extend_lease_claim.lease_seconds, 60), 1))
    where l."scope" = extend_lease_claim.scope and l."key" = extend_lease_claim.key
      and l."holder" = extend_lease_claim.holder and l."state" = 'held'
      and l."expires_at" > now()
    returning 1
  )
  select exists (select 1 from extended)
$$;

-- Marks the work done: later claims answer completed for keep_seconds (a day by
-- default), then the key can be claimed again. False when another holder took
-- the lease over.
create or replace function better_supabase.complete_lease(scope text, key text, holder uuid, keep_seconds integer default 86400)
returns boolean
language sql
set search_path = ''
as $$
  with done as (
    update "better_supabase"."job_leases" l
    set "state" = 'completed',
        "expires_at" = now() + make_interval(secs => greatest(coalesce(complete_lease.keep_seconds, 86400), 1))
    where l."scope" = complete_lease.scope and l."key" = complete_lease.key
      and l."holder" = complete_lease.holder and l."state" = 'held'
    returning 1
  )
  select exists (select 1 from done)
$$;

-- On failure: gives the lease up so the next claim succeeds at once. False when
-- another holder has it now, or it was completed.
create or replace function better_supabase.release_lease_claim(scope text, key text, holder uuid)
returns boolean
language sql
set search_path = ''
as $$
  with released as (
    delete from "better_supabase"."job_leases" l
    where l."scope" = release_lease_claim.scope and l."key" = release_lease_claim.key
      and l."holder" = release_lease_claim.holder and l."state" = 'held'
    returning 1
  )
  select exists (select 1 from released)
$$;

revoke execute on function better_supabase.index_job_queue(text) from public, anon, authenticated;
grant execute on function better_supabase.index_job_queue(text) to service_role;
revoke execute on function better_supabase.ensure_job_queue(text) from public, anon, authenticated;
grant execute on function better_supabase.ensure_job_queue(text) to service_role;
revoke execute on function better_supabase.enqueue_job(text, jsonb, integer, integer, text, boolean) from public, anon, authenticated;
grant execute on function better_supabase.enqueue_job(text, jsonb, integer, integer, text, boolean) to service_role;
revoke execute on function better_supabase.enqueue_job_once(text, jsonb, text, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.enqueue_job_once(text, jsonb, text, integer, integer) to service_role;
revoke execute on function better_supabase.claim_jobs(text, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_jobs(text, integer, integer) to service_role;
revoke execute on function better_supabase.ready_job_queues(text[]) from public, anon, authenticated;
grant execute on function better_supabase.ready_job_queues(text[]) to service_role;
revoke execute on function better_supabase.complete_job(text, bigint, integer, text, text) from public, anon, authenticated;
grant execute on function better_supabase.complete_job(text, bigint, integer, text, text) to service_role;
revoke execute on function better_supabase.fail_job(text, bigint, integer, text, integer, boolean) from public, anon, authenticated;
grant execute on function better_supabase.fail_job(text, bigint, integer, text, integer, boolean) to service_role;
revoke execute on function better_supabase.extend_job_lease(text, bigint, integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.extend_job_lease(text, bigint, integer, integer) to service_role;
revoke execute on function better_supabase.schedule_job(text, text, text, jsonb, text, timestamptz, text, text) from public, anon, authenticated;
grant execute on function better_supabase.schedule_job(text, text, text, jsonb, text, timestamptz, text, text) to service_role;
revoke execute on function better_supabase.schedule_has_work(text) from public, anon, authenticated;
grant execute on function better_supabase.schedule_has_work(text) to service_role;
revoke execute on function better_supabase.cron_schedule_valid(text) from public, anon, authenticated;
grant execute on function better_supabase.cron_schedule_valid(text) to service_role;
revoke execute on function better_supabase.unschedule_job(text) from public, anon, authenticated;
grant execute on function better_supabase.unschedule_job(text) to service_role;
revoke execute on function better_supabase.list_schedules(text, text) from public, anon, authenticated;
grant execute on function better_supabase.list_schedules(text, text) to service_role;
revoke execute on function better_supabase.unschedule_tenant(text) from public, anon, authenticated;
grant execute on function better_supabase.unschedule_tenant(text) to service_role;
revoke execute on function better_supabase.claim_due_schedules(integer, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_due_schedules(integer, integer) to service_role;
revoke execute on function better_supabase.advance_schedule(text, timestamptz, timestamptz) from public, anon, authenticated;
grant execute on function better_supabase.advance_schedule(text, timestamptz, timestamptz) to service_role;
revoke execute on function better_supabase.purge_job_archive(text, interval, integer, interval) from public, anon, authenticated;
grant execute on function better_supabase.purge_job_archive(text, interval, integer, interval) to service_role;
revoke execute on function better_supabase.replay_dead_job(text, bigint) from public, anon, authenticated;
grant execute on function better_supabase.replay_dead_job(text, bigint) to service_role;
revoke execute on function better_supabase.job_queue_stats(text) from public, anon, authenticated;
grant execute on function better_supabase.job_queue_stats(text) to service_role;
revoke execute on function better_supabase.job_queue_stats_many(text[]) from public, anon, authenticated;
grant execute on function better_supabase.job_queue_stats_many(text[]) to service_role;
revoke execute on function better_supabase.get_job(text, bigint) from public, anon, authenticated;
grant execute on function better_supabase.get_job(text, bigint) to service_role;
revoke execute on function better_supabase.list_dead_jobs(text, integer, bigint) from public, anon, authenticated;
grant execute on function better_supabase.list_dead_jobs(text, integer, bigint) to service_role;
revoke execute on function better_supabase.retry_dead_jobs(text, bigint[], integer) from public, anon, authenticated;
grant execute on function better_supabase.retry_dead_jobs(text, bigint[], integer) to service_role;
revoke execute on function better_supabase.http_tick() from public, anon, authenticated;
grant execute on function better_supabase.http_tick() to service_role;
revoke execute on function better_supabase.claim_lease(text, text, integer) from public, anon, authenticated;
grant execute on function better_supabase.claim_lease(text, text, integer) to service_role;
revoke execute on function better_supabase.extend_lease_claim(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function better_supabase.extend_lease_claim(text, text, uuid, integer) to service_role;
revoke execute on function better_supabase.complete_lease(text, text, uuid, integer) from public, anon, authenticated;
grant execute on function better_supabase.complete_lease(text, text, uuid, integer) to service_role;
revoke execute on function better_supabase.release_lease_claim(text, text, uuid) from public, anon, authenticated;
grant execute on function better_supabase.release_lease_claim(text, text, uuid) to service_role;

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_007_queue.sql
-- better-supabase module: queue
-- @bsb-block-data queue
-- @bsb-hash sha256:c02fb32a64f2b61affc75ef70c18c3c1f906d64718f393dc17348ea969818b0c
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create extension if not exists "pgmq";

-- Indexes the queues that existed before the module.
select better_supabase.index_job_queue(q.queue_name) from pgmq.list_queues() q;

insert into better_supabase.blocks (name, version, mode)
values ('queue', 18, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
