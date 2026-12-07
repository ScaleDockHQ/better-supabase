-- A session id that is not a uuid is not a live support session. Comparing the
-- id as text keeps actor_may_write from raising on a malformed claim.

create or replace function better_supabase.support_session_live()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when auth.jwt() -> 'act' is null then true
    when coalesce(auth.jwt() -> 'act' ->> 'kind', '') <> 'support' then true
    else coalesce((
      select s."ended_at" is null and s."expires_at" > now()
      from "better_supabase"."support_sessions" s
      where s."id"::text = nullif(auth.jwt() -> 'act' ->> 'session_id', '')
    ), false)
  end
$$;

revoke execute on function better_supabase.support_session_live() from public;
grant execute on function better_supabase.support_session_live() to anon, authenticated, service_role;
