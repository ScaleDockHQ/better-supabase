SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.support_session_live()
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  declare
  claimed text := auth.jwt() -> 'act' ->> 'session_id';
begin
  if auth.jwt() -> 'act' is null then
    return true;
  end if;
  if coalesce(auth.jwt() -> 'act' ->> 'kind', '') <> 'support' then
    return true;
  end if;
  if claimed is null or not pg_input_is_valid(claimed, 'uuid') then
    return false;
  end if;
  return coalesce((
    select s."ended_at" is null and s."expires_at" > now()
    from "better_supabase"."support_sessions" s
    where s."id" = claimed::uuid
  ), false);
end
$function$;
