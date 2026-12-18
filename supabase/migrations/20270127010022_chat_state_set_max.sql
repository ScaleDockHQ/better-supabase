CREATE OR REPLACE FUNCTION better_supabase.chat_state_set_max (
  prefix text,
  key    text,
  value  jsonb,
  ttl_ms bigint DEFAULT NULL::bigint
)
  RETURNS void
  LANGUAGE sql
  SET search_path TO ''
  AS $function$
  insert into "better_supabase"."chat_state_cache" as c ("key_prefix", "cache_key", "value", "expires_at")
  values (prefix, key, value, case when ttl_ms is null or ttl_ms <= 0 then null else clock_timestamp() + make_interval(secs => ttl_ms / 1000.0) end)
  on conflict ("key_prefix", "cache_key") do update
    set "value" = excluded."value", "expires_at" = excluded."expires_at", "updated_at" = clock_timestamp()
    where not (c."expires_at" is null or c."expires_at" > clock_timestamp())
      or jsonb_typeof(c."value" -> 'v') is distinct from 'number'
      or (c."value" ->> 'v')::numeric < (excluded."value" ->> 'v')::numeric;
$function$;

REVOKE ALL ON FUNCTION "better_supabase"."chat_state_set_max"(text, text, jsonb, bigint) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION "better_supabase"."chat_state_set_max"(text, text, jsonb, bigint) TO "service_role";
