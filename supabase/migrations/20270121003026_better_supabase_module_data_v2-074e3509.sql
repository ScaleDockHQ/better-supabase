-- @bsb-migration module_data 0.108.0
-- better-supabase add --adopt: the rows and settings of subscriptions, stored-value, document-lifecycle, document-links, print-formats, reports, sync, campaigns, telephony, field-access, row-scopes, public-holidays, attendance, sick-leave, time-rules, project-budgets, duplicates that no data migration holds yet.

set lock_timeout = '5s';

-- subscriptions
insert into better_supabase.blocks (name, version, mode)
values ('subscriptions', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- stored-value
insert into better_supabase.blocks (name, version, mode)
values ('stored-value', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- document-lifecycle
insert into better_supabase.blocks (name, version, mode)
values ('document-lifecycle', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- document-links
insert into better_supabase.blocks (name, version, mode)
values ('document-links', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- print-formats
insert into better_supabase.blocks (name, version, mode)
values ('print-formats', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- reports
insert into better_supabase.blocks (name, version, mode)
values ('reports', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- sync
insert into better_supabase.blocks (name, version, mode)
values ('sync', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- campaigns
insert into better_supabase.blocks (name, version, mode)
values ('campaigns', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- telephony
insert into better_supabase.blocks (name, version, mode)
values ('telephony', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- field-access
insert into better_supabase.blocks (name, version, mode)
values ('field-access', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- row-scopes
insert into better_supabase.blocks (name, version, mode)
values ('row-scopes', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- public-holidays
insert into better_supabase.blocks (name, version, mode)
values ('public-holidays', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- attendance
insert into better_supabase.blocks (name, version, mode)
values ('attendance', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- sick-leave
insert into better_supabase.blocks (name, version, mode)
values ('sick-leave', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- time-rules
insert into better_supabase.blocks (name, version, mode)
values ('time-rules', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- project-budgets
insert into better_supabase.blocks (name, version, mode)
values ('project-budgets', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- duplicates
insert into better_supabase.blocks (name, version, mode)
values ('duplicates', 1, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
