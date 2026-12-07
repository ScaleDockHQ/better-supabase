-- Creating this function must not require the sessions table. The table is
-- created by a later schema file, and a SQL function is rejected until it
-- exists. plpgsql checks the lookup when the function runs.

create or replace function better_supabase.support_session_live()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
  begin
  if auth.jwt() -> 'act' is null then
    return true;
  end if;
  if coalesce(auth.jwt() -> 'act' ->> 'kind', '') <> 'support' then
    return true;
  end if;
  return coalesce((
    select s."ended_at" is null and s."expires_at" > now()
    from "better_supabase"."support_sessions" s
    where s."id"::text = nullif(auth.jwt() -> 'act' ->> 'session_id', '')
  ), false);
end
$$;
revoke execute on function better_supabase.support_session_live() from public;
grant execute on function better_supabase.support_session_live() to anon, authenticated, service_role;
