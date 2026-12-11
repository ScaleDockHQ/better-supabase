-- @bsb-migration module_data 0.108.0
-- better-supabase add --adopt: the rows and settings of organizations, profiles, attachments that no data migration holds yet.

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

-- attachments
insert into better_supabase.blocks (name, version, mode)
values ('attachments', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
