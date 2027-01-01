-- @bsb-migration module_data 0.126.0
-- better-supabase add --adopt: the rows and settings of database-signature that no data migration holds yet.

set lock_timeout = '5s';

-- database-signature
insert into better_supabase.blocks (name, version, mode)
values ('database-signature', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
