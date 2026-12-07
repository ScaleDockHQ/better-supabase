create or replace function better_supabase.support_session_live()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select true
$$;
revoke execute on function better_supabase.support_session_live() from public;
grant execute on function better_supabase.support_session_live() to anon, authenticated, service_role;

create or replace function better_supabase.support_tenant_id()
returns text
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when auth.jwt() -> 'act' ->> 'kind' = 'support'
      and (select better_supabase.support_session_live())
    then nullif(auth.jwt() -> 'act' ->> 'tenant_id', '')
    else null
  end
$$;
revoke execute on function better_supabase.support_tenant_id() from public;
grant execute on function better_supabase.support_tenant_id() to anon, authenticated, service_role;

create or replace function better_supabase.support_session_kind()
returns text
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when auth.jwt() -> 'act' ->> 'kind' = 'support'
      and (select better_supabase.support_session_live())
    then nullif(auth.jwt() -> 'act' ->> 'session_kind', '')
    else null
  end
$$;
revoke execute on function better_supabase.support_session_kind() from public;
grant execute on function better_supabase.support_session_kind() to anon, authenticated, service_role;

-- True when a support token must not use platform roles: the session has
-- ended, or it is scoped to one tenant.
create or replace function better_supabase.support_platform_suppressed()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select auth.jwt() -> 'act' ->> 'kind' = 'support'
    and (
      not (select better_supabase.support_session_live())
      or nullif(auth.jwt() -> 'act' ->> 'tenant_id', '') is not null
    )
$$;
revoke execute on function better_supabase.support_platform_suppressed() from public;
grant execute on function better_supabase.support_platform_suppressed() to anon, authenticated, service_role;

create or replace function better_supabase.support_kind_allows_permission(permission text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select true
$$;
revoke execute on function better_supabase.support_kind_allows_permission(text) from public;
grant execute on function better_supabase.support_kind_allows_permission(text) to anon, authenticated, service_role;

create or replace function better_supabase.actor_may_write()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when auth.jwt() is null then true
    when auth.jwt() -> 'act' ->> 'kind' = 'support'
      then (select better_supabase.support_session_live())
        and coalesce(auth.jwt() -> 'act' -> 'read_only' = 'false'::jsonb, false)
    when auth.jwt() -> 'act' ->> 'kind' = 'agent'
      then coalesce(auth.jwt() -> 'act' -> 'read_only', 'false'::jsonb) = 'false'::jsonb
    when auth.jwt() -> 'act' ->> 'kind' is not null then false
    when auth.jwt() -> 'act' ->> 'session_id' is not null
      and auth.jwt() -> 'act' ->> 'kind' is null then false
    else true
  end
$$;
revoke execute on function better_supabase.actor_may_write() from public;
grant execute on function better_supabase.actor_may_write() to anon, authenticated, service_role;
