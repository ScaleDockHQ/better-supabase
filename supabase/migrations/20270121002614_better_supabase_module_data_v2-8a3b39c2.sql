-- better-supabase add --adopt: the rows and settings of forms that no data migration holds yet.

set lock_timeout = '5s';

-- forms
insert into better_supabase.blocks (name, version, mode)
values ('forms', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
