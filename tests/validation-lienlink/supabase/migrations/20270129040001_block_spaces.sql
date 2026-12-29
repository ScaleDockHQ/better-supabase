-- Each block declares its tables and permission keys in a function of its own,
-- and operation_permission reads them (ADR 1464).
set local check_function_bodies = off;

create or replace function better_supabase."block_manifest_permissions"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"permissions","level":2,"operations":{"listRoles":"members.read","setOverride":"roles.manage","explain":"members.read"}}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_permissions"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_permissions"() to service_role;

create or replace function better_supabase."block_manifest_organizations"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"organizations","level":3,"operations":{"update":"organization.update","delete":"organization.delete","listMembers":"members.read","removeMember":"members.remove","suspendMember":"members.remove","updateRole":"members.update_role","transferOwnership":"organization.transfer_ownership"}}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_organizations"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_organizations"() to service_role;

create or replace function better_supabase."block_manifest_attachments"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"attachments","level":3,"operations":{"read":"attachments.read","upload":"attachments.upload","manage":"attachments.manage"}}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_attachments"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_attachments"() to service_role;

create or replace function better_supabase."block_manifest_teams"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"teams","level":3,"operations":{"manage":"teams.manage","read":"teams.read"}}'::jsonb
$$;

revoke execute on function better_supabase."block_manifest_teams"() from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_teams"() to service_role;

create or replace function better_supabase.operation_permission (
  op text
)
  returns text
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_name text;
  v_key text;
begin
  v_name := 'block_manifest_' || replace(split_part(op, '.', 1), '-', '_');
  if not exists (
    select 1 from pg_catalog.pg_proc p
    where p.pronamespace = 'better_supabase'::regnamespace and p.proname = v_name and p.pronargs = 0
      and p.proowner = (select o.proowner from pg_catalog.pg_proc o where o.oid = to_regprocedure('better_supabase.operation_permission(text)'))
  ) then
    return null;
  end if;
  execute pg_catalog.format('select better_supabase.%I() -> ''operations'' ->> $1', v_name)
    into v_key using substr(op, strpos(op, '.') + 1);
  return v_key;
end;
$$;

revoke execute on function better_supabase.operation_permission(text) from public;

grant execute
  on function better_supabase.operation_permission(text)
  to anon, authenticated, service_role;
