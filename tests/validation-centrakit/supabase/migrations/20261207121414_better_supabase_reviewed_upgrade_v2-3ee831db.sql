-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed

set lock_timeout = '5s';

-- impersonation: version 3 to 4. Support sessions gain kind, tenant_scoped and grant_ref. start_support_session takes a kind hint and support_target_claims takes the session id. Existing rows stay kind support. The platform is_platform check moves into platform_support_authorizer, which remains the first authorizer.
alter table "better_supabase"."support_sessions" add column if not exists "kind" text not null default 'support';
alter table "better_supabase"."support_sessions" add column if not exists "tenant_scoped" boolean not null default false;
alter table "better_supabase"."support_sessions" add column if not exists "grant_ref" text;
create index if not exists support_sessions_grant_idx on "better_supabase"."support_sessions" ("grant_ref") where "ended_at" is null;
alter table "better_supabase"."support_sessions" drop constraint if exists support_sessions_ended_by_check;
alter table "better_supabase"."support_sessions" drop constraint if exists support_sessions_ended_by_check;
alter table "better_supabase"."support_sessions" add constraint support_sessions_ended_by_check check ("ended_by" in ('admin', 'expired', 'revoked', 'grant_revoked')) not valid;
alter table "better_supabase"."support_sessions" validate constraint support_sessions_ended_by_check;
do $$ begin drop function if exists "better_supabase"."start_support_session"(uuid, text, interval, boolean, jsonb, uuid, uuid); exception when dependent_objects_still_exist then null; end $$;

do $$ begin drop function if exists "better_supabase"."support_target_claims"(uuid); exception when dependent_objects_still_exist then null; end $$;

do $$ begin drop function if exists "better_supabase"."apply_support_grant_end"(text); exception when dependent_objects_still_exist then null; end $$;

