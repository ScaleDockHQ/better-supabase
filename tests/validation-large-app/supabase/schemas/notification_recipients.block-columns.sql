-- Columns the blocks add to large_app.notification_recipients, declared in your schema.
-- better-supabase upgrade never rewrites this file.

alter table "large_app"."notification_recipients" add column if not exists "resolution" jsonb;
