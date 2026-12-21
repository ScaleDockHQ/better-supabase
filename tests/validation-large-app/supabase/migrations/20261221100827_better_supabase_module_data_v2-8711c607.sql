-- @bsb-migration module_data 0.119.0
-- better-supabase add --adopt: the rows and settings of custom-fields that no data migration holds yet.

set lock_timeout = '5s';

-- custom-fields
insert into better_supabase.blocks (name, version, mode)
values ('custom-fields', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
