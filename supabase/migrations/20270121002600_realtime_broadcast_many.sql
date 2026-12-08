SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.broadcast_many (
  messages jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
declare
  sent integer;
begin
  if jsonb_typeof(messages) is distinct from 'array' then
    raise exception 'better_supabase.broadcast_many() takes a jsonb array of messages'
      using errcode = '22023';
  end if;
  if exists (
    select 1 from jsonb_array_elements(messages) as m
    where jsonb_typeof(m -> 'topic') is distinct from 'string'
      or jsonb_typeof(m -> 'event') is distinct from 'string'
      or m ->> 'topic' = ''
  ) then
    raise exception 'better_supabase.broadcast_many() needs a topic and an event on every message'
      using errcode = '22023';
  end if;
  perform realtime.send(
    coalesce(m -> 'payload', '{}'::jsonb),
    m ->> 'event',
    m ->> 'topic',
    coalesce((m ->> 'private')::boolean, true)
  )
  from jsonb_array_elements(messages) as m;
  get diagnostics sent = row_count;
  return sent;
end;
$function$;

REVOKE ALL ON FUNCTION "better_supabase"."broadcast_many"(jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."broadcast_many"(jsonb) TO "service_role";
