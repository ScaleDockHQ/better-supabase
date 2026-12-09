-- Columns the blocks add to large_app.field_definitions, declared in your schema.
-- better-supabase upgrade never rewrites this file.

alter table "large_app"."field_definitions" add column if not exists "encrypted" boolean not null default false;
alter table "large_app"."field_definitions" add column if not exists "pack" text;
alter table "large_app"."field_definitions" add column if not exists "pack_version" integer;
