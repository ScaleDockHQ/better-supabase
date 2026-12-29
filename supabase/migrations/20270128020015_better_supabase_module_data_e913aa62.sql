-- @bsb-migration module_data 0.128.0
-- better-supabase add --adopt: the rows and settings of audit, knowledge, memory that no data migration holds yet.

set lock_timeout = '5s';

-- audit
insert into better_supabase.blocks (name, version, mode)
values ('audit', 18, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- knowledge
insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- memory
insert into better_supabase.blocks (name, version, mode)
values ('memory', 8, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
