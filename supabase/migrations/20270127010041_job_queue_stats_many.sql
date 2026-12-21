SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.job_queue_stats_many (
  queues text[]
)
  RETURNS TABLE (
    queue              text,
    ready              bigint,
    in_flight          bigint,
    delayed            bigint,
    dead               bigint,
    oldest_age_seconds double precision
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select q.name, s.ready, s.in_flight, s.delayed, s.dead, s.oldest_age_seconds
  from (
    select distinct u.name
    from unnest(coalesce(job_queue_stats_many.queues, '{}')) as u(name)
  ) q
  cross join lateral better_supabase.job_queue_stats(q.name) s;
$function$;

REVOKE ALL ON FUNCTION "better_supabase"."job_queue_stats_many"(text[]) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."job_queue_stats_many"(text[]) TO "service_role";
