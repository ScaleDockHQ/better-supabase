-- @bsb-migration module_data 0.106.0
-- better-supabase add --adopt: the rows and settings of rentals, financing that no data migration holds yet.

set lock_timeout = '5s';

-- rentals
insert into better_supabase.blocks (name, version, mode)
values ('rentals', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- financing
insert into better_supabase.blocks (name, version, mode)
values ('financing', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
