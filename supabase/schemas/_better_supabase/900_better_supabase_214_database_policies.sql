-- better-supabase module: database-policies
-- @bsb-block database-policies@1 managed
-- @bsb-hash sha256:d0b8af67813aa7559506c405ddc7209d854a9b36b6bd5c7724483acb0af4e3c1
-- The database records who may change it and what a change may do: only migrations or direct changes too, and whether losing data or widening access is forbidden, needs consent or is permitted. The CLI reads it before every change; options.enforce adds event triggers that refuse forbidden changes from anywhere else.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- What this database allows to be done to it. One row, written by
-- better-supabase db policy set; without it every change is allowed after
-- consent. Only the owner reads or writes it: the API roles and the service
-- role get no grant.
create table better_supabase.database_policies (
  id              boolean     primary key default true constraint bsb_database_policies_id_check
    check (id),
  change          text[]      not null default '{migrate,reconcile}'
    constraint bsb_database_policies_change_check
      check (cardinality(change) > 0 and change <@ '{migrate,reconcile}'::text[]),
  data_loss       text        not null default 'consent'
    constraint bsb_database_policies_data_loss_check
    check (data_loss in ('forbidden', 'consent', 'permitted')),
  access_widening text        not null default 'consent'
    constraint bsb_database_policies_access_widening_check
    check (access_widening in ('forbidden', 'consent', 'permitted')),
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  updated_by      text        not null default session_user
);

alter table better_supabase.database_policies
  enable row level security;

revoke all on better_supabase.database_policies from public, anon, authenticated;

revoke all on better_supabase.database_policies from service_role;

-- The level the database records for a protection, or consent.
create or replace function better_supabase.database_policy_level (
  protection text
)
  returns text
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce((
    select case protection when 'data_loss' then p.data_loss when 'access_widening' then p.access_widening end
    from better_supabase.database_policies p
  ), 'consent')
$$;

revoke execute
  on function better_supabase.database_policy_level(text)
  from public, anon, authenticated;

-- Everything that lets someone read or write rows and that the command tag can
-- change, one line per opening. A line that is new after a command is access
-- the command widened. "always" keeps an opening on an object this transaction
-- created, which is left out otherwise: nobody could read it before.
create or replace function better_supabase.database_access_openings (
  tag text
)
  RETURNS TABLE (
    opening text,
    detail  text,
    catalog oid,
    object  oid,
    always  boolean
  )
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if tag = 'ALTER TABLE' then
    return query
    select 'rls:' || c.oid, format('row level security is off on %I.%I', n.nspname, c.relname),
      'pg_catalog.pg_class'::regclass::oid, c.oid, false
    from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where c.relkind in ('r', 'p') and not c.relrowsecurity and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%')
    union all
    select 'force:' || c.oid, format('row level security is not forced on %I.%I', n.nspname, c.relname),
      'pg_catalog.pg_class'::regclass::oid, c.oid, false
    from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where c.relkind in ('r', 'p') and not c.relforcerowsecurity and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%');
  end if;

  if tag in ('ALTER TABLE', 'ALTER VIEW', 'CREATE MATERIALIZED VIEW', 'CREATE SCHEMA', 'CREATE VIEW') then
    -- A view that is not security_invoker, and every materialized view, reads
    -- its tables with the owner's rights, past their policies.
    return query
    select 'view:' || c.oid, format('%I.%I reads past row level security and an API role can select from it', n.nspname, c.relname),
      'pg_catalog.pg_class'::regclass::oid, c.oid, true
    from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where c.relkind in ('v', 'm') and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%')
      and not exists (
        select 1 from pg_catalog.pg_options_to_table(c.reloptions) o
        where c.relkind = 'v' and o.option_name = 'security_invoker' and o.option_value::boolean
      )
      and (
        exists (
          select 1 from pg_catalog.aclexplode(c.relacl) a
          where a.grantee in (0, pg_catalog.to_regrole('anon')::oid, pg_catalog.to_regrole('authenticated')::oid)
            and a.privilege_type = 'SELECT'
        )
        or exists (
          select 1 from pg_catalog.pg_attribute t cross join lateral pg_catalog.aclexplode(t.attacl) a
          where t.attrelid = c.oid and t.attacl is not null and a.privilege_type = 'SELECT'
            and a.grantee in (0, pg_catalog.to_regrole('anon')::oid, pg_catalog.to_regrole('authenticated')::oid)
        )
      );
  end if;

  if tag in ('CREATE POLICY', 'ALTER POLICY') then
    -- A permissive policy opens rows for each role it names. A restrictive one
    -- closes them, so the roles it leaves out are the opening.
    return query
    select concat_ws(':', 'policy', p.oid, r.role, p.polcmd, md5(concat_ws('|', pg_catalog.pg_get_expr(p.polqual, p.polrelid), 'check', pg_catalog.pg_get_expr(p.polwithcheck, p.polrelid)))),
      format('policy %I on %I.%I lets %s through', p.polname, n.nspname, c.relname, case r.role when 0 then 'PUBLIC' else r.role::regrole::text end),
      'pg_catalog.pg_class'::regclass::oid, c.oid, false
    from pg_catalog.pg_policy p
    join pg_catalog.pg_class c on c.oid = p.polrelid
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    cross join lateral unnest(p.polroles) as r(role)
    where p.polpermissive and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'repack', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%')
    union all
    select concat_ws(':', 'restriction', p.oid, p.polcmd, md5(concat_ws('|', pg_catalog.pg_get_expr(p.polqual, p.polrelid), 'check', pg_catalog.pg_get_expr(p.polwithcheck, p.polrelid)))),
      format('restrictive policy %I on %I.%I changed', p.polname, n.nspname, c.relname),
      'pg_catalog.pg_class'::regclass::oid, c.oid, false
    from pg_catalog.pg_policy p
    join pg_catalog.pg_class c on c.oid = p.polrelid
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where not p.polpermissive and tag = 'ALTER POLICY' and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'repack', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%')
    union all
    select concat_ws(':', 'unrestricted', p.oid, r.oid),
      format('restrictive policy %I on %I.%I no longer holds %I', p.polname, n.nspname, c.relname, r.rolname),
      'pg_catalog.pg_class'::regclass::oid, c.oid, false
    from pg_catalog.pg_policy p
    join pg_catalog.pg_class c on c.oid = p.polrelid
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    join pg_catalog.pg_roles r on r.rolname not like 'pg\_%' and r.oid <> all (p.polroles)
    where not p.polpermissive and tag = 'ALTER POLICY' and not (0 = any (p.polroles))
      and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'repack', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%');
  end if;

  if tag = 'GRANT' then
    return query
    with api as (
      select 0::oid as role
      union all
      select r.oid from pg_catalog.pg_roles r where r.rolname in ('anon', 'authenticated')
    )
    select concat_ws(':', 'table', c.oid, a.grantee, a.privilege_type),
      format('%s on %I.%I for %s', a.privilege_type, n.nspname, c.relname, case a.grantee when 0 then 'PUBLIC' else a.grantee::regrole::text end),
      'pg_catalog.pg_class'::regclass::oid, c.oid,
      -- A new table is covered by its policies; a view may read past them.
      c.relkind = 'm' or (c.relkind = 'v' and not exists (
        select 1 from pg_catalog.pg_options_to_table(c.reloptions) o
        where o.option_name = 'security_invoker' and o.option_value::boolean
      ))
    from pg_catalog.pg_class c
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    cross join lateral pg_catalog.aclexplode(c.relacl) a
    where c.relkind in ('r', 'p', 'v', 'm', 'f') and a.grantee in (select api.role from api)
      and a.privilege_type in ('SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')
      and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%')
    union all
    select concat_ws(':', 'column', c.oid, t.attnum, a.grantee, a.privilege_type),
      format('%s (%I) on %I.%I for %s', a.privilege_type, t.attname, n.nspname, c.relname, case a.grantee when 0 then 'PUBLIC' else a.grantee::regrole::text end),
      'pg_catalog.pg_class'::regclass::oid, c.oid, false
    from pg_catalog.pg_attribute t
    join pg_catalog.pg_class c on c.oid = t.attrelid
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    cross join lateral pg_catalog.aclexplode(t.attacl) a
    where t.attacl is not null and a.grantee in (select api.role from api)
      and a.privilege_type in ('SELECT', 'INSERT', 'UPDATE')
      and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%')
      -- The whole table is granted already, so the column adds nothing.
      and not exists (
        select 1 from pg_catalog.aclexplode(c.relacl) w
        where w.grantee in (0, a.grantee) and w.privilege_type = a.privilege_type
      )
    union all
    select concat_ws(':', 'function', p.oid, a.grantee),
      format('EXECUTE on %s for %s', p.oid::regprocedure, case a.grantee when 0 then 'PUBLIC' else a.grantee::regrole::text end),
      'pg_catalog.pg_proc'::regclass::oid, p.oid, false
    from pg_catalog.pg_proc p
    join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    cross join lateral pg_catalog.aclexplode(coalesce(p.proacl, pg_catalog.acldefault('f', p.proowner))) a
    where a.grantee in (select api.role from api) and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%')
    union all
    select concat_ws(':', 'schema', n.oid, a.grantee, a.privilege_type),
      format('%s on schema %I for %s', a.privilege_type, n.nspname, case a.grantee when 0 then 'PUBLIC' else a.grantee::regrole::text end),
      'pg_catalog.pg_namespace'::regclass::oid, n.oid, false
    from pg_catalog.pg_namespace n
    cross join lateral pg_catalog.aclexplode(n.nspacl) a
    where a.grantee in (select api.role from api) and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%');
  end if;

  if tag = 'ALTER DEFAULT PRIVILEGES' then
    return query
    select concat_ws(':', 'default', d.defaclrole, d.defaclnamespace, d.defaclobjtype, a.grantee, a.privilege_type),
      format('new objects of %s give %s to %s', d.defaclrole::regrole, a.privilege_type, case a.grantee when 0 then 'PUBLIC' else a.grantee::regrole::text end),
      null::oid, null::oid, true
    from pg_catalog.pg_default_acl d
    cross join lateral pg_catalog.aclexplode(d.defaclacl) a
    where d.defaclobjtype in ('r', 'f', 'n')
      and (a.grantee = 0 or a.grantee in (pg_catalog.to_regrole('anon')::oid, pg_catalog.to_regrole('authenticated')::oid))
    union all
    -- Without a row, Postgres gives PUBLIC execute on every new function.
    select concat_ws(':', 'default', r.oid, 0, 'f', 0, 'EXECUTE'),
      format('new objects of %I give EXECUTE to PUBLIC', r.rolname),
      null::oid, null::oid, true
    from pg_catalog.pg_roles r
    where not exists (
      select 1 from pg_catalog.pg_default_acl d
      where d.defaclrole = r.oid and d.defaclnamespace = 0 and d.defaclobjtype = 'f'
    );
  end if;

  if tag in ('ALTER FUNCTION', 'ALTER PROCEDURE', 'ALTER ROUTINE', 'CREATE FUNCTION', 'CREATE PROCEDURE') then
    return query
    select 'definer:' || p.oid, format('%s runs with its owner''s rights', p.oid::regprocedure),
      'pg_catalog.pg_proc'::regclass::oid, p.oid, false
    from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid = p.pronamespace
    where p.prosecdef and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%');
  end if;
end;
$$;

revoke execute
  on function better_supabase.database_access_openings(text)
  from public, anon, authenticated;

-- Whether this transaction, or a savepoint inside it, wrote a row with this
-- xmin. A row another transaction has not committed is never visible, so the
-- writer of a visible row that still runs is this transaction. xmin is 32 bits
-- wide: an old row can look like one from the future, which is an error here.
create or replace function better_supabase.written_in_transaction (
  written xid
)
  returns boolean
  language plpgsql
  volatile
  set search_path = ''
  as $$
declare
  v_top bigint := pg_catalog.pg_current_xact_id_if_assigned()::text::bigint;
  v_offset bigint := (written::text::bigint - v_top % 4294967296 + 4294967296) % 4294967296;
begin
  if v_top is null or v_offset >= 2147483648 then
    return false;
  end if;
  return v_offset = 0 or pg_catalog.pg_xact_status((v_top + v_offset)::text::pg_catalog.xid8) = 'in progress';
exception when invalid_parameter_value then
  return false;
end;
$$;

revoke execute
  on function better_supabase.written_in_transaction(xid)
  from public, anon, authenticated;

-- Whether the object was created in this transaction: the dependency on its
-- schema is written once, and for a function the one on its owner too, because
-- create or replace writes the first again.
create or replace function better_supabase.created_in_transaction (
  catalog oid,
  object  oid
)
  returns boolean
  language sql
  volatile
  security definer
  set search_path = ''
  as $$
  select case
    when catalog = 'pg_catalog.pg_class'::regclass then exists (
      select 1 from pg_catalog.pg_depend d
      where d.classid = catalog and d.objid = object and d.objsubid = 0
        and d.refclassid = 'pg_catalog.pg_namespace'::regclass and better_supabase.written_in_transaction(d.xmin)
    )
    when catalog = 'pg_catalog.pg_proc'::regclass then exists (
      select 1 from pg_catalog.pg_depend d
      where d.classid = catalog and d.objid = object
        and d.refclassid = 'pg_catalog.pg_namespace'::regclass and better_supabase.written_in_transaction(d.xmin)
    ) and exists (
      select 1 from pg_catalog.pg_shdepend d
      where d.dbid = (select b.oid from pg_catalog.pg_database b where b.datname = current_database())
        and d.classid = catalog and d.objid = object and d.deptype = 'o' and better_supabase.written_in_transaction(d.xmin)
    )
    when catalog = 'pg_catalog.pg_namespace'::regclass then exists (
      select 1 from pg_catalog.pg_shdepend d
      where d.dbid = (select b.oid from pg_catalog.pg_database b where b.datname = current_database())
        and d.classid = catalog and d.objid = object and d.deptype = 'o' and better_supabase.written_in_transaction(d.xmin)
    )
    else false
  end
$$;

revoke execute
  on function better_supabase.created_in_transaction(oid, oid)
  from public, anon, authenticated;

create or replace function better_supabase.begin_database_policy()
  returns event_trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_loss boolean := better_supabase.database_policy_level('data_loss') = 'forbidden';
  v_access boolean := better_supabase.database_policy_level('access_widening') = 'forbidden';
  v_frame jsonb := jsonb_build_object('extension', tg_tag like '%EXTENSION' and tg_tag <> 'DROP EXTENSION');
  v_partitioned regclass := pg_catalog.to_regclass('better_supabase.partitioned_tables');
  v_partitions jsonb := '[]'::jsonb;
begin
  if not (v_loss or v_access) or session_user in ('supabase_admin', 'supabase_auth_admin', 'supabase_functions_admin', 'supabase_realtime_admin', 'supabase_replication_admin', 'supabase_storage_admin') then
    return;
  end if;
  if v_access then
    v_frame := v_frame || jsonb_build_object('openings', (
      select coalesce(jsonb_agg(o.opening), '[]') from better_supabase.database_access_openings(tg_tag) o
    ));
  end if;
  if v_loss and tg_tag in ('ALTER TABLE', 'DROP MATERIALIZED VIEW', 'DROP SCHEMA', 'DROP TABLE') then
    -- Relations this transaction created hold no earlier data, and a monthly
    -- partition goes when its retention ends.
    if v_partitioned is not null then
      execute format('select coalesce(jsonb_agg(i.inhrelid::bigint), ''[]''::jsonb) from pg_catalog.pg_inherits i join %s t on t.parent = i.inhparent', v_partitioned)
      into v_partitions;
    end if;
    v_frame := v_frame || jsonb_build_object('disposable', v_partitions || (
      select coalesce(jsonb_agg(d.objid::bigint), '[]') from pg_catalog.pg_depend d
      where d.classid = 'pg_catalog.pg_class'::regclass and d.objsubid = 0
        and d.refclassid = 'pg_catalog.pg_namespace'::regclass
        and pg_catalog.pg_current_xact_id_if_assigned() is not null
        and (d.xmin::text::bigint - pg_catalog.pg_current_xact_id_if_assigned()::text::bigint % 4294967296 + 4294967296) % 4294967296 < 2147483648
        and better_supabase.written_in_transaction(d.xmin)
    ));
  end if;
  if v_loss and tg_tag in ('ALTER TABLE', 'ALTER TYPE') then
    v_frame := v_frame || jsonb_build_object('columns', (
      select coalesce(jsonb_object_agg(t.attrelid::bigint, t.types), '{}') from (
        select a.attrelid, jsonb_object_agg(a.attnum, a.atttypid::bigint || ':' || a.atttypmod) as types
        from pg_catalog.pg_attribute a
        join pg_catalog.pg_class c on c.oid = a.attrelid and c.relkind in ('r', 'p')
        join pg_catalog.pg_namespace n on n.oid = c.relnamespace
        where a.attnum > 0 and not a.attisdropped and not (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%')
        group by a.attrelid
        having bool_or(a.atttypid in (20, 21, 23, 700))
      ) t
    ));
  end if;
  perform pg_catalog.set_config('better_supabase.database_policy_frames', (jsonb_build_array(v_frame) || coalesce(nullif(pg_catalog.current_setting('better_supabase.database_policy_frames', true), ''), '[]')::jsonb)::text, true);
end;
$$;

revoke execute on function better_supabase.begin_database_policy() from public, anon, authenticated;

create or replace function better_supabase.refuse_access_widening()
  returns event_trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_frames jsonb;
  v_opened text[];
begin
  if session_user in ('supabase_admin', 'supabase_auth_admin', 'supabase_functions_admin', 'supabase_realtime_admin', 'supabase_replication_admin', 'supabase_storage_admin')
    or not (better_supabase.database_policy_level('data_loss') = 'forbidden'
      or better_supabase.database_policy_level('access_widening') = 'forbidden')
  then
    return;
  end if;
  v_frames := coalesce(nullif(pg_catalog.current_setting('better_supabase.database_policy_frames', true), ''), '[]')::jsonb;
  perform pg_catalog.set_config('better_supabase.database_policy_frames', (v_frames - 0)::text, true);
  if better_supabase.database_policy_level('access_widening') <> 'forbidden'
    or v_frames @? '$[*].extension ? (@ == true)'
  then
    return;
  end if;
  select array_agg(distinct o.detail order by o.detail) into v_opened
  from better_supabase.database_access_openings(tg_tag) o
  where not (coalesce(v_frames -> 0 -> 'openings', '[]') ? o.opening)
    and (o.always or not better_supabase.created_in_transaction(o.catalog, o.object));
  if v_opened is not null then
    raise exception 'the database policy forbids access widening, and % widens it: %', tg_tag,
      array_to_string(v_opened[1:5], '; ') || case when cardinality(v_opened) > 5 then format(' and %s more', cardinality(v_opened) - 5) else '' end
      using errcode = '42501', hint = 'DATABASE_POLICY_ACCESS_WIDENING', detail = 'Leave the change out of the migration, or ask a person to change the policy with better-supabase db policy set.';
  end if;
end;
$$;

revoke execute on function better_supabase.refuse_access_widening() from public, anon, authenticated;

create or replace function better_supabase.refuse_policy_drops()
  returns event_trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_loss boolean := better_supabase.database_policy_level('data_loss') = 'forbidden';
  v_access boolean := better_supabase.database_policy_level('access_widening') = 'forbidden';
  v_frames jsonb;
  v_dropped record;
  v_table oid;
begin
  if not (v_loss or v_access) or session_user in ('supabase_admin', 'supabase_auth_admin', 'supabase_functions_admin', 'supabase_realtime_admin', 'supabase_replication_admin', 'supabase_storage_admin') then
    return;
  end if;
  v_frames := coalesce(nullif(pg_catalog.current_setting('better_supabase.database_policy_frames', true), ''), '[]')::jsonb;
  if v_frames @? '$[*].extension ? (@ == true)' then
    return;
  end if;
  for v_dropped in
    select d.objid, d.object_type, d.schema_name, d.object_identity, d.address_names
    from pg_catalog.pg_event_trigger_dropped_objects() d
    where not d.is_temporary
      and d.object_type in ('composite type column', 'materialized view', 'policy', 'table', 'table column', 'type attribute')
  loop
    if v_dropped.object_type = 'policy' then
      continue when not v_access or (v_dropped.schema_name in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'repack', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or v_dropped.schema_name like 'pg\_%');
      -- Gone with its table: the rows are gone too, which is data loss.
      v_table := pg_catalog.to_regclass(format('%I.%I', v_dropped.address_names[1], v_dropped.address_names[2]));
      continue when v_table is null or better_supabase.created_in_transaction('pg_catalog.pg_class'::regclass, v_table);
      raise exception 'the database policy forbids access widening, and % drops policy %', tg_tag, v_dropped.object_identity
        using errcode = '42501', hint = 'DATABASE_POLICY_ACCESS_WIDENING', detail = 'Leave the change out of the migration, or ask a person to change the policy with better-supabase db policy set.';
    end if;
    continue when not v_loss or (v_dropped.schema_name in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or v_dropped.schema_name like 'pg\_%');
    continue when coalesce(v_frames -> 0 -> 'disposable', '[]') @> to_jsonb(v_dropped.objid::bigint);
    raise exception 'the database policy forbids data loss, and % drops % %', tg_tag, v_dropped.object_type, v_dropped.object_identity
      using errcode = '42501', hint = 'DATABASE_POLICY_DATA_LOSS', detail = 'Leave the change out of the migration, or ask a person to change the policy with better-supabase db policy set.';
  end loop;
end;
$$;

revoke execute on function better_supabase.refuse_policy_drops() from public, anon, authenticated;

create or replace function better_supabase.refuse_lossy_rewrite()
  returns event_trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_table oid := pg_catalog.pg_event_trigger_table_rewrite_oid();
  v_frames jsonb;
  v_before jsonb;
begin
  -- 4: the rewrite changes a column type.
  if pg_catalog.pg_event_trigger_table_rewrite_reason() & 4 = 0
    or better_supabase.database_policy_level('data_loss') <> 'forbidden'
    or session_user in ('supabase_admin', 'supabase_auth_admin', 'supabase_functions_admin', 'supabase_realtime_admin', 'supabase_replication_admin', 'supabase_storage_admin')
  then
    return;
  end if;
  v_frames := coalesce(nullif(pg_catalog.current_setting('better_supabase.database_policy_frames', true), ''), '[]')::jsonb;
  if v_frames @? '$[*].extension ? (@ == true)'
    or exists (
      select 1 from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid = c.relnamespace
      where c.oid = v_table and (c.relpersistence = 't' or (n.nspname in ('_analytics', '_realtime', 'auth', 'cron', 'extensions', 'graphql', 'graphql_public', 'information_schema', 'net', 'pgbouncer', 'pgmq', 'pgsodium', 'pgsodium_masks', 'pgtle', 'realtime', 'repack', 'storage', 'supabase_functions', 'supabase_migrations', 'tiger', 'tiger_data', 'topology', 'vault') or n.nspname like 'pg\_%'))
    )
    or better_supabase.created_in_transaction('pg_catalog.pg_class'::regclass, v_table)
  then
    return;
  end if;
  -- A wider number keeps every value: smallint, integer and bigint upwards or to
  -- numeric without a precision, and real to double precision.
  v_before := v_frames -> 0 -> 'columns' -> v_table::text;
  if v_before is null or exists (
    select 1
    from pg_catalog.pg_attribute a
    cross join lateral (select v_before ->> a.attnum::text as was, a.atttypid::bigint || ':' || a.atttypmod as is_now) t
    where a.attrelid = v_table and a.attnum > 0 and not a.attisdropped
      and t.was is distinct from t.is_now and t.was is not null
      and (t.was, t.is_now) not in (
        ('21:-1', '23:-1'), ('21:-1', '20:-1'), ('23:-1', '20:-1'), ('700:-1', '701:-1'),
        ('21:-1', '1700:-1'), ('23:-1', '1700:-1'), ('20:-1', '1700:-1')
      )
  ) then
    raise exception 'the database policy forbids data loss, and % changes a column type of %, which may not keep every value', tg_tag, v_table::regclass
      using errcode = '42501', hint = 'DATABASE_POLICY_DATA_LOSS', detail = 'Leave the change out of the migration, or ask a person to change the policy with better-supabase db policy set.';
  end if;
end;
$$;

revoke execute on function better_supabase.refuse_lossy_rewrite() from public, anon, authenticated;
