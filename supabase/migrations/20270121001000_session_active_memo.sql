SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.session_active ()
  RETURNS boolean
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  claims jsonb := auth.jwt();
  session text := claims ->> 'session_id';
  memo_key text;
  memo text;
  active boolean;
begin
  if claims -> 'act' is not null or session is null then
    return true;
  end if;
  if session !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    return false;
  end if;
  memo_key := session || ':' || coalesce(claims ->> 'sub', '');
  memo := current_setting('bsb.session_active', true);
  if memo = memo_key || ':t' then
    return true;
  end if;
  if memo = memo_key || ':f' then
    return false;
  end if;
  active := exists (
    select 1
    from auth.sessions s
    join auth.users u on u.id = s.user_id
    where s.id = session::uuid
      and s.user_id = (claims ->> 'sub')::uuid
      and (s.not_after is null or s.not_after > now())
      and (u.banned_until is null or u.banned_until <= now())
      and u.deleted_at is null
  );
  perform set_config(
    'bsb.session_active',
    memo_key || case when active then ':t' else ':f' end,
    true
  );
  return active;
end;
$function$;
