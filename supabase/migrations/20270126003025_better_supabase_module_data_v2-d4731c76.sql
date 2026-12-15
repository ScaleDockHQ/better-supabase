-- @bsb-migration module_data 0.111.0
-- better-supabase add --adopt: the rows and settings of assets, warranty that no data migration holds yet.

set lock_timeout = '5s';

-- assets
insert into better_supabase.blocks (name, version, mode)
values ('assets', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- warranty
insert into better_supabase.blocks (name, version, mode)
values ('warranty', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
