-- better-supabase add --adopt: the rows and settings of record-shares that no data migration holds yet.

set lock_timeout = '5s';

-- record-shares
insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
