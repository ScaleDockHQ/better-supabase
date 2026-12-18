-- @bsb-migration module_data 0.115.0
-- better-supabase add --adopt: the rows and settings of vector-search, usage, knowledge that no data migration holds yet.

set lock_timeout = '5s';

-- vector-search
insert into better_supabase.blocks (name, version, mode)
values ('vector-search', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- usage
insert into better_supabase.blocks (name, version, mode)
values ('usage', 10, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- knowledge
insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 10, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
