-- @bsb-migration module_data 0.113.0
-- better-supabase add --adopt: the rows and settings of rentals, credits that no data migration holds yet.

set lock_timeout = '5s';

-- rentals
insert into better_supabase.blocks (name, version, mode)
values ('rentals', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- credits
insert into better_supabase.blocks (name, version, mode)
values ('credits', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
