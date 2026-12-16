-- @bsb-migration module_data 0.113.0
-- better-supabase add --adopt: the rows and settings of memory that no data migration holds yet.

set lock_timeout = '5s';

-- memory
insert into better_supabase.blocks (name, version, mode)
values ('memory', 7, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
