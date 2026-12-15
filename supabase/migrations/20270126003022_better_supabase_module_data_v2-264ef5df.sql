-- @bsb-migration module_data 0.111.0
-- better-supabase add --adopt: the rows and settings of api-keys, sso, bookings, sla, passes, billable-time, sick-leave that no data migration holds yet.

set lock_timeout = '5s';

-- api-keys
insert into better_supabase.blocks (name, version, mode)
values ('api-keys', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- sso
insert into better_supabase.blocks (name, version, mode)
values ('sso', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- bookings
insert into better_supabase.blocks (name, version, mode)
values ('bookings', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- sla
insert into better_supabase.blocks (name, version, mode)
values ('sla', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- passes
insert into better_supabase.blocks (name, version, mode)
values ('passes', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- billable-time
insert into better_supabase.blocks (name, version, mode)
values ('billable-time', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- sick-leave
insert into better_supabase.blocks (name, version, mode)
values ('sick-leave', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
