SET local check_function_bodies = off;

-- complete_job and fail_job take new arguments with defaults; the old overload would make a named call ambiguous.
-- squawk-ignore ban-drop-function
DROP FUNCTION "better_supabase"."complete_job"(text, bigint, integer);

-- complete_job and fail_job take new arguments with defaults; the old overload would make a named call ambiguous.
-- squawk-ignore ban-drop-function
DROP FUNCTION "better_supabase"."fail_job"(text, bigint, integer, text, integer);

CREATE OR REPLACE FUNCTION better_supabase.complete_job (
  queue   text,
  job_id  bigint,
  attempt integer,
  outcome text    DEFAULT NULL::text,
  note    text    DEFAULT NULL::text
)
  RETURNS boolean
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  hit bigint;
begin
  execute format('select msg_id from pgmq.%I where msg_id = $1 and read_ct = $2 for update', 'q_' || queue)
    into hit using job_id, attempt;
  if hit is null then
    return false;
  end if;
  if complete_job.outcome is not null then
    execute format('update pgmq.%I set message = message || jsonb_build_object(''outcome'', $2::text) || case when $3::text is null then ''{}''::jsonb else jsonb_build_object(''skip_reason'', $3::text) end where msg_id = $1', 'q_' || queue)
      using job_id, complete_job.outcome, left(complete_job.note, 4000);
  end if;
  return pgmq.archive(queue, job_id);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.fail_job (
  queue     text,
  job_id    bigint,
  attempt   integer,
  error     text,
  retry_in  integer DEFAULT NULL::integer,
  permanent boolean DEFAULT false
)
  RETURNS text
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_job (
  queue  text,
  job_id bigint
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
$function$;

REVOKE ALL ON FUNCTION "better_supabase"."complete_job"(text, bigint, integer, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."complete_job"(text, bigint, integer, text, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."fail_job"(text, bigint, integer, text, integer, boolean) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."fail_job"(text, bigint, integer, text, integer, boolean) TO "service_role";
