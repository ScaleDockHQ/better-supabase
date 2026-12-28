-- @bsb-migration module_data 0.128.0
-- better-supabase add --adopt: the rows and settings of ai-chat that no data migration holds yet.

set lock_timeout = '5s';

-- ai-chat
insert into better_supabase.blocks (name, version, mode)
values ('ai-chat', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
