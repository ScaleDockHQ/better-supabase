-- Columns the blocks add to large_app.reminders, declared in your schema.
-- better-supabase upgrade never rewrites this file.

alter table "large_app"."reminders" add column if not exists "remind_at" timestamptz;
