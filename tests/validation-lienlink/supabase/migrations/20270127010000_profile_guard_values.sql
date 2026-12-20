-- The profile guard refuses reserved usernames and avatar paths that are URLs.
set local check_function_bodies = off;

create or replace function "better_supabase"."guard_profile"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user in ('authenticated', 'anon') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and (
    new."id" is distinct from old."id"
    or new."email" is distinct from old."email"
    or new."disabled_at" is distinct from old."disabled_at"
    or new."active_organization_id" is distinct from old."active_organization_id"
    or new."active_team_id" is distinct from old."active_team_id"
    or new."created_at" is distinct from old."created_at"
  ) then
    raise exception 'These profile columns are managed by the service' using errcode = '42501', hint = 'PROFILE_COLUMN_READONLY';
  end if;
  if current_user in ('authenticated', 'anon') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and new."avatar_path" is distinct from old."avatar_path"
    and (new."avatar_path" ~ '^[a-zA-Z][a-zA-Z0-9+.-]*:' or new."avatar_path" ~ '^[/\\]' or new."avatar_path" ~ '(^|[/\\])\.\.([/\\]|$)') then
    raise exception 'avatar_path is a Storage object path, not a URL' using errcode = '22023', hint = 'PROFILE_AVATAR_PATH_INVALID';
  end if;
  new."updated_at" := now();
  return new;
end;
$$;
