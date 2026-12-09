-- @bsb-migration module_data 0.105.0
-- better-supabase add --adopt: the rows and settings of custom-fields, automations, record-shares that no data migration holds yet.

set lock_timeout = '5s';

-- custom-fields
insert into better_supabase.blocks (name, version, mode)
values ('custom-fields', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- automations
insert into better_supabase.blocks (name, version, mode)
values ('automations', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- record-shares
insert into better_supabase.blocks (name, version, mode)
values ('record-shares', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
