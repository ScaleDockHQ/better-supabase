-- Columns the blocks add to large_app.audit_logs, declared in your schema.
-- better-supabase upgrade never rewrites this file.

alter table "large_app"."audit_logs" add column if not exists "actor_label" text;
alter table "large_app"."audit_logs" add column if not exists "tenant_label" text;
alter table "large_app"."audit_logs" add column if not exists "target_label" text;
