-- Columns the blocks add to large_app.notification_preferences, declared in your schema.
-- better-supabase upgrade never rewrites this file.

alter table "large_app"."notification_preferences" add column if not exists "cadence" text not null default 'immediate' check ("cadence" in ('immediate', 'daily', 'weekly', 'off'));
