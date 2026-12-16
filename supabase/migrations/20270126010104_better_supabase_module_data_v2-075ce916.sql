-- @bsb-migration module_data 0.113.0
-- better-supabase add --adopt: the rows and settings of vector-search, data-lifecycle, ai-chat, knowledge, invoices, posts, content, ai-evals that no data migration holds yet.

set lock_timeout = '5s';

-- vector-search
insert into better_supabase.blocks (name, version, mode)
values ('vector-search', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- data-lifecycle
insert into better_supabase.blocks (name, version, mode)
values ('data-lifecycle', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ai-chat
insert into better_supabase.blocks (name, version, mode)
values ('ai-chat', 9, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- knowledge
insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 9, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- invoices
insert into better_supabase.blocks (name, version, mode)
values ('invoices', 7, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- posts
insert into better_supabase.blocks (name, version, mode)
values ('posts', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- content
insert into better_supabase.blocks (name, version, mode)
values ('content', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ai-evals
insert into better_supabase.blocks (name, version, mode)
values ('ai-evals', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
