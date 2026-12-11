-- @bsb-migration module_data 0.108.0
-- better-supabase add --adopt: the rows and settings of organizations, profiles, drive, attachments, state-machine, recurrence that no data migration holds yet.

set lock_timeout = '5s';

-- organizations
insert into better_supabase.blocks (name, version, mode)
values ('organizations', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- profiles
insert into better_supabase.blocks (name, version, mode)
values ('profiles', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- drive
insert into better_supabase.blocks (name, version, mode)
values ('drive', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- attachments
insert into better_supabase.blocks (name, version, mode)
values ('attachments', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- state-machine
insert into better_supabase.blocks (name, version, mode)
values ('state-machine', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- recurrence
insert into better_supabase.blocks (name, version, mode)
values ('recurrence', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
