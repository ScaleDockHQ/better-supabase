create or replace function better_supabase.can_reach(scope text, scope_id uuid, permission text)
returns boolean
language sql
stable
security definer
cost 1000
set search_path = ''
as $$
  select better_supabase.can(can_reach.scope, can_reach.scope_id, can_reach.permission)
$$;

revoke execute on function better_supabase.can_reach(text, uuid, text) from public;
grant execute on function better_supabase.can_reach(text, uuid, text) to anon, authenticated, service_role;
