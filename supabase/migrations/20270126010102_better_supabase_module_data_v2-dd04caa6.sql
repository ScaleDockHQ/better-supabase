-- @bsb-migration module_data 0.111.0
-- better-supabase add --adopt: the rows and settings of outbox, state-machine that no data migration holds yet.

set lock_timeout = '5s';

-- outbox
insert into better_supabase.blocks (name, version, mode)
values ('outbox', 8, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- state-machine
insert into better_supabase.blocks (name, version, mode)
values ('state-machine', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
