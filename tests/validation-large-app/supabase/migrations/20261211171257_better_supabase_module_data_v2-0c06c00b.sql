-- @bsb-migration module_data 0.108.0
-- better-supabase add --adopt: the rows and settings of data-lifecycle that no data migration holds yet.

set lock_timeout = '5s';

-- data-lifecycle
insert into better_supabase.blocks (name, version, mode)
values ('data-lifecycle', 10, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
