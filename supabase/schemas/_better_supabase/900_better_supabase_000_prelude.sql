-- better-supabase module: prelude
-- @bsb-block prelude@1 managed
-- @bsb-hash sha256:51a9a5ae4df209b6a1f8c3eb65f580b540925bc0f941fc409f00b5547a6d5f94
-- The schema, the blocks table and the helper functions every block calls, each defined once.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists better_supabase;

grant usage on schema better_supabase to anon, authenticated, service_role;

create table better_supabase.blocks (
  name         text        primary key,
  block        text,
  version      integer     not null,
  mode         text        not null,
  installed_at timestamptz not null default now(),
  updated_at   timestamptz not null default now()
);

alter table better_supabase.blocks
  enable row level security;

revoke all on better_supabase.blocks from public, anon, authenticated;

grant select on better_supabase.blocks to service_role;

create table better_supabase.declared_defaults (
  kind     text    not null,
  subject  text    not null,
  key      text    not null,
  position integer not null default 0,
  value    jsonb   not null,
  primary key (kind, subject, key)
);

alter table better_supabase.declared_defaults
  enable row level security;

revoke all on better_supabase.declared_defaults from public, anon, authenticated;

grant select on better_supabase.declared_defaults to service_role;

-- The declared rows of one kind and subject, ordered by position and then key,
-- as a jsonb list; null when the app declared none.
create or replace function better_supabase.declared_defaults_of (
  kind    text,
  subject text
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_agg(d.value order by d.position, d.key)
  from better_supabase.declared_defaults d
  where d.kind = declared_defaults_of.kind and d.subject = declared_defaults_of.subject
$$;

revoke execute on function better_supabase.declared_defaults_of(text, text) from public;

grant execute
  on function better_supabase.declared_defaults_of(text, text)
  to authenticated, service_role;

-- The user a service caller acts for, from the x-bsb-actor header. Null for
-- every other caller, so the header cannot be spoofed with a user's token.
-- Only service_role may call it; the security definer functions and triggers
-- that record an actor call it as their owner.
create or replace function better_supabase.acting_member()
  returns uuid
  language plpgsql
  stable
  set search_path = ''
  as $$
declare
  header text;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    return null;
  end if;
  header := nullif(current_setting('request.headers', true), '')::jsonb ->> 'x-bsb-actor';
  return case when header ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then header::uuid end;
exception when others then
  return null;
end;
$$;

revoke execute on function better_supabase.acting_member() from public, anon, authenticated;

grant execute on function better_supabase.acting_member() to service_role;

create or replace function better_supabase.support_session_live()
  returns boolean
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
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
$$;

revoke execute on function better_supabase.support_session_live() from public;

grant execute
  on function better_supabase.support_session_live()
  to anon, authenticated, service_role;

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

grant execute
  on function better_supabase.support_session_kind()
  to anon, authenticated, service_role;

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

grant execute
  on function better_supabase.support_platform_suppressed()
  to anon, authenticated, service_role;

create or replace function better_supabase.support_kind_allows_permission (
  permission text
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select true
$$;

revoke execute on function better_supabase.support_kind_allows_permission(text) from public;

grant execute
  on function better_supabase.support_kind_allows_permission(text)
  to anon, authenticated, service_role;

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
      then coalesce(auth.jwt() -> 'act' -> 'read_only' = 'false'::jsonb, false)
    when auth.jwt() -> 'act' ->> 'kind' is not null then false
    when auth.jwt() -> 'act' ->> 'session_id' is not null
      and auth.jwt() -> 'act' ->> 'kind' is null then false
    else true
  end
$$;

revoke execute on function better_supabase.actor_may_write() from public;

grant execute on function better_supabase.actor_may_write() to anon, authenticated, service_role;

create or replace function better_supabase.raise_actor_readonly()
  returns void
  language plpgsql
  volatile
  set search_path = ''
  as $$
begin
  raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
end;
$$;

revoke execute on function better_supabase.raise_actor_readonly() from public;

grant execute
  on function better_supabase.raise_actor_readonly()
  to anon, authenticated, service_role;

create or replace function better_supabase.caller_is_principal()
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(auth.jwt() -> 'act', 'null'::jsonb) = 'null'::jsonb
    and nullif(auth.jwt() ->> 'client_id', '') is null
$$;

revoke execute on function better_supabase.caller_is_principal() from public;

grant execute on function better_supabase.caller_is_principal() to anon, authenticated, service_role;

create or replace function better_supabase.as_column_type (
  value  text,
  target anyelement
)
  returns anyelement
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
begin
  return value;
end;
$$;

revoke execute on function better_supabase.as_column_type(text, anyelement) from public;

grant execute
  on function better_supabase.as_column_type(text, anyelement)
  to anon, authenticated, service_role;

create or replace function better_supabase.try_column_type (
  value  text,
  target anyelement
)
  returns anyelement
  language plpgsql
  stable
  security invoker
  set search_path = ''
  as $$
declare
  result alias for $0;
begin
  result := value;
  return result;
exception when data_exception or check_violation then
  return null;
end;
$$;

revoke execute on function better_supabase.try_column_type(text, anyelement) from public;

grant execute
  on function better_supabase.try_column_type(text, anyelement)
  to anon, authenticated, service_role;

create or replace function better_supabase.value_unsupported (
  label text
)
  returns text
  language plpgsql
  volatile
  security invoker
  set search_path = ''
  as $$
begin
  raise exception 'the app does not support the value %', label
    using errcode = '22023', hint = 'VALUE_UNSUPPORTED';
end;
$$;

revoke execute on function better_supabase.value_unsupported(text) from public;

grant execute
  on function better_supabase.value_unsupported(text)
  to anon, authenticated, service_role;

create or replace function better_supabase.column_default (
  relation text,
  name     text,
  target   anyelement
)
  returns anyelement
  language plpgsql
  volatile
  security invoker
  set search_path = ''
  as $$
declare
  result alias for $0;
  v_default text;
begin
  select pg_catalog.pg_get_expr(d.adbin, d.adrelid) into v_default
  from pg_catalog.pg_attribute a
  join pg_catalog.pg_attrdef d on d.adrelid = a.attrelid and d.adnum = a.attnum
  where a.attrelid = pg_catalog.to_regclass(column_default.relation) and a.attname = column_default.name and not a.attisdropped;
  if v_default is not null then
    execute 'select ' || v_default into result;
  end if;
  return result;
end;
$$;

revoke execute
  on function better_supabase.column_default(text, text, anyelement)
  from public, anon, authenticated, service_role;

create or replace function better_supabase.import_run()
  returns uuid
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select case
    when nullif(current_setting('better_supabase.import_run', true), '') is not null and coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    then nullif(current_setting('better_supabase.import_run', true), '')::uuid
  end;
$$;

revoke execute on function better_supabase.import_run() from public;

grant execute on function better_supabase.import_run() to anon, authenticated, service_role;

-- True while the transaction runs in import mode, for an app trigger or
-- function that skips a side effect during an import: `if not
-- better_supabase.importing() then ... end if;`. Only the service role can
-- begin an import session, so a user session always gets false.
create or replace function better_supabase.importing()
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select better_supabase.import_run() is not null;
$$;

revoke execute on function better_supabase.importing() from public;

grant execute on function better_supabase.importing() to anon, authenticated, service_role;

-- Moves every installed module's rows from record drop to record keep of the
-- subject table subject_table (schema.table): comments, attachments, tags and
-- the rest. Each module marks its handler with a comment, so this finds them
-- without naming them.
create or replace function better_supabase.merge_subject_refs (
  subject_table text,
  keep          text,
  drop          text
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_fn regproc;
begin
  for v_fn in
    select p.oid::regproc
    from pg_catalog.pg_proc p
    join pg_catalog.pg_description d on d.objoid = p.oid and d.classoid = 'pg_catalog.pg_proc'::regclass and d.objsubid = 0
    where d.description = 'better-supabase:subject-merge'
      -- Only the owner's functions, so a marked function in a schema another
      -- role can write to never runs with this function's rights.
      and p.proowner = (select r.oid from pg_catalog.pg_roles r where r.rolname = current_user)
    order by p.oid::regproc::text
  loop
    execute format('select %s($1, $2, $3)', v_fn) using subject_table, keep, drop;
  end loop;
end;
$$;

revoke execute
  on function better_supabase.merge_subject_refs(text, text, text)
  from public, anon, authenticated;

create or replace function better_supabase.memo_get (
  key text
)
  returns text
  language sql
  volatile
  set search_path = ''
  as $$
  select nullif(pg_catalog.current_setting('better_supabase.memo.' || key, true), '')
$$;

create or replace function better_supabase.memo_set (
  key   text,
  value text
)
  returns text
  language sql
  volatile
  set search_path = ''
  as $$
  select pg_catalog.set_config('better_supabase.memo.' || key, value, true)
$$;

create or replace function better_supabase.memo_slot_get (
  key text
)
  returns text
  language sql
  volatile
  set search_path = ''
  as $$
  select case when pg_catalog.split_part(v.slot, pg_catalog.chr(31), 1) = key
    then nullif(pg_catalog.substr(v.slot, pg_catalog.length(key) + 2), '') end
  from (select pg_catalog.current_setting('better_supabase.memo.s' || (pg_catalog.hashtext(key) & 255)::text, true) as slot) v
$$;

create or replace function better_supabase.memo_slot_set (
  key   text,
  value text
)
  returns text
  language sql
  volatile
  set search_path = ''
  as $$
  select pg_catalog.set_config('better_supabase.memo.s' || (pg_catalog.hashtext(key) & 255)::text, key || pg_catalog.chr(31) || coalesce(value, ''), true)
$$;

create or replace function better_supabase.replace_equivalent_triggers (
  target          regclass,
  module_trigger  text,
  pattern         text,
  replace_trigger boolean
)
  returns void
  language plpgsql
  set search_path = ''
  as $$
declare
  found record;
begin
  for found in
    select t.tgname as name, p.proname as fn
    from pg_catalog.pg_trigger t
    join pg_catalog.pg_proc p on p.oid = t.tgfoid
    where t.tgrelid = replace_equivalent_triggers.target
      and not t.tgisinternal
      and t.tgname <> replace_equivalent_triggers.module_trigger
      and p.proname ~* replace_equivalent_triggers.pattern
  loop
    if replace_trigger then
      execute format('drop trigger %I on %s', found.name, target);
    else
      raise warning '% already has trigger % (%), which does what % does. Pass replace_trigger => true to drop it.',
        target, found.name, found.fn, module_trigger;
    end if;
  end loop;
end;
$$;

revoke execute
  on function better_supabase.replace_equivalent_triggers(regclass, text, text, boolean)
  from public, anon, authenticated;

create or replace function better_supabase.validate_iban (
  value text
)
  returns boolean
  language plpgsql
  immutable
  set search_path = ''
  as $$
declare
  compact text;
  moved text;
  rest integer := 0;
  i integer;
  piece text;
  j integer;
begin
  compact := upper(regexp_replace(coalesce(value, ''), '\s', '', 'g'));
  if compact !~ '^[A-Z]{2}[0-9]{2}[A-Z0-9]{11,30}$' then
    return false;
  end if;
  moved := substring(compact from 5) || substring(compact from 1 for 4);
  for i in 1 .. char_length(moved) loop
    piece := case
      when substring(moved from i for 1) between 'A' and 'Z'
        then (ascii(substring(moved from i for 1)) - 55)::text
      else substring(moved from i for 1)
    end;
    for j in 1 .. char_length(piece) loop
      rest := (rest * 10 + ascii(substring(piece from j for 1)) - 48) % 97;
    end loop;
  end loop;
  return rest = 1;
end;
$$;

revoke execute on function better_supabase.validate_iban(text) from public, anon;

grant execute on function better_supabase.validate_iban(text) to authenticated, service_role;

create or replace function better_supabase.normalize_phone (
  value  text,
  region text default null
)
  returns text
  language sql
  immutable
  set search_path = ''
  as $$
  select case
    when compact like '00%' then '+' || regexp_replace(substring(compact from 3), '\D', '', 'g')
    when compact like '+%' then '+' || regexp_replace(substring(compact from 2), '\D', '', 'g')
    when upper(region) = 'NL' and digits like '0%' then '+31' || substring(digits from 2)
    when upper(region) = 'DE' and digits like '0%' then '+49' || substring(digits from 2)
    when upper(region) = 'FR' and digits like '0%' then '+33' || substring(digits from 2)
    when upper(region) = 'GB' and digits like '0%' then '+44' || substring(digits from 2)
    when upper(region) = 'US' then '+1' || digits
    else digits
  end
  from (
    select regexp_replace(coalesce(value, ''), '[\s().-]', '', 'g') as compact
  ) raw,
  lateral (
    select case when compact like '00%' then substring(compact from 3) else compact end as body
  ) body,
  lateral (
    select regexp_replace(body, '\D', '', 'g') as digits
  ) digits
$$;

revoke execute on function better_supabase.normalize_phone(text, text) from public, anon;

grant execute on function better_supabase.normalize_phone(text, text) to authenticated, service_role;

create or replace function better_supabase.is_service_role()
  returns boolean
  language sql
  stable
  set search_path = ''
  as $$ select coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') $$;

revoke execute on function better_supabase.is_service_role() from public;

grant execute on function better_supabase.is_service_role() to anon, authenticated, service_role;

create or replace function better_supabase.row_visible (
  rel        regclass,
  key_column name,
  key_value  anyelement
)
  returns boolean
  language plpgsql
  stable
  set search_path = ''
  as $$
declare
  v_role name := coalesce(nullif(current_setting('role', true), 'none'), nullif((select auth.jwt()) ->> 'role', ''), session_user);
  v_using text;
  v_found boolean;
begin
  if not has_table_privilege(v_role, rel, 'select') then
    return false;
  end if;
  if coalesce((select r.rolbypassrls from pg_catalog.pg_roles r where r.rolname = v_role), false)
    or not (select c.relrowsecurity from pg_catalog.pg_class c where c.oid = rel) then
    v_using := 'true';
  else
    select '(' || coalesce(string_agg('(' || coalesce(pg_catalog.pg_get_expr(p.polqual, p.polrelid), 'true') || ')', ' or ') filter (where p.polpermissive), 'false') || ')'
        || coalesce(' and ' || string_agg('(' || coalesce(pg_catalog.pg_get_expr(p.polqual, p.polrelid), 'true') || ')', ' and ') filter (where not p.polpermissive), '')
      into v_using
    from pg_catalog.pg_policy p
    where p.polrelid = rel
      and p.polcmd in ('r', '*')
      and (0::oid = any (p.polroles) or exists (select 1 from unnest(p.polroles) o where pg_catalog.pg_has_role(v_role, o, 'usage')));
  end if;
  execute format('select exists (select 1 from %s where %I = $1 and (%s))', rel, key_column, v_using)
    into v_found using key_value;
  return coalesce(v_found, false);
exception when others then
  return false;
end;
$$;

revoke execute
  on function better_supabase.row_visible(regclass, name, anyelement)
  from public, anon, authenticated;

-- The pg_net requests better_supabase.http_post sent, so it deletes only its
-- own response rows.
create table better_supabase.http_requests (
  id      bigint      primary key,
  source  text        not null,
  sent_at timestamptz not null default now()
);

alter table better_supabase.http_requests
  enable row level security;

revoke all on better_supabase.http_requests from public, anon, authenticated;

grant select on better_supabase.http_requests to service_role;

-- Whether an address is reachable on the public internet, as isPublicAddress
-- in better-supabase/blocks/webhooks decides it.
create or replace function better_supabase.http_public_address (
  addr inet
)
  returns boolean
  language plpgsql
  immutable
  set search_path = ''
  as $$
declare
  v_bytes bytea;
begin
  if addr is null then
    return false;
  end if;
  if pg_catalog.family(addr) = 4 then
    return not (addr <<= any (array['0.0.0.0/8', '10.0.0.0/8', '100.64.0.0/10', '127.0.0.0/8', '169.254.0.0/16', '172.16.0.0/12', '192.0.0.0/24', '192.0.2.0/24', '192.168.0.0/16', '198.18.0.0/15', '198.51.100.0/24', '203.0.113.0/24', '224.0.0.0/4', '240.0.0.0/4']::inet[]));
  end if;
  v_bytes := pg_catalog.inet_send(pg_catalog.set_masklen(addr, 128));
  -- IPv4-mapped and NAT64 addresses carry an IPv4 address in their last 32
  -- bits, 6to4 in the 32 bits after 2002.
  if addr <<= '::ffff:0:0/96'::inet or addr <<= '64:ff9b::/96'::inet then
    return better_supabase.http_public_address((pg_catalog.get_byte(v_bytes, 16) || '.' || pg_catalog.get_byte(v_bytes, 17) || '.' || pg_catalog.get_byte(v_bytes, 18) || '.' || pg_catalog.get_byte(v_bytes, 19))::inet);
  end if;
  if addr <<= '2002::/16'::inet then
    return better_supabase.http_public_address((pg_catalog.get_byte(v_bytes, 6) || '.' || pg_catalog.get_byte(v_bytes, 7) || '.' || pg_catalog.get_byte(v_bytes, 8) || '.' || pg_catalog.get_byte(v_bytes, 9))::inet);
  end if;
  return not (addr <<= any (array['::/96', '64:ff9b:1::/48', '2001::/32', 'fc00::/7', 'fe80::/10', 'fec0::/10', 'ff00::/8', '2001:db8::/32', '100::/64']::inet[]));
end;
$$;

-- Why http_post refuses a URL, or null when it may send to it. The policy of
-- publicUrl({ resolve: false }): HTTPS, no credentials, no local host name, no
-- private address literal, unless the host is listed in the Vault secret
-- bsb_http_allow_hosts. A host whose last label is a number must be a
-- dotted decimal IPv4 address, because curl reads 127.1 or 0x7f.1 as one.
-- There is no DNS lookup and pg_net follows redirects, so a public name that
-- resolves or redirects to a private address still passes.
create or replace function better_supabase.http_url_problem (
  url text
)
  returns text
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_parts text[];
  v_authority text;
  v_host text;
  v_allow text;
  v_addr inet;
begin
  if url is null or url !~ '^[A-Za-z][A-Za-z0-9+.-]*://' then
    return 'it is not an absolute URL';
  end if;
  if url ~ '[[:space:][:cntrl:]\\]' then
    return 'it contains a space, a control character or a backslash';
  end if;
  v_parts := pg_catalog.regexp_match(url, '^([A-Za-z][A-Za-z0-9+.-]*)://([^/?#]*)');
  v_authority := v_parts[2];
  if pg_catalog.strpos(v_authority, '@') > 0 then
    return 'it has credentials';
  end if;
  if v_authority like '[%' then
    v_host := pg_catalog.lower((pg_catalog.regexp_match(v_authority, '^\[([0-9A-Fa-f:.]+)\](?::[0-9]{1,5})?$'))[1]);
  else
    v_host := pg_catalog.regexp_replace(
      pg_catalog.lower((pg_catalog.regexp_match(v_authority, '^([^:]+)(?::[0-9]{1,5})?$'))[1]),
      '\.$',
      ''
    );
    if v_host !~ '^[a-z0-9_-]+(\.[a-z0-9_-]+)*$' then
      v_host := null;
    end if;
  end if;
  if v_host is null then
    return 'its host is not valid';
  end if;
  if pg_catalog.to_regclass('vault.decrypted_secrets') is not null then
    execute 'select decrypted_secret from vault.decrypted_secrets where name = $1'
      into v_allow using 'bsb_http_allow_hosts';
  end if;
  if v_allow is not null and v_host = any (
    pg_catalog.regexp_split_to_array(pg_catalog.lower(pg_catalog.regexp_replace(v_allow, '[][]', '', 'g')), '[\s,]+')
  ) then
    return null;
  end if;
  if pg_catalog.lower(v_parts[1]) <> 'https' then
    return 'it is not https';
  end if;
  if v_authority like '[%' then
    if v_host !~ ':' then
      return 'its host is not valid';
    end if;
    begin
      v_addr := v_host::inet;
    exception when others then
      return 'its host is not valid';
    end;
  elsif v_host ~ '(^|\.)(0x[0-9a-f]*|[0-9]+)$' then
    if v_host !~ '^((25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])\.){3}(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])$' then
      return 'its host ends in a number but is not a dotted decimal IPv4 address';
    end if;
    v_addr := v_host::inet;
  elsif v_host ~ '(^|\.)(localhost|local|internal|home\.arpa)$' or pg_catalog.strpos(v_host, '.') = 0 then
    return 'its host is a local name';
  else
    return null;
  end if;
  if not better_supabase.http_public_address(v_addr) then
    return 'its host is a private address';
  end if;
  return null;
end;
$$;

-- How many more requests pg_net can take so that the last one waits at most
-- max_wait_seconds: pg_net sends pg_net.batch_size requests, then sleeps a
-- second, so a backlog of n waits n / batch_size seconds. Without pg_net
-- there is no backlog to measure.
create or replace function better_supabase.http_capacity (
  max_wait_seconds integer default 1
)
  returns integer
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_room integer := greatest(
    coalesce(nullif(pg_catalog.current_setting('pg_net.batch_size', true), '')::integer, 200), 1
  ) * greatest(coalesce(max_wait_seconds, 1), 1);
  v_backlog integer;
  v_queue regclass;
begin
  -- The table comes from a lookup, not a literal, so the function installs and
  -- passes plpgsql_check where pg_net is absent.
  v_queue := pg_catalog.to_regclass('net.http_request_queue');
  if v_queue is null then
    return v_room;
  end if;
  execute format('select count(*)::integer from (select 1 from %s limit $1) q', v_queue)
    into v_backlog using v_room;
  return greatest(v_room - v_backlog, 0);
end;
$$;

-- Deletes up to batch response rows of http_post's own requests: successful
-- ones at once, failed ones after 1 hour (doctor BS242 reads them), and forgets
-- requests a day old whose response pg_net's TTL removed. pg_net deletes
-- expired rows only while its worker is awake. Returns the responses deleted.
create or replace function better_supabase.http_cleanup (
  batch integer default 1000
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_count integer := 0;
  v_responses regclass;
begin
  v_responses := pg_catalog.to_regclass('net._http_response');
  if v_responses is not null then
    execute format($sql$
      with done as (
        select r.id
        from %1$s r
        join better_supabase.http_requests q on q.id = r.id
        where (r.error_msg is null and r.timed_out is not true and r.status_code < 400)
          or r.created < now() - interval '1 hour'
        limit $1
      ), gone as (
        delete from %1$s r using done where r.id = done.id returning r.id
      )
      delete from better_supabase.http_requests q using gone where q.id = gone.id
    $sql$, v_responses) using greatest(coalesce(batch, 1000), 1);
    get diagnostics v_count = row_count;
  end if;
  delete from better_supabase.http_requests q
  where q.id in (
    select o.id from better_supabase.http_requests o
    where o.sent_at < now() - interval '1 day'
    order by o.id
    limit greatest(coalesce(batch, 1000), 1)
  );
  return v_count;
end;
$$;

-- The response to one of http_post's requests, deleted as it is read: null
-- while pg_net has not answered, and for a request http_post did not send.
create or replace function better_supabase.http_response (
  request_id bigint
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_response jsonb;
  v_responses regclass;
begin
  v_responses := pg_catalog.to_regclass('net._http_response');
  if v_responses is null
    or not exists (select 1 from better_supabase.http_requests q where q.id = request_id) then
    return null;
  end if;
  execute format('delete from %s r where r.id = $1
    returning jsonb_build_object(''status'', r.status_code, ''content_type'', r.content_type,
      ''headers'', r.headers, ''body'', r.content, ''timed_out'', r.timed_out, ''error'', r.error_msg)', v_responses)
    into v_response using request_id;
  if v_response is not null then
    delete from better_supabase.http_requests q where q.id = request_id;
  end if;
  return v_response;
end;
$$;

-- Queues a POST with pg_net and returns its request id. timeout_ms has no
-- default: pg_net sends a batch at a time, so a slow request holds back every
-- request behind it. With signing_secret it adds x-bsb-signature:
-- t=<unix seconds>,v1=hex(hmac_sha256(t.[signing_id.]body)). With
-- skip_on_reject a refused request returns null with a warning (for a trigger
-- that must not fail the write); otherwise it raises with a hint
-- HTTP_POST_TIMEOUT, HTTP_POST_HEADERS, HTTP_POST_URL, HTTP_POST_NO_PG_NET or
-- HTTP_POST_BACKLOG.
create or replace function better_supabase.http_post (
  url              text,
  body             jsonb,
  headers          jsonb,
  timeout_ms       integer,
  source           text    default 'better_supabase',
  signing_secret   text    default null,
  signing_id       text    default null,
  max_wait_seconds integer default 1,
  skip_on_reject   boolean default false
)
  returns bigint
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_body jsonb := coalesce(body, '{}'::jsonb);
  v_headers jsonb := headers;
  v_problem text;
  v_hint text;
  v_t text;
  v_id bigint;
  v_post regproc;
begin
  if timeout_ms is null or timeout_ms < 1 or timeout_ms > 60000 then
    v_problem := 'timeout_ms must be from 1 to 60000, not ' || coalesce(timeout_ms::text, 'null');
    v_hint := 'HTTP_POST_TIMEOUT';
  -- pg_net 0.20.4 crash-loops on a queued non-object (supabase/pg_net#350):
  -- keep this check until every supported pg_net validates headers itself.
  elsif v_headers is null or pg_catalog.jsonb_typeof(v_headers) <> 'object' then
    v_problem := 'headers must be a JSON object, not ' || coalesce(pg_catalog.jsonb_typeof(v_headers), 'null');
    v_hint := 'HTTP_POST_HEADERS';
  elsif exists (
    select 1 from pg_catalog.jsonb_each(v_headers) h
    where h.key !~ '^[!#$%&''*+.^_`|~0-9A-Za-z-]+$'
      or pg_catalog.jsonb_typeof(h.value) <> 'string'
      or (h.value #>> '{}') ~ '[\r\n]'
  ) then
    v_problem := 'each header needs a token name and a string value without line breaks';
    v_hint := 'HTTP_POST_HEADERS';
  else
    v_problem := better_supabase.http_url_problem(url);
    if v_problem is not null then
      v_problem := 'the URL is refused: ' || v_problem;
      v_hint := 'HTTP_POST_URL';
    else
      select p.oid::regproc into v_post
      from pg_catalog.pg_proc p
      where p.proname = 'http_post' and p.pronamespace = pg_catalog.to_regnamespace('net')
      limit 1;
      if v_post is null then
        v_problem := 'pg_net is not installed: create extension pg_net';
        v_hint := 'HTTP_POST_NO_PG_NET';
      elsif better_supabase.http_capacity(max_wait_seconds) < 1 then
        v_problem := 'pg_net already holds ' || greatest(coalesce(max_wait_seconds, 1), 1)
          || ' seconds of requests at pg_net.batch_size a second';
        v_hint := 'HTTP_POST_BACKLOG';
      end if;
    end if;
  end if;
  if v_problem is not null then
    if skip_on_reject then
      raise warning '% skipped a request: %', coalesce(source, 'http_post'), v_problem using hint = v_hint;
      return null;
    end if;
    case v_hint
      when 'HTTP_POST_TIMEOUT' then
        raise exception '%', v_problem using errcode = '22023', hint = 'HTTP_POST_TIMEOUT';
      when 'HTTP_POST_HEADERS' then
        raise exception '%', v_problem using errcode = '22023', hint = 'HTTP_POST_HEADERS';
      when 'HTTP_POST_URL' then
        raise exception '%', v_problem using errcode = '22023', hint = 'HTTP_POST_URL';
      when 'HTTP_POST_NO_PG_NET' then
        raise exception '%', v_problem using errcode = '55000', hint = 'HTTP_POST_NO_PG_NET';
      else
        raise exception '%', v_problem using errcode = '55000', hint = 'HTTP_POST_BACKLOG';
    end case;
  end if;
  if signing_secret is not null then
    v_t := pg_catalog.floor(extract(epoch from now()))::bigint::text;
    v_headers := v_headers || pg_catalog.jsonb_build_object(
      'x-bsb-signature',
      't=' || v_t || ',v1=' || pg_catalog.encode(
        extensions.hmac(v_t || '.' || coalesce(signing_id || '.', '') || v_body::text, signing_secret, 'sha256'),
        'hex'
      )
    );
  end if;
  -- Named arguments, so the call survives pg_net 0.21.0 dropping the
  -- positional signature (supabase/pg_net#303); recheck the names then. The
  -- function comes from the lookup above, not a literal, so plpgsql_check passes
  -- where pg_net is not installed.
  execute format('select %s(url := $1, body := $2, headers := $3, timeout_milliseconds := $4)', v_post)
    into v_id using url, v_body, v_headers, timeout_ms;
  if v_id is not null then
    insert into better_supabase.http_requests (id, source) values (v_id, coalesce(source, 'better_supabase'))
    on conflict (id) do update set source = excluded.source, sent_at = now();
  end if;
  perform better_supabase.http_cleanup(100);
  return v_id;
end;
$$;

revoke execute
  on function better_supabase.http_public_address(inet)
  from public, anon, authenticated;

grant execute on function better_supabase.http_public_address(inet) to service_role;

revoke execute on function better_supabase.http_url_problem(text) from public, anon, authenticated;

grant execute on function better_supabase.http_url_problem(text) to service_role;

revoke execute on function better_supabase.http_capacity(integer) from public, anon, authenticated;

grant execute on function better_supabase.http_capacity(integer) to service_role;

revoke execute on function better_supabase.http_cleanup(integer) from public, anon, authenticated;

grant execute on function better_supabase.http_cleanup(integer) to service_role;

revoke execute on function better_supabase.http_response(bigint) from public, anon, authenticated;

grant execute on function better_supabase.http_response(bigint) to service_role;

revoke execute
  on function
    better_supabase.http_post(text, jsonb, jsonb, integer, text, text, text, integer, boolean)
  from public, anon, authenticated;

grant execute
  on function
    better_supabase.http_post(text, jsonb, jsonb, integer, text, text, text, integer, boolean)
  to service_role;
