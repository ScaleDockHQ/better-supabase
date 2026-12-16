-- @bsb-migration module_data 0.114.0
-- better-supabase add --adopt: the rows and settings of custom-objects that no data migration holds yet.

set lock_timeout = '5s';

-- custom-objects
insert into better_supabase.blocks (name, version, mode)
values ('custom-objects', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
