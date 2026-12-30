SET local check_function_bodies = off;

CREATE OR REPLACE FUNCTION better_supabase.begin_database_policy()
  RETURNS event_trigger
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
$function$;
