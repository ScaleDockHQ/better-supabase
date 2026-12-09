-- Columns the blocks add to large_app.notification_events, declared in your schema.
-- better-supabase upgrade never rewrites this file.

alter table "large_app"."notification_events" add column if not exists "actions" jsonb;
