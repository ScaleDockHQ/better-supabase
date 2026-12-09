-- Columns the blocks add to large_app.share_links, declared in your schema.
-- better-supabase upgrade never rewrites this file.

alter table "large_app"."share_links" add column if not exists "use_count" integer not null default 0;
alter table "large_app"."share_links" add column if not exists "last_used_at" timestamptz;
alter table "large_app"."share_links" add column if not exists "password_hash" text;
alter table "large_app"."share_links" add column if not exists "download_allowed" boolean not null default true;
