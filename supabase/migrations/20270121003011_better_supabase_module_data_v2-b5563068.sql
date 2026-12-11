-- @bsb-migration module_data 0.108.0
-- better-supabase add --adopt: the rows and settings of organizations, profiles, flags, drive, attachments, sso, workflows, inbox, ai-chat, ai-files, knowledge, memory, agents, ai-keys, state-machine, search, calendar, bookings, reactions, orders, promotions, signatures, contacts, activities, invoices, employees, security-events, moderation, vercel-marketplace, mail-sync, sequences, content, dam, document-templates, warehouse, referrals, prompts, ai-evals, ai-guardrails that no data migration holds yet.

set lock_timeout = '5s';

-- organizations
insert into better_supabase.blocks (name, version, mode)
values ('organizations', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- profiles
insert into better_supabase.blocks (name, version, mode)
values ('profiles', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- flags
insert into better_supabase.blocks (name, version, mode)
values ('flags', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- drive
insert into better_supabase.blocks (name, version, mode)
values ('drive', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- attachments
insert into better_supabase.blocks (name, version, mode)
values ('attachments', 11, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- sso
insert into better_supabase.blocks (name, version, mode)
values ('sso', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- workflows
insert into better_supabase.blocks (name, version, mode)
values ('workflows', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- inbox
insert into better_supabase.blocks (name, version, mode)
values ('inbox', 12, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ai-chat
insert into better_supabase.blocks (name, version, mode)
values ('ai-chat', 7, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ai-files
insert into better_supabase.blocks (name, version, mode)
values ('ai-files', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- knowledge
insert into better_supabase.blocks (name, version, mode)
values ('knowledge', 8, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- memory
insert into better_supabase.blocks (name, version, mode)
values ('memory', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- agents
insert into better_supabase.blocks (name, version, mode)
values ('agents', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ai-keys
insert into better_supabase.blocks (name, version, mode)
values ('ai-keys', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- state-machine
insert into better_supabase.blocks (name, version, mode)
values ('state-machine', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- search
create extension if not exists "pg_trgm" with schema "extensions";

create extension if not exists "unaccent" with schema "extensions";

select "better_supabase"."search_reindex"();

insert into better_supabase.blocks (name, version, mode)
values ('search', 7, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- calendar
insert into better_supabase.blocks (name, version, mode)
values ('calendar', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- bookings
insert into better_supabase.blocks (name, version, mode)
values ('bookings', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- reactions
insert into better_supabase.blocks (name, version, mode)
values ('reactions', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- orders
insert into better_supabase.blocks (name, version, mode)
values ('orders', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- promotions
insert into better_supabase.blocks (name, version, mode)
values ('promotions', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- signatures
insert into better_supabase.blocks (name, version, mode)
values ('signatures', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- contacts
insert into better_supabase.blocks (name, version, mode)
values ('contacts', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- activities
insert into better_supabase.blocks (name, version, mode)
values ('activities', 6, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- invoices
insert into better_supabase.blocks (name, version, mode)
values ('invoices', 5, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- employees
insert into better_supabase.blocks (name, version, mode)
values ('employees', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- security-events
insert into better_supabase.blocks (name, version, mode)
values ('security-events', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- moderation
insert into better_supabase.blocks (name, version, mode)
values ('moderation', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- vercel-marketplace
insert into better_supabase.blocks (name, version, mode)
values ('vercel-marketplace', 4, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- mail-sync
insert into better_supabase.blocks (name, version, mode)
values ('mail-sync', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- sequences
insert into better_supabase.blocks (name, version, mode)
values ('sequences', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- content
insert into better_supabase.blocks (name, version, mode)
values ('content', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- dam
insert into better_supabase.blocks (name, version, mode)
values ('dam', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- document-templates
insert into better_supabase.blocks (name, version, mode)
values ('document-templates', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- warehouse
insert into better_supabase.blocks (name, version, mode)
values ('warehouse', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- referrals
insert into better_supabase.blocks (name, version, mode)
values ('referrals', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- prompts
insert into better_supabase.blocks (name, version, mode)
values ('prompts', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ai-evals
insert into better_supabase.blocks (name, version, mode)
values ('ai-evals', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ai-guardrails
insert into better_supabase.blocks (name, version, mode)
values ('ai-guardrails', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
