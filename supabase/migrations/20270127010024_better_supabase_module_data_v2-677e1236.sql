-- @bsb-migration module_data 0.115.0
-- better-supabase add --adopt: the rows and settings of chat-sdk-state that no data migration holds yet.

set lock_timeout = '5s';

-- chat-sdk-state
insert into better_supabase.blocks (name, version, mode)
values ('chat-sdk-state', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
