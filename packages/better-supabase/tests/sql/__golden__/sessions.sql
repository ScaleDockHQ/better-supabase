-- ==== alone: schema supabase/schemas/900_better_supabase_026_sessions.sql
-- better-supabase module: sessions
-- @bsb-block sessions@1 managed
-- @bsb-hash sha256:01fa27a0822b1ae8e46f54dfcc0c020ebde81cf03497fc997dded1e5a91d3e7b
-- session_active() for restrictive policies: false once the caller's session was signed out or expired, or the user was banned or deleted, so revoked access tokens stop working before they expire. options.policies writes the policy on every table.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- An access token stays valid until it expires, even after its session is
-- signed out or its user is deleted. This checks the session behind it.
-- Tokens without a session_id claim (signed by the app) and support tokens
-- (with an act claim, whose session the support module ends) pass.
-- authenticated can't read auth.sessions, so the check runs as the owner.
-- The answer is kept for the rest of the transaction in bsb.session_active,
-- keyed on the session and user ids, so every statement of one request
-- (each nested statement of a SQL function, too) looks the session up once,
-- and a token for another session or user in the same transaction reads again.
create or replace function better_supabase.session_active()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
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
$$;

revoke execute on function better_supabase.session_active() from public, anon;
grant execute on function better_supabase.session_active() to authenticated;

-- session_active(), and the session signed in less than max_age ago, for
-- reauthentication limits such as NIST SP 800-63B (12 hours at AAL3, 24 hours
-- at AAL2). A refresh keeps the session's sign-in time, so only signing in
-- again resets it. Tokens without a session pass, as in session_active().
--   using ((select better_supabase.session_active(interval '12 hours')))
create or replace function better_supabase.session_active(max_age interval)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  session text := auth.jwt() ->> 'session_id';
begin
  if not better_supabase.session_active() then
    return false;
  end if;
  if auth.jwt() -> 'act' is not null or session is null or session_active.max_age is null then
    return true;
  end if;
  return exists (
    select 1 from auth.sessions s
    where s.id = session::uuid and s.created_at > now() - session_active.max_age
  );
end;
$$;

revoke execute on function better_supabase.session_active(interval) from public, anon;
grant execute on function better_supabase.session_active(interval) to authenticated;

-- Why session_active() is false: user_banned while the caller's user is banned,
-- else session_not_found. The bootstrap wrappers return it as end_reason.
create or replace function better_supabase.session_end_reason()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from auth.users u
    where u.id = auth.uid() and u.banned_until is not null and u.banned_until > now()
  ) then
    return 'user_banned';
  end if;
  return 'session_not_found';
end;
$$;

revoke execute on function better_supabase.session_end_reason() from public, anon;
grant execute on function better_supabase.session_end_reason() to authenticated;

-- The last sign-in of many users in one query, for admin lists. auth.users
-- isn't readable through the Data API, so only the service role calls this.
create or replace function better_supabase.last_sign_ins(p_users uuid[])
returns table (user_id uuid, last_sign_in_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select u.id, u.last_sign_in_at
  from auth.users u
  where u.id = any(p_users)
$$;

revoke execute on function better_supabase.last_sign_ins(uuid[]) from public, anon, authenticated;
grant execute on function better_supabase.last_sign_ins(uuid[]) to service_role;

-- Deletes every session and refresh token of a user and returns how many
-- sessions went. Only the service role calls this, over
-- SQL or the Data API.
create or replace function better_supabase.end_sessions(p_user uuid)
returns int
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  ended int;
begin
  with gone as (
    delete from auth.sessions s where s.user_id = end_sessions.p_user returning s.id
  )
  select count(*)::int into ended from gone;
  delete from auth.refresh_tokens t where t.user_id = end_sessions.p_user::text;
  return ended;
end;
$$;

revoke execute on function better_supabase.end_sessions(uuid) from public, anon, authenticated;
grant execute on function better_supabase.end_sessions(uuid) to service_role;

-- Ends one session, such as the one an OpenID Connect back-channel logout or
-- a CAEP session-revoked event names: its refresh tokens go with it, and
-- session_active() turns false for its access tokens.
-- Returns whether it existed. Only the service role calls this.
create or replace function better_supabase.end_session(p_session uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_user uuid;
begin
  delete from auth.sessions s where s.id = end_session.p_session returning s.user_id into v_user;
  if v_user is null then
    return false;
  end if;
  return true;
end;
$$;

revoke execute on function better_supabase.end_session(uuid) from public, anon, authenticated;
grant execute on function better_supabase.end_session(uuid) to service_role;

-- The caller's own unexpired sessions, most recently active first, with the
-- one behind the current token marked.
create or replace function better_supabase.list_my_sessions()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id,
    'createdAt', s.created_at,
    'lastActiveAt', coalesce(s.updated_at, s.created_at),
    'userAgent', s.user_agent,
    'ip', host(s.ip),
    'aal', s.aal,
    'current', s.id::text = auth.jwt() ->> 'session_id'
  ) order by coalesce(s.updated_at, s.created_at) desc), '[]'::jsonb)
  from auth.sessions s
  where s.user_id = (select auth.uid())
    and (s.not_after is null or s.not_after > now())
$$;

revoke execute on function better_supabase.list_my_sessions() from public, anon;
grant execute on function better_supabase.list_my_sessions() to authenticated;

-- Ends one of the caller's sessions: its refresh tokens go with it, and
-- session_active() turns false for its access tokens.
create or replace function better_supabase.end_my_session(session uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from auth.sessions s
  where s.id = end_my_session.session
    and s.user_id = (select auth.uid());
  return found;
end;
$$;

revoke execute on function better_supabase.end_my_session(uuid) from public, anon;
grant execute on function better_supabase.end_my_session(uuid) to authenticated;


-- The caller's security page in one call: the sessions from
-- list_my_sessions(), the count and the current session's id.
create or replace function better_supabase.sessions_overview()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'count', jsonb_array_length(s.payload),
    'currentId', (select x ->> 'id' from jsonb_array_elements(s.payload) x where (x ->> 'current')::boolean limit 1),
    'sessions', s.payload)
  from (select better_supabase.list_my_sessions() as payload) s
$$;

revoke execute on function better_supabase.sessions_overview() from public, anon;
grant execute on function better_supabase.sessions_overview() to authenticated;

-- Restrictive, so it applies on top of the table's other policies. Wrapped in
-- a select, it runs one indexed lookup per table in a statement:
-- create policy session_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.session_active()))
--   with check ((select better_supabase.session_active()));

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_026_sessions.sql
-- better-supabase module: sessions
-- @bsb-block-data sessions
-- @bsb-hash sha256:6afd74c5a23b192fe1cd9ad6d1b70ee22dcbde1306ce978089853db5fa05bc17
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sessions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_026_sessions.sql
-- better-supabase module: sessions
-- @bsb-block sessions@1 managed
-- @bsb-hash sha256:01fa27a0822b1ae8e46f54dfcc0c020ebde81cf03497fc997dded1e5a91d3e7b
-- session_active() for restrictive policies: false once the caller's session was signed out or expired, or the user was banned or deleted, so revoked access tokens stop working before they expire. options.policies writes the policy on every table.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- An access token stays valid until it expires, even after its session is
-- signed out or its user is deleted. This checks the session behind it.
-- Tokens without a session_id claim (signed by the app) and support tokens
-- (with an act claim, whose session the support module ends) pass.
-- authenticated can't read auth.sessions, so the check runs as the owner.
-- The answer is kept for the rest of the transaction in bsb.session_active,
-- keyed on the session and user ids, so every statement of one request
-- (each nested statement of a SQL function, too) looks the session up once,
-- and a token for another session or user in the same transaction reads again.
create or replace function better_supabase.session_active()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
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
$$;

revoke execute on function better_supabase.session_active() from public, anon;
grant execute on function better_supabase.session_active() to authenticated;

-- session_active(), and the session signed in less than max_age ago, for
-- reauthentication limits such as NIST SP 800-63B (12 hours at AAL3, 24 hours
-- at AAL2). A refresh keeps the session's sign-in time, so only signing in
-- again resets it. Tokens without a session pass, as in session_active().
--   using ((select better_supabase.session_active(interval '12 hours')))
create or replace function better_supabase.session_active(max_age interval)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  session text := auth.jwt() ->> 'session_id';
begin
  if not better_supabase.session_active() then
    return false;
  end if;
  if auth.jwt() -> 'act' is not null or session is null or session_active.max_age is null then
    return true;
  end if;
  return exists (
    select 1 from auth.sessions s
    where s.id = session::uuid and s.created_at > now() - session_active.max_age
  );
end;
$$;

revoke execute on function better_supabase.session_active(interval) from public, anon;
grant execute on function better_supabase.session_active(interval) to authenticated;

-- Why session_active() is false: user_banned while the caller's user is banned,
-- else session_not_found. The bootstrap wrappers return it as end_reason.
create or replace function better_supabase.session_end_reason()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from auth.users u
    where u.id = auth.uid() and u.banned_until is not null and u.banned_until > now()
  ) then
    return 'user_banned';
  end if;
  return 'session_not_found';
end;
$$;

revoke execute on function better_supabase.session_end_reason() from public, anon;
grant execute on function better_supabase.session_end_reason() to authenticated;

-- The last sign-in of many users in one query, for admin lists. auth.users
-- isn't readable through the Data API, so only the service role calls this.
create or replace function better_supabase.last_sign_ins(p_users uuid[])
returns table (user_id uuid, last_sign_in_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select u.id, u.last_sign_in_at
  from auth.users u
  where u.id = any(p_users)
$$;

revoke execute on function better_supabase.last_sign_ins(uuid[]) from public, anon, authenticated;
grant execute on function better_supabase.last_sign_ins(uuid[]) to service_role;

-- Deletes every session and refresh token of a user and returns how many
-- sessions went. Only the service role calls this, over
-- SQL or the Data API.
create or replace function better_supabase.end_sessions(p_user uuid)
returns int
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  ended int;
begin
  with gone as (
    delete from auth.sessions s where s.user_id = end_sessions.p_user returning s.id
  )
  select count(*)::int into ended from gone;
  delete from auth.refresh_tokens t where t.user_id = end_sessions.p_user::text;
  return ended;
end;
$$;

revoke execute on function better_supabase.end_sessions(uuid) from public, anon, authenticated;
grant execute on function better_supabase.end_sessions(uuid) to service_role;

-- Ends one session, such as the one an OpenID Connect back-channel logout or
-- a CAEP session-revoked event names: its refresh tokens go with it, and
-- session_active() turns false for its access tokens.
-- Returns whether it existed. Only the service role calls this.
create or replace function better_supabase.end_session(p_session uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_user uuid;
begin
  delete from auth.sessions s where s.id = end_session.p_session returning s.user_id into v_user;
  if v_user is null then
    return false;
  end if;
  return true;
end;
$$;

revoke execute on function better_supabase.end_session(uuid) from public, anon, authenticated;
grant execute on function better_supabase.end_session(uuid) to service_role;

-- The caller's own unexpired sessions, most recently active first, with the
-- one behind the current token marked.
create or replace function better_supabase.list_my_sessions()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id,
    'createdAt', s.created_at,
    'lastActiveAt', coalesce(s.updated_at, s.created_at),
    'userAgent', s.user_agent,
    'ip', host(s.ip),
    'aal', s.aal,
    'current', s.id::text = auth.jwt() ->> 'session_id'
  ) order by coalesce(s.updated_at, s.created_at) desc), '[]'::jsonb)
  from auth.sessions s
  where s.user_id = (select auth.uid())
    and (s.not_after is null or s.not_after > now())
$$;

revoke execute on function better_supabase.list_my_sessions() from public, anon;
grant execute on function better_supabase.list_my_sessions() to authenticated;

-- Ends one of the caller's sessions: its refresh tokens go with it, and
-- session_active() turns false for its access tokens.
create or replace function better_supabase.end_my_session(session uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from auth.sessions s
  where s.id = end_my_session.session
    and s.user_id = (select auth.uid());
  return found;
end;
$$;

revoke execute on function better_supabase.end_my_session(uuid) from public, anon;
grant execute on function better_supabase.end_my_session(uuid) to authenticated;


-- The caller's security page in one call: the sessions from
-- list_my_sessions(), the count and the current session's id.
create or replace function better_supabase.sessions_overview()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'count', jsonb_array_length(s.payload),
    'currentId', (select x ->> 'id' from jsonb_array_elements(s.payload) x where (x ->> 'current')::boolean limit 1),
    'sessions', s.payload)
  from (select better_supabase.list_my_sessions() as payload) s
$$;

revoke execute on function better_supabase.sessions_overview() from public, anon;
grant execute on function better_supabase.sessions_overview() to authenticated;

-- Restrictive, so it applies on top of the table's other policies. Wrapped in
-- a select, it runs one indexed lookup per table in a statement:
-- create policy session_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.session_active()))
--   with check ((select better_supabase.session_active()));

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_026_sessions.sql
-- better-supabase module: sessions
-- @bsb-block-data sessions
-- @bsb-hash sha256:6afd74c5a23b192fe1cd9ad6d1b70ee22dcbde1306ce978089853db5fa05bc17
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sessions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_026_sessions.sql
-- better-supabase module: sessions
-- @bsb-block sessions@1 managed
-- @bsb-hash sha256:d03b21df8542ad0df108484d8aeea23ec5cf9958deaefb96ee242e9ef8e23c2b
-- session_active() for restrictive policies: false once the caller's session was signed out or expired, or the user was banned or deleted, so revoked access tokens stop working before they expire. options.policies writes the policy on every table.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;

-- An access token stays valid until it expires, even after its session is
-- signed out or its user is deleted. This checks the session behind it.
-- Tokens without a session_id claim (signed by the app) and support tokens
-- (with an act claim, whose session the support module ends) pass.
-- authenticated can't read auth.sessions, so the check runs as the owner.
-- The answer is kept for the rest of the transaction in bsb.session_active,
-- keyed on the session and user ids, so every statement of one request
-- (each nested statement of a SQL function, too) looks the session up once,
-- and a token for another session or user in the same transaction reads again.
create or replace function better_supabase.session_active()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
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
$$;

revoke execute on function better_supabase.session_active() from public, anon;
grant execute on function better_supabase.session_active() to authenticated;

-- session_active(), and the session signed in less than max_age ago, for
-- reauthentication limits such as NIST SP 800-63B (12 hours at AAL3, 24 hours
-- at AAL2). A refresh keeps the session's sign-in time, so only signing in
-- again resets it. Tokens without a session pass, as in session_active().
--   using ((select better_supabase.session_active(interval '12 hours')))
create or replace function better_supabase.session_active(max_age interval)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  session text := auth.jwt() ->> 'session_id';
begin
  if not better_supabase.session_active() then
    return false;
  end if;
  if auth.jwt() -> 'act' is not null or session is null or session_active.max_age is null then
    return true;
  end if;
  return exists (
    select 1 from auth.sessions s
    where s.id = session::uuid and s.created_at > now() - session_active.max_age
  );
end;
$$;

revoke execute on function better_supabase.session_active(interval) from public, anon;
grant execute on function better_supabase.session_active(interval) to authenticated;

-- Why session_active() is false: user_banned while the caller's user is banned,
-- else session_not_found. The bootstrap wrappers return it as end_reason.
create or replace function better_supabase.session_end_reason()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from auth.users u
    where u.id = auth.uid() and u.banned_until is not null and u.banned_until > now()
  ) then
    return 'user_banned';
  end if;
  return 'session_not_found';
end;
$$;

revoke execute on function better_supabase.session_end_reason() from public, anon;
grant execute on function better_supabase.session_end_reason() to authenticated;

-- The last sign-in of many users in one query, for admin lists. auth.users
-- isn't readable through the Data API, so only the service role calls this.
create or replace function better_supabase.last_sign_ins(p_users uuid[])
returns table (user_id uuid, last_sign_in_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select u.id, u.last_sign_in_at
  from auth.users u
  where u.id = any(p_users)
$$;

revoke execute on function better_supabase.last_sign_ins(uuid[]) from public, anon, authenticated;
grant execute on function better_supabase.last_sign_ins(uuid[]) to service_role;

-- Deletes every session and refresh token of a user and returns how many
-- sessions went. Only the service role calls this, over
-- SQL or the Data API.
create or replace function better_supabase.end_sessions(p_user uuid)
returns int
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  ended int;
begin
  with gone as (
    delete from auth.sessions s where s.user_id = end_sessions.p_user returning s.id
  )
  select count(*)::int into ended from gone;
  delete from auth.refresh_tokens t where t.user_id = end_sessions.p_user::text;
  return ended;
end;
$$;

revoke execute on function better_supabase.end_sessions(uuid) from public, anon, authenticated;
grant execute on function better_supabase.end_sessions(uuid) to service_role;

-- Ends one session, such as the one an OpenID Connect back-channel logout or
-- a CAEP session-revoked event names: its refresh tokens go with it, and
-- session_active() turns false for its access tokens.
-- Returns whether it existed. Only the service role calls this.
create or replace function better_supabase.end_session(p_session uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_user uuid;
begin
  delete from auth.sessions s where s.id = end_session.p_session returning s.user_id into v_user;
  if v_user is null then
    return false;
  end if;
  return true;
end;
$$;

revoke execute on function better_supabase.end_session(uuid) from public, anon, authenticated;
grant execute on function better_supabase.end_session(uuid) to service_role;

-- The caller's own unexpired sessions, most recently active first, with the
-- one behind the current token marked.
create or replace function better_supabase.list_my_sessions()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id,
    'createdAt', s.created_at,
    'lastActiveAt', coalesce(s.updated_at, s.created_at),
    'userAgent', s.user_agent,
    'ip', host(s.ip),
    'aal', s.aal,
    'current', s.id::text = auth.jwt() ->> 'session_id'
  ) order by coalesce(s.updated_at, s.created_at) desc), '[]'::jsonb)
  from auth.sessions s
  where s.user_id = (select auth.uid())
    and (s.not_after is null or s.not_after > now())
$$;

revoke execute on function better_supabase.list_my_sessions() from public, anon;
grant execute on function better_supabase.list_my_sessions() to authenticated;

-- Ends one of the caller's sessions: its refresh tokens go with it, and
-- session_active() turns false for its access tokens.
create or replace function better_supabase.end_my_session(session uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from auth.sessions s
  where s.id = end_my_session.session
    and s.user_id = (select auth.uid());
  return found;
end;
$$;

revoke execute on function better_supabase.end_my_session(uuid) from public, anon;
grant execute on function better_supabase.end_my_session(uuid) to authenticated;


-- The caller's security page in one call: the sessions from
-- list_my_sessions(), the count and the current session's id.
create or replace function better_supabase.sessions_overview()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'count', jsonb_array_length(s.payload),
    'currentId', (select x ->> 'id' from jsonb_array_elements(s.payload) x where (x ->> 'current')::boolean limit 1),
    'sessions', s.payload)
  from (select better_supabase.list_my_sessions() as payload) s
$$;

revoke execute on function better_supabase.sessions_overview() from public, anon;
grant execute on function better_supabase.sessions_overview() to authenticated;

-- Restrictive, so it applies on top of the table's other policies. Wrapped in
-- a select, it runs one indexed lookup per table in a statement:
-- create policy session_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.session_active()))
--   with check ((select better_supabase.session_active()));

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_026_sessions.sql
-- better-supabase module: sessions
-- @bsb-block-data sessions
-- @bsb-hash sha256:6afd74c5a23b192fe1cd9ad6d1b70ee22dcbde1306ce978089853db5fa05bc17
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sessions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_026_sessions.sql
-- better-supabase module: sessions
-- @bsb-block sessions@1 managed
-- @bsb-hash sha256:17d8699d15b8940c93453a9a1071a2c84ccea543cc9c8e29bb84cb7db5d524cf
-- session_active() for restrictive policies: false once the caller's session was signed out or expired, or the user was banned or deleted, so revoked access tokens stop working before they expire. options.policies writes the policy on every table.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- An access token stays valid until it expires, even after its session is
-- signed out or its user is deleted. This checks the session behind it.
-- Tokens without a session_id claim (signed by the app) and support tokens
-- (with an act claim, whose session the support module ends) pass.
-- authenticated can't read auth.sessions, so the check runs as the owner.
-- The answer is kept for the rest of the transaction in bsb.session_active,
-- keyed on the session and user ids, so every statement of one request
-- (each nested statement of a SQL function, too) looks the session up once,
-- and a token for another session or user in the same transaction reads again.
create or replace function better_supabase.session_active()
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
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
$$;

revoke execute on function better_supabase.session_active() from public, anon;
grant execute on function better_supabase.session_active() to authenticated;

-- session_active(), and the session signed in less than max_age ago, for
-- reauthentication limits such as NIST SP 800-63B (12 hours at AAL3, 24 hours
-- at AAL2). A refresh keeps the session's sign-in time, so only signing in
-- again resets it. Tokens without a session pass, as in session_active().
--   using ((select better_supabase.session_active(interval '12 hours')))
create or replace function better_supabase.session_active(max_age interval)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  session text := auth.jwt() ->> 'session_id';
begin
  if not better_supabase.session_active() then
    return false;
  end if;
  if auth.jwt() -> 'act' is not null or session is null or session_active.max_age is null then
    return true;
  end if;
  return exists (
    select 1 from auth.sessions s
    where s.id = session::uuid and s.created_at > now() - session_active.max_age
  );
end;
$$;

revoke execute on function better_supabase.session_active(interval) from public, anon;
grant execute on function better_supabase.session_active(interval) to authenticated;

-- Why session_active() is false: user_banned while the caller's user is banned,
-- else session_not_found. The bootstrap wrappers return it as end_reason.
create or replace function better_supabase.session_end_reason()
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (
    select 1 from auth.users u
    where u.id = auth.uid() and u.banned_until is not null and u.banned_until > now()
  ) then
    return 'user_banned';
  end if;
  return 'session_not_found';
end;
$$;

revoke execute on function better_supabase.session_end_reason() from public, anon;
grant execute on function better_supabase.session_end_reason() to authenticated;

-- The last sign-in of many users in one query, for admin lists. auth.users
-- isn't readable through the Data API, so only the service role calls this.
create or replace function better_supabase.last_sign_ins(p_users uuid[])
returns table (user_id uuid, last_sign_in_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select u.id, u.last_sign_in_at
  from auth.users u
  where u.id = any(p_users)
$$;

revoke execute on function better_supabase.last_sign_ins(uuid[]) from public, anon, authenticated;
grant execute on function better_supabase.last_sign_ins(uuid[]) to service_role;

-- Deletes every session and refresh token of a user and returns how many
-- sessions went. Only the service role calls this, over
-- SQL or the Data API.
create or replace function better_supabase.end_sessions(p_user uuid)
returns int
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  ended int;
begin
  with gone as (
    delete from auth.sessions s where s.user_id = end_sessions.p_user returning s.id
  )
  select count(*)::int into ended from gone;
  delete from auth.refresh_tokens t where t.user_id = end_sessions.p_user::text;
  return ended;
end;
$$;

revoke execute on function better_supabase.end_sessions(uuid) from public, anon, authenticated;
grant execute on function better_supabase.end_sessions(uuid) to service_role;

-- Ends one session, such as the one an OpenID Connect back-channel logout or
-- a CAEP session-revoked event names: its refresh tokens go with it, and
-- session_active() turns false for its access tokens.
-- Returns whether it existed. Only the service role calls this.
create or replace function better_supabase.end_session(p_session uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_user uuid;
begin
  delete from auth.sessions s where s.id = end_session.p_session returning s.user_id into v_user;
  if v_user is null then
    return false;
  end if;
  return true;
end;
$$;

revoke execute on function better_supabase.end_session(uuid) from public, anon, authenticated;
grant execute on function better_supabase.end_session(uuid) to service_role;

-- The caller's own unexpired sessions, most recently active first, with the
-- one behind the current token marked.
create or replace function better_supabase.list_my_sessions()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', s.id,
    'createdAt', s.created_at,
    'lastActiveAt', coalesce(s.updated_at, s.created_at),
    'userAgent', s.user_agent,
    'ip', host(s.ip),
    'aal', s.aal,
    'current', s.id::text = auth.jwt() ->> 'session_id'
  ) order by coalesce(s.updated_at, s.created_at) desc), '[]'::jsonb)
  from auth.sessions s
  where s.user_id = (select auth.uid())
    and (s.not_after is null or s.not_after > now())
$$;

revoke execute on function better_supabase.list_my_sessions() from public, anon;
grant execute on function better_supabase.list_my_sessions() to authenticated;

-- Ends one of the caller's sessions: its refresh tokens go with it, and
-- session_active() turns false for its access tokens.
create or replace function better_supabase.end_my_session(session uuid)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from auth.sessions s
  where s.id = end_my_session.session
    and s.user_id = (select auth.uid());
  return found;
end;
$$;

revoke execute on function better_supabase.end_my_session(uuid) from public, anon;
grant execute on function better_supabase.end_my_session(uuid) to authenticated;


-- The caller's security page in one call: the sessions from
-- list_my_sessions(), the count and the current session's id.
create or replace function better_supabase.sessions_overview()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'count', jsonb_array_length(s.payload),
    'currentId', (select x ->> 'id' from jsonb_array_elements(s.payload) x where (x ->> 'current')::boolean limit 1),
    'sessions', s.payload)
  from (select better_supabase.list_my_sessions() as payload) s
$$;

revoke execute on function better_supabase.sessions_overview() from public, anon;
grant execute on function better_supabase.sessions_overview() to authenticated;

-- Restrictive, so it applies on top of the table's other policies. Wrapped in
-- a select, it runs one indexed lookup per table in a statement:
-- create policy session_required on public.invoices as restrictive
--   for all to authenticated
--   using ((select better_supabase.session_active()))
--   with check ((select better_supabase.session_active()));

-- blocks.sessions.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."last_sign_ins"(p_users uuid[])
returns table (user_id uuid, last_sign_in_at timestamptz)
language sql
stable
security invoker
set search_path = ''
as $$ select * from "better_supabase"."last_sign_ins"($1) $$;
revoke execute on function "api"."last_sign_ins"(uuid[]) from public, anon, authenticated;
grant execute on function "api"."last_sign_ins"(uuid[]) to service_role;

create or replace function "api"."end_sessions"(p_user uuid)
returns int
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."end_sessions"($1) $$;
revoke execute on function "api"."end_sessions"(uuid) from public, anon, authenticated;
grant execute on function "api"."end_sessions"(uuid) to service_role;

create or replace function "api"."end_session"(p_session uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."end_session"($1) $$;
revoke execute on function "api"."end_session"(uuid) from public, anon, authenticated;
grant execute on function "api"."end_session"(uuid) to service_role;

create or replace function "api"."list_my_sessions"()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_my_sessions"() $$;
revoke execute on function "api"."list_my_sessions"() from public, anon, service_role;
grant execute on function "api"."list_my_sessions"() to authenticated;

create or replace function "api"."end_my_session"(session uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."end_my_session"($1) $$;
revoke execute on function "api"."end_my_session"(uuid) from public, anon, service_role;
grant execute on function "api"."end_my_session"(uuid) to authenticated;

create or replace function "api"."sessions_overview"()
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."sessions_overview"() $$;
revoke execute on function "api"."sessions_overview"() from public, anon, service_role;
grant execute on function "api"."sessions_overview"() to authenticated;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_026_sessions.sql
-- better-supabase module: sessions
-- @bsb-block-data sessions
-- @bsb-hash sha256:6afd74c5a23b192fe1cd9ad6d1b70ee22dcbde1306ce978089853db5fa05bc17
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('sessions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
