-- ==== alone: schema supabase/schemas/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block content@3 managed
-- @bsb-hash sha256:df5c0f87e22e0484ebe010a8d997c96072ec9b497a4836218bc241a7f11e5347
-- Typed, localized content entries per organization, such as pages and posts, with a slug unique per type and locale. Entries are drafted, scheduled and published, optionally through approvals, and anyone can read published entries.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Content entries per organization: typed, localized pages and posts with a
-- slug, drafted, scheduled and published, readable by anyone once published.
create table "better_supabase"."content_entries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- One of options.types and options.locales; the functions check both.
  "type" text not null,
  "locale" text not null,
  "slug" text not null constraint bsb_content_entries_slug_check check (length("slug") <= 200 and "slug" ~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$'),
  "title" text not null constraint bsb_content_entries_title_check check (length("title") >= 1 and length("title") <= 300),
  "summary" text constraint bsb_content_entries_summary_check check ("summary" is null or length("summary") <= 2000),
  "body" jsonb not null default '{}'::jsonb constraint bsb_content_entries_body_check check (jsonb_typeof("body") in ('object', 'array')),
  "status" text not null default 'draft' constraint bsb_content_entries_status_check check ("status" in ('draft', 'scheduled', 'published', 'archived')),
  "publish_at" timestamptz,
  "published_at" timestamptz,
  "author_id" uuid references auth.users (id) on delete set null,
  -- Entries in one group translate each other, one per locale.
  "translation_group_id" uuid not null default gen_random_uuid(),
  "cover_attachment_id" uuid,
  -- The latest publish request, when options.requireApproval is on.
  "approval_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "type", "locale", "slug"),
  unique ("tenant_id", "translation_group_id", "locale"),
  constraint bsb_content_entries_check check ("status" <> 'scheduled' or "publish_at" is not null),
  constraint bsb_content_entries_check1 check ("status" <> 'published' or "published_at" is not null)
);
create index "content_entries_published_idx" on "better_supabase"."content_entries" ("tenant_id", "type", "locale", "published_at" desc, "id" desc) where "status" = 'published';
create index "content_entries_due_idx" on "better_supabase"."content_entries" ("publish_at") where "status" = 'scheduled';
create index "content_entries_updated_idx" on "better_supabase"."content_entries" ("tenant_id", "updated_at" desc);
create index "content_entries_author_idx" on "better_supabase"."content_entries" ("author_id");
-- What a model wrote: the model and the time, and the person who reviewed the
-- text since its last change, if anyone did.
alter table "better_supabase"."content_entries"
  add column "ai_model" text constraint bsb_content_entries_ai_model_check check (length("ai_model") >= 1 and length("ai_model") <= 200),
  add column "ai_generated_at" timestamptz,
  add column "ai_reviewed_by" uuid references auth.users (id) on delete set null,
  add column "ai_reviewed_at" timestamptz;
alter table "better_supabase"."content_entries" add constraint "bsb_content_entries_ai_origin_check"
  check (("ai_model" is null) = ("ai_generated_at" is null) and ("ai_reviewed_at" is null or "ai_model" is not null) and ("ai_reviewed_by" is null or "ai_reviewed_at" is not null));
create index "content_entries_ai_reviewed_by_idx" on "better_supabase"."content_entries" ("ai_reviewed_by") where "ai_reviewed_by" is not null;

create index "content_entries_cover_idx" on "better_supabase"."content_entries" ("cover_attachment_id");

alter table "better_supabase"."content_entries" enable row level security;
revoke all on "better_supabase"."content_entries" from public, anon, authenticated;
grant select on "better_supabase"."content_entries" to authenticated;
grant all on "better_supabase"."content_entries" to service_role;
create policy bsb_content_entries_read on "better_supabase"."content_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('content.read'))));
alter table "better_supabase"."content_entries" add constraint "bsb_content_entries_locale"
  check ("locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$');
-- An entry the caller writes: attrs is { type, locale, slug, title, summary,
-- body, coverAttachmentId, translationOf, aiOrigin }. It starts as a draft.
-- translationOf names an entry of the same type whose translation group it
-- joins; aiOrigin { model, generatedAt, reviewed } says a model wrote it.
create or replace function "better_supabase"."create_content_entry"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_source "better_supabase"."content_entries";
  v_type text := create_content_entry.attrs ->> 'type';
  v_locale text := coalesce(nullif(create_content_entry.attrs ->> 'locale', ''), 'en');
  v_slug text := lower(trim(create_content_entry.attrs ->> 'slug'));
  v_title text := trim(create_content_entry.attrs ->> 'title');
  v_summary text := nullif(trim(create_content_entry.attrs ->> 'summary'), '');
  v_body jsonb := coalesce(create_content_entry.attrs -> 'body', '{}'::jsonb);
  v_cover uuid := nullif(create_content_entry.attrs ->> 'coverAttachmentId', '')::uuid;
  v_group uuid := gen_random_uuid();
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_content_entry.tenant is not null and coalesce(better_supabase.can('tenant', create_content_entry.tenant, 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_type is null or not (v_type = any (array['page', 'post']::text[])) then
    raise exception 'the type is not one of options.types' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  -- BCP 47 tags compare without case (RFC 5646 2.1.1); the entry keeps the
  -- spelling of options.locales.
  v_locale := (select l from unnest(array['en']::text[]) l where lower(l) = lower(v_locale) limit 1);
  if v_locale is null then
    raise exception 'the locale is not one of options.locales' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null then
    raise exception 'a cover image needs the attachments block' using errcode = '0A000', hint = 'CONTENT_MEDIA_UNSUPPORTED';
  end if;
  v_ai_origin := create_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (false)
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if nullif(create_content_entry.attrs ->> 'translationOf', '') is not null then
    select * into v_source from "better_supabase"."content_entries" x
    where x."id" = (create_content_entry.attrs ->> 'translationOf')::uuid
      and x."tenant_id" = create_content_entry.tenant;
    if not found then
      raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
    end if;
    if v_source."type" <> v_type then
      raise exception 'a translation has the type of the entry it translates' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    v_group := v_source."translation_group_id";
    if exists (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = create_content_entry.tenant and x."translation_group_id" = v_group and x."locale" = v_locale
    ) then
      raise exception 'the entry already has a translation in this locale' using errcode = '23505', hint = 'CONTENT_TRANSLATION_EXISTS';
    end if;
  end if;
  v_row."tenant_id" := create_content_entry.tenant;
  v_row."type" := v_type;
  v_row."locale" := v_locale;
  if exists (
    select 1 from "better_supabase"."content_entries" x
    where x."tenant_id" = v_row."tenant_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from null::uuid
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  insert into "better_supabase"."content_entries" ("tenant_id", "type", "locale", "slug", "title", "summary", "body", "cover_attachment_id", "translation_group_id", "author_id", "created_by", "ai_model", "ai_generated_at", "ai_reviewed_by", "ai_reviewed_at")
  values (create_content_entry.tenant, v_type, v_locale, v_slug, v_title, v_summary, v_body, v_cover, v_group, auth.uid(), auth.uid(), v_ai_model, v_ai_generated_at, v_ai_reviewed_by, v_ai_reviewed_at)
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."create_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Changes an entry's slug, title, summary, body, cover or AI origin. A change to
-- a draft withdraws its pending publish request, so the approver sees what goes
-- live. New text drops the review of generated text.
create or replace function "better_supabase"."update_content_entry"(entry_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_slug text;
  v_title text;
  v_summary text;
  v_body jsonb;
  v_cover uuid;
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = update_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  v_slug := case when update_content_entry.attrs ? 'slug' then lower(trim(update_content_entry.attrs ->> 'slug')) else v_row."slug" end;
  v_title := case when update_content_entry.attrs ? 'title' then trim(update_content_entry.attrs ->> 'title') else v_row."title" end;
  v_summary := case when update_content_entry.attrs ? 'summary' then nullif(trim(update_content_entry.attrs ->> 'summary'), '') else v_row."summary" end;
  v_body := case when update_content_entry.attrs ? 'body' then coalesce(update_content_entry.attrs -> 'body', '{}'::jsonb) else v_row."body" end;
  v_cover := case when update_content_entry.attrs ? 'coverAttachmentId' then nullif(update_content_entry.attrs ->> 'coverAttachmentId', '')::uuid else v_row."cover_attachment_id" end;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null then
    raise exception 'a cover image needs the attachments block' using errcode = '0A000', hint = 'CONTENT_MEDIA_UNSUPPORTED';
  end if;
  v_ai_origin := update_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (v_title is distinct from v_row."title" or v_summary is distinct from v_row."summary" or v_body is distinct from v_row."body")
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."content_entries" x
    where x."tenant_id" = v_row."tenant_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from v_row."id"
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  update "better_supabase"."content_entries" x set
    "slug" = v_slug,
    "title" = v_title,
    "summary" = v_summary,
    "body" = v_body,
    "cover_attachment_id" = v_cover,
    "ai_model" = v_ai_model,
    "ai_generated_at" = v_ai_generated_at,
    "ai_reviewed_by" = v_ai_reviewed_by,
    "ai_reviewed_at" = v_ai_reviewed_at,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."update_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Takes an entry down: archived entries leave the public reads. A draft needs
-- the write permission; a scheduled or published entry needs publish.
create or replace function "better_supabase"."archive_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = archive_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false)))
    or (v_row."status" in ('scheduled', 'published') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false)))) then
    raise exception 'not allowed to archive this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" = 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'archived',
    "publish_at" = null,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."archive_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_content_entry"(uuid) to authenticated, service_role;

-- Brings an archived entry back as a draft; publishing it again is a separate
-- step with its own permission.
create or replace function "better_supabase"."restore_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = restore_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false))) then
    raise exception 'not allowed to restore this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" <> 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'draft',
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."restore_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_content_entry"(uuid) to authenticated, service_role;

-- One entry with its translations, or null when there is none the caller reads.
create or replace function "better_supabase"."get_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = get_content_entry.entry_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('translations', (
    select coalesce(jsonb_agg(jsonb_build_object('id', t."id", 'locale', t."locale", 'slug', t."slug", 'status', t."status") order by t."locale"), '[]'::jsonb)
    from "better_supabase"."content_entries" t
    where t."tenant_id" = v_row."tenant_id" and t."translation_group_id" = v_row."translation_group_id" and t."id" <> v_row."id"
  ));
end;
$$;
revoke execute on function "better_supabase"."get_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."get_content_entry"(uuid) to authenticated, service_role;

-- The organization's entries, latest change first. filters is { type, locale,
-- status, translationGroupId (each a value or a list of them), search, sort,
-- direction, facet, count, limit (default 50, cap 200), after, paged,
-- total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_content_entries"(tenant uuid, filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_content_entries.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_content_entries.tenant is not null and coalesce(better_supabase.can('tenant', list_content_entries.tenant, 'content.read'), false))) then
    raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('type', 'locale', 'status') then
      raise exception 'facet is one of type, locale, status' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'type' then (x."type")::text when 'locale' then (x."locale")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'title', 'createdAt', 'publishedAt') then
    raise exception 'sort is one of updatedAt, title, createdAt, publishedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."title", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."title" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."title" <= (v_after ->> 0)::text
          and (
            (x."title" < (v_after ->> 0)::text)
            or (x."title" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."title" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (coalesce(x."published_at", '-infinity'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."published_at", '-infinity'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          coalesce(x."published_at", '-infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."published_at", '-infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."published_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."published_at", '-infinity'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_content_entries"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_content_entries"(uuid, jsonb) to authenticated, service_role;

-- Publishes an entry now: sets it live, records a frozen "published" version
-- when versions is installed and writes content_entry.published. Publish,
-- the approval and the scheduler call it; it isn't granted to anyone.
create or replace function "better_supabase"."content_entry_go_live"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = content_entry_go_live.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_content_entry_publish"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using v_row."id", v_row."tenant_id";
    end if;
  end;
  update "better_supabase"."content_entries" x set
    "status" = 'published',
    "published_at" = now(),
    "publish_at" = null,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_content_entry_publish"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."content_entry_go_live"(uuid) from public, anon, authenticated;

-- Publishes an entry now. With options.requireApproval a writer's call opens
-- a publish request instead, and the entry goes live once it is approved.
create or replace function "better_supabase"."publish_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_request jsonb;
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = publish_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if v_row."status" = 'published' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
      raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  return "better_supabase"."content_entry_go_live"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."publish_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."publish_content_entry"(uuid) to authenticated, service_role;

-- Schedules an entry to go live at a future time; null unschedules it. With
-- options.requireApproval a writer's call opens a publish request, and the
-- entry is scheduled (or published, once the time has passed) when approved.
create or replace function "better_supabase"."schedule_content_entry"(entry_id uuid, at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_request jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = schedule_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if schedule_content_entry.at is null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false)))
      or (v_row."status" = 'scheduled' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false)))) then
      raise exception 'not allowed to unschedule this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    if v_row."status" not in ('draft', 'scheduled') or v_row."publish_at" is null then
      raise exception 'the entry is not scheduled' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    update "better_supabase"."content_entries" x set
      "status" = 'draft',
      "publish_at" = null,
      "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  if v_row."status" = 'published' then
    raise exception 'the entry is already published; archive it before scheduling it again' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if schedule_content_entry.at <= now() then
    raise exception 'the publish time must be in the future' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'scheduled',
    "publish_at" = schedule_content_entry.at,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."schedule_content_entry"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."schedule_content_entry"(uuid, timestamptz) to authenticated, service_role;

-- Runs once a publish request is approved: schedules the entry when its time
-- is still ahead, and publishes it otherwise. Approvals calls it; it isn't
-- granted to anyone.
create or replace function "better_supabase"."content_entry_approved"(entry_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = content_entry_approved.entry_id for update;
  if not found or v_row."status" <> 'draft' or v_row."approval_id" is null then
    return;
  end if;
  if v_row."publish_at" is not null and v_row."publish_at" > now() then
    update "better_supabase"."content_entries" x set "status" = 'scheduled', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    perform "better_supabase"."content_entry_go_live"(v_row."id");
  end if;
end;
$$;
revoke execute on function "better_supabase"."content_entry_approved"(uuid) from public, anon, authenticated;

-- Publishes the scheduled entries whose time has come, at most 500 a call,
-- and returns how many. The content block's publish timer calls it.
create or replace function "better_supabase"."publish_due_content_entries"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role publishes due entries' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  for v_id in
    select x."id" from "better_supabase"."content_entries" x
    where x."status" = 'scheduled' and x."publish_at" <= now()
    order by x."publish_at"
    limit 500
    for update skip locked
  loop
    perform "better_supabase"."content_entry_go_live"(v_id);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."publish_due_content_entries"() from public, anon, authenticated;
grant execute on function "better_supabase"."publish_due_content_entries"() to service_role;

-- A published entry by type, slug and locale, or null. A slug the locale
-- lacks falls back to the default locale. Each entry lists its published
-- translations.
create or replace function "better_supabase"."public_content_entry"(tenant uuid, type text, slug text, locale text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_locale text := coalesce(nullif(public_content_entry.locale, ''), 'en');
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x
  where x."tenant_id" = public_content_entry.tenant
    and x."type" = public_content_entry.type
    and x."slug" = public_content_entry.slug
    and x."locale" in (v_locale, 'en')
    and x."status" = 'published' and x."published_at" <= now()
  order by (x."locale" = v_locale) desc
  limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'coverAttachmentId', v_row."cover_attachment_id", 'translationGroupId', v_row."translation_group_id", 'publishedAt', v_row."published_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', v_row."ai_generated_at", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object(
    'body', v_row."body",
    'translations', (
      select coalesce(jsonb_agg(jsonb_build_object('locale', t."locale", 'slug', t."slug") order by t."locale"), '[]'::jsonb)
      from "better_supabase"."content_entries" t
      where t."tenant_id" = v_row."tenant_id" and t."translation_group_id" = v_row."translation_group_id"
        and t."id" <> v_row."id" and t."status" = 'published' and t."published_at" <= now()
    )
  );
end;
$$;
revoke all on function "better_supabase"."public_content_entry"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."public_content_entry"(uuid, text, text, text) to anon, authenticated, service_role;

-- Published entries of a type (all types when null) in a locale (the default
-- when null), newest first, without their bodies. page_size is 1 to 100
-- (default 20); before and before_id (the last entry's publishedAt and id)
-- page back.

create or replace function "better_supabase"."public_content_entries"(tenant uuid, type text default null, locale text default null, page_size integer default 20, before timestamptz default null, before_id uuid default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(q.item order by q.published desc, q.id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'coverAttachmentId', x."cover_attachment_id", 'translationGroupId', x."translation_group_id", 'publishedAt', x."published_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', x."ai_generated_at", 'reviewedAt', x."ai_reviewed_at")) end) as item, x."published_at" as published, x."id" as id
    from "better_supabase"."content_entries" x
    where x."tenant_id" = public_content_entries.tenant
      and (public_content_entries.type is null or x."type" = public_content_entries.type)
      and x."locale" = coalesce(nullif(public_content_entries.locale, ''), 'en')
      and x."status" = 'published' and x."published_at" <= now()
      and (public_content_entries.before is null or (x."published_at", x."id") < (public_content_entries.before, coalesce(public_content_entries.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."published_at" desc, x."id" desc
    limit least(greatest(coalesce(public_content_entries.page_size, 20), 1), 100)
  ) q
$$;
revoke all on function "better_supabase"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."content_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('content.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."content_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."content_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."content_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."content_entries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block-data content
-- @bsb-hash sha256:9e4b04eee91188d93428de0eb8cf0821f7e044e4c04ea7a6ee57c72ff277143e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('content', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block content@3 managed
-- @bsb-hash sha256:683704a68fdb887746787e5e86b737018d1291dc511911bdf98f8894b5cb7f70
-- Typed, localized content entries per organization, such as pages and posts, with a slug unique per type and locale. Entries are drafted, scheduled and published, optionally through approvals, and anyone can read published entries.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Content entries per organization: typed, localized pages and posts with a
-- slug, drafted, scheduled and published, readable by anyone once published.
create table "better_supabase"."content_entries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- One of options.types and options.locales; the functions check both.
  "type" text not null,
  "locale" text not null,
  "slug" text not null constraint bsb_content_entries_slug_check check (length("slug") <= 200 and "slug" ~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$'),
  "title" text not null constraint bsb_content_entries_title_check check (length("title") >= 1 and length("title") <= 300),
  "summary" text constraint bsb_content_entries_summary_check check ("summary" is null or length("summary") <= 2000),
  "body" jsonb not null default '{}'::jsonb constraint bsb_content_entries_body_check check (jsonb_typeof("body") in ('object', 'array')),
  "status" text not null default 'draft' constraint bsb_content_entries_status_check check ("status" in ('draft', 'scheduled', 'published', 'archived')),
  "publish_at" timestamptz,
  "published_at" timestamptz,
  "author_id" uuid references auth.users (id) on delete set null,
  -- Entries in one group translate each other, one per locale.
  "translation_group_id" uuid not null default gen_random_uuid(),
  "cover_attachment_id" uuid references "better_supabase"."attachments" ("id") on delete set null,
  -- The latest publish request, when options.requireApproval is on.
  "approval_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "type", "locale", "slug"),
  unique ("tenant_id", "translation_group_id", "locale"),
  constraint bsb_content_entries_check check ("status" <> 'scheduled' or "publish_at" is not null),
  constraint bsb_content_entries_check1 check ("status" <> 'published' or "published_at" is not null)
);
create index "content_entries_published_idx" on "better_supabase"."content_entries" ("tenant_id", "type", "locale", "published_at" desc, "id" desc) where "status" = 'published';
create index "content_entries_due_idx" on "better_supabase"."content_entries" ("publish_at") where "status" = 'scheduled';
create index "content_entries_updated_idx" on "better_supabase"."content_entries" ("tenant_id", "updated_at" desc);
create index "content_entries_author_idx" on "better_supabase"."content_entries" ("author_id");
-- What a model wrote: the model and the time, and the person who reviewed the
-- text since its last change, if anyone did.
alter table "better_supabase"."content_entries"
  add column "ai_model" text constraint bsb_content_entries_ai_model_check check (length("ai_model") >= 1 and length("ai_model") <= 200),
  add column "ai_generated_at" timestamptz,
  add column "ai_reviewed_by" uuid references auth.users (id) on delete set null,
  add column "ai_reviewed_at" timestamptz;
alter table "better_supabase"."content_entries" add constraint "bsb_content_entries_ai_origin_check"
  check (("ai_model" is null) = ("ai_generated_at" is null) and ("ai_reviewed_at" is null or "ai_model" is not null) and ("ai_reviewed_by" is null or "ai_reviewed_at" is not null));
create index "content_entries_ai_reviewed_by_idx" on "better_supabase"."content_entries" ("ai_reviewed_by") where "ai_reviewed_by" is not null;

create index "content_entries_cover_idx" on "better_supabase"."content_entries" ("cover_attachment_id");

alter table "better_supabase"."content_entries" enable row level security;
revoke all on "better_supabase"."content_entries" from public, anon, authenticated;
grant select on "better_supabase"."content_entries" to authenticated;
grant all on "better_supabase"."content_entries" to service_role;
create policy bsb_content_entries_read on "better_supabase"."content_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('content.read'))));
alter table "better_supabase"."content_entries" add constraint "bsb_content_entries_locale"
  check ("locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$');
-- An entry the caller writes: attrs is { type, locale, slug, title, summary,
-- body, coverAttachmentId, translationOf, aiOrigin }. It starts as a draft.
-- translationOf names an entry of the same type whose translation group it
-- joins; aiOrigin { model, generatedAt, reviewed } says a model wrote it.
create or replace function "better_supabase"."create_content_entry"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_source "better_supabase"."content_entries";
  v_type text := create_content_entry.attrs ->> 'type';
  v_locale text := coalesce(nullif(create_content_entry.attrs ->> 'locale', ''), 'en');
  v_slug text := lower(trim(create_content_entry.attrs ->> 'slug'));
  v_title text := trim(create_content_entry.attrs ->> 'title');
  v_summary text := nullif(trim(create_content_entry.attrs ->> 'summary'), '');
  v_body jsonb := coalesce(create_content_entry.attrs -> 'body', '{}'::jsonb);
  v_cover uuid := nullif(create_content_entry.attrs ->> 'coverAttachmentId', '')::uuid;
  v_group uuid := gen_random_uuid();
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_content_entry.tenant is not null and coalesce(better_supabase.can('tenant', create_content_entry.tenant, 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_type is null or not (v_type = any (array['page', 'post']::text[])) then
    raise exception 'the type is not one of options.types' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  -- BCP 47 tags compare without case (RFC 5646 2.1.1); the entry keeps the
  -- spelling of options.locales.
  v_locale := (select l from unnest(array['en']::text[]) l where lower(l) = lower(v_locale) limit 1);
  if v_locale is null then
    raise exception 'the locale is not one of options.locales' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null and not exists (
    select 1 from "better_supabase"."attachments" a
    where a."id" = v_cover and a."tenant_id" = create_content_entry.tenant
  ) then
    raise exception 'the cover image is not an attachment of this organization' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  v_ai_origin := create_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (false)
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if nullif(create_content_entry.attrs ->> 'translationOf', '') is not null then
    select * into v_source from "better_supabase"."content_entries" x
    where x."id" = (create_content_entry.attrs ->> 'translationOf')::uuid
      and x."tenant_id" = create_content_entry.tenant;
    if not found then
      raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
    end if;
    if v_source."type" <> v_type then
      raise exception 'a translation has the type of the entry it translates' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    v_group := v_source."translation_group_id";
    if exists (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = create_content_entry.tenant and x."translation_group_id" = v_group and x."locale" = v_locale
    ) then
      raise exception 'the entry already has a translation in this locale' using errcode = '23505', hint = 'CONTENT_TRANSLATION_EXISTS';
    end if;
  end if;
  v_row."tenant_id" := create_content_entry.tenant;
  v_row."type" := v_type;
  v_row."locale" := v_locale;
  if exists (
    select 1 from "better_supabase"."content_entries" x
    where x."tenant_id" = v_row."tenant_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from null::uuid
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  insert into "better_supabase"."content_entries" ("tenant_id", "type", "locale", "slug", "title", "summary", "body", "cover_attachment_id", "translation_group_id", "author_id", "created_by", "ai_model", "ai_generated_at", "ai_reviewed_by", "ai_reviewed_at")
  values (create_content_entry.tenant, v_type, v_locale, v_slug, v_title, v_summary, v_body, v_cover, v_group, auth.uid(), auth.uid(), v_ai_model, v_ai_generated_at, v_ai_reviewed_by, v_ai_reviewed_at)
  returning * into v_row;
  perform "better_supabase".emit_event(
    'content_entry.created',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"),
    'content-entries/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/content'
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."create_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Changes an entry's slug, title, summary, body, cover or AI origin. A change to
-- a draft withdraws its pending publish request, so the approver sees what goes
-- live. New text drops the review of generated text.
create or replace function "better_supabase"."update_content_entry"(entry_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_slug text;
  v_title text;
  v_summary text;
  v_body jsonb;
  v_cover uuid;
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = update_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  v_slug := case when update_content_entry.attrs ? 'slug' then lower(trim(update_content_entry.attrs ->> 'slug')) else v_row."slug" end;
  v_title := case when update_content_entry.attrs ? 'title' then trim(update_content_entry.attrs ->> 'title') else v_row."title" end;
  v_summary := case when update_content_entry.attrs ? 'summary' then nullif(trim(update_content_entry.attrs ->> 'summary'), '') else v_row."summary" end;
  v_body := case when update_content_entry.attrs ? 'body' then coalesce(update_content_entry.attrs -> 'body', '{}'::jsonb) else v_row."body" end;
  v_cover := case when update_content_entry.attrs ? 'coverAttachmentId' then nullif(update_content_entry.attrs ->> 'coverAttachmentId', '')::uuid else v_row."cover_attachment_id" end;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null and not exists (
    select 1 from "better_supabase"."attachments" a
    where a."id" = v_cover and a."tenant_id" = v_row."tenant_id"
  ) then
    raise exception 'the cover image is not an attachment of this organization' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  v_ai_origin := update_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (v_title is distinct from v_row."title" or v_summary is distinct from v_row."summary" or v_body is distinct from v_row."body")
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."content_entries" x
    where x."tenant_id" = v_row."tenant_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from v_row."id"
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  if v_row."status" = 'draft' and v_row."approval_id" is not null then
    update "better_supabase"."approval_requests" r set "status" = 'cancelled', "decided_at" = now()
    where r."id" = v_row."approval_id" and r."status" = 'pending';
  end if;
  update "better_supabase"."content_entries" x set
    "slug" = v_slug,
    "title" = v_title,
    "summary" = v_summary,
    "body" = v_body,
    "cover_attachment_id" = v_cover,
    "ai_model" = v_ai_model,
    "ai_generated_at" = v_ai_generated_at,
    "ai_reviewed_by" = v_ai_reviewed_by,
    "ai_reviewed_at" = v_ai_reviewed_at,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase"."version_insert"(v_row."tenant_id", 'content_entry', v_row."id"::text,
    jsonb_build_object('title', v_row."title", 'slug', v_row."slug", 'summary', v_row."summary", 'body', v_row."body", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end),
    null, null, 'auto', false, auth.uid());
  perform "better_supabase".emit_event(
    'content_entry.updated',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"),
    'content-entries/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/content'
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."update_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Takes an entry down: archived entries leave the public reads. A draft needs
-- the write permission; a scheduled or published entry needs publish.
create or replace function "better_supabase"."archive_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = archive_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false)))
    or (v_row."status" in ('scheduled', 'published') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false)))) then
    raise exception 'not allowed to archive this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" = 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  if v_row."status" = 'draft' and v_row."approval_id" is not null then
    update "better_supabase"."approval_requests" r set "status" = 'cancelled', "decided_at" = now()
    where r."id" = v_row."approval_id" and r."status" = 'pending';
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'archived',
    "publish_at" = null,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'content_entry.archived',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"),
    'content-entries/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/content'
  );
  perform better_supabase.audit_event(
    event_type => 'content_entry.archived',
    category => 'data',
    target_type => 'content_entry',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'archived a content entry',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."archive_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_content_entry"(uuid) to authenticated, service_role;

-- Brings an archived entry back as a draft; publishing it again is a separate
-- step with its own permission.
create or replace function "better_supabase"."restore_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = restore_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false))) then
    raise exception 'not allowed to restore this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" <> 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'draft',
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'content_entry.restored',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"),
    'content-entries/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/content'
  );
  perform better_supabase.audit_event(
    event_type => 'content_entry.restored',
    category => 'data',
    target_type => 'content_entry',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'restored a content entry',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."restore_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_content_entry"(uuid) to authenticated, service_role;

-- One entry with its translations, or null when there is none the caller reads.
create or replace function "better_supabase"."get_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = get_content_entry.entry_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('translations', (
    select coalesce(jsonb_agg(jsonb_build_object('id', t."id", 'locale', t."locale", 'slug', t."slug", 'status', t."status") order by t."locale"), '[]'::jsonb)
    from "better_supabase"."content_entries" t
    where t."tenant_id" = v_row."tenant_id" and t."translation_group_id" = v_row."translation_group_id" and t."id" <> v_row."id"
  ));
end;
$$;
revoke execute on function "better_supabase"."get_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."get_content_entry"(uuid) to authenticated, service_role;

-- The organization's entries, latest change first. filters is { type, locale,
-- status, translationGroupId (each a value or a list of them), search, sort,
-- direction, facet, count, limit (default 50, cap 200), after, paged,
-- total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_content_entries"(tenant uuid, filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_content_entries.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_content_entries.tenant is not null and coalesce(better_supabase.can('tenant', list_content_entries.tenant, 'content.read'), false))) then
    raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('type', 'locale', 'status') then
      raise exception 'facet is one of type, locale, status' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'type' then (x."type")::text when 'locale' then (x."locale")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'title', 'createdAt', 'publishedAt') then
    raise exception 'sort is one of updatedAt, title, createdAt, publishedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = x."approval_id"), 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = x."approval_id"), 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = x."approval_id"), 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = x."approval_id"), 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = x."approval_id"), 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."title", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."title" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = x."approval_id"), 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."title" <= (v_after ->> 0)::text
          and (
            (x."title" < (v_after ->> 0)::text)
            or (x."title" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."title" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = x."approval_id"), 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = x."approval_id"), 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = x."approval_id"), 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (coalesce(x."published_at", '-infinity'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."published_at", '-infinity'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = x."approval_id"), 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          coalesce(x."published_at", '-infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."published_at", '-infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."published_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."published_at", '-infinity'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_content_entries"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_content_entries"(uuid, jsonb) to authenticated, service_role;

-- Publishes an entry now: sets it live, records a frozen "published" version
-- when versions is installed and writes content_entry.published. Publish,
-- the approval and the scheduler call it; it isn't granted to anyone.
create or replace function "better_supabase"."content_entry_go_live"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = content_entry_go_live.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_content_entry_publish"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using v_row."id", v_row."tenant_id";
    end if;
  end;
  update "better_supabase"."content_entries" x set
    "status" = 'published',
    "published_at" = now(),
    "publish_at" = null,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase"."version_insert"(v_row."tenant_id", 'content_entry', v_row."id"::text,
    jsonb_build_object('title', v_row."title", 'slug', v_row."slug", 'summary', v_row."summary", 'body', v_row."body", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end),
    null, 'published', 'manual', true, auth.uid());
  perform "better_supabase".emit_event(
    'content_entry.published',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"),
    'content-entries/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/content'
  );
  perform better_supabase.audit_event(
    event_type => 'content_entry.published',
    category => 'data',
    target_type => 'content_entry',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'published a content entry',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id")
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_content_entry_publish"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."content_entry_go_live"(uuid) from public, anon, authenticated;

-- Publishes an entry now. With options.requireApproval a writer's call opens
-- a publish request instead, and the entry goes live once it is approved.
create or replace function "better_supabase"."publish_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_request jsonb;
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = publish_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if v_row."status" = 'published' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
      raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  return "better_supabase"."content_entry_go_live"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."publish_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."publish_content_entry"(uuid) to authenticated, service_role;

-- Schedules an entry to go live at a future time; null unschedules it. With
-- options.requireApproval a writer's call opens a publish request, and the
-- entry is scheduled (or published, once the time has passed) when approved.
create or replace function "better_supabase"."schedule_content_entry"(entry_id uuid, at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_request jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = schedule_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if schedule_content_entry.at is null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false)))
      or (v_row."status" = 'scheduled' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false)))) then
      raise exception 'not allowed to unschedule this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    if v_row."status" not in ('draft', 'scheduled') or v_row."publish_at" is null then
      raise exception 'the entry is not scheduled' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  if v_row."status" = 'draft' and v_row."approval_id" is not null then
    update "better_supabase"."approval_requests" r set "status" = 'cancelled', "decided_at" = now()
    where r."id" = v_row."approval_id" and r."status" = 'pending';
  end if;
    update "better_supabase"."content_entries" x set
      "status" = 'draft',
      "publish_at" = null,
      "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    perform "better_supabase".emit_event(
    'content_entry.unscheduled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"),
    'content-entries/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/content'
  );
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  if v_row."status" = 'published' then
    raise exception 'the entry is already published; archive it before scheduling it again' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if schedule_content_entry.at <= now() then
    raise exception 'the publish time must be in the future' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'scheduled',
    "publish_at" = schedule_content_entry.at,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event(
    'content_entry.scheduled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"),
    'content-entries/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/content'
  );
  perform better_supabase.audit_event(
    event_type => 'content_entry.scheduled',
    category => 'data',
    target_type => 'content_entry',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'scheduled a content entry',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."schedule_content_entry"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."schedule_content_entry"(uuid, timestamptz) to authenticated, service_role;

-- Runs once a publish request is approved: schedules the entry when its time
-- is still ahead, and publishes it otherwise. Approvals calls it; it isn't
-- granted to anyone.
create or replace function "better_supabase"."content_entry_approved"(entry_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = content_entry_approved.entry_id for update;
  if not found or v_row."status" <> 'draft' or v_row."approval_id" is null then
    return;
  end if;
  if v_row."publish_at" is not null and v_row."publish_at" > now() then
    update "better_supabase"."content_entries" x set "status" = 'scheduled', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    perform "better_supabase".emit_event(
    'content_entry.scheduled',
    jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"),
    'content-entries/' || v_row."id"::text,
    (v_row."tenant_id")::text,
    null,
    'better-supabase/content'
  );
  perform better_supabase.audit_event(
    event_type => 'content_entry.scheduled',
    category => 'data',
    target_type => 'content_entry',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'scheduled a content entry',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id")
  );
  else
    perform "better_supabase"."content_entry_go_live"(v_row."id");
  end if;
end;
$$;
revoke execute on function "better_supabase"."content_entry_approved"(uuid) from public, anon, authenticated;

-- Publishes the scheduled entries whose time has come, at most 500 a call,
-- and returns how many. The content block's publish timer calls it.
create or replace function "better_supabase"."publish_due_content_entries"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role publishes due entries' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  for v_id in
    select x."id" from "better_supabase"."content_entries" x
    where x."status" = 'scheduled' and x."publish_at" <= now()
    order by x."publish_at"
    limit 500
    for update skip locked
  loop
    perform "better_supabase"."content_entry_go_live"(v_id);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."publish_due_content_entries"() from public, anon, authenticated;
grant execute on function "better_supabase"."publish_due_content_entries"() to service_role;

-- A published entry by type, slug and locale, or null. A slug the locale
-- lacks falls back to the default locale. Each entry lists its published
-- translations.
create or replace function "better_supabase"."public_content_entry"(tenant uuid, type text, slug text, locale text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_locale text := coalesce(nullif(public_content_entry.locale, ''), 'en');
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x
  where x."tenant_id" = public_content_entry.tenant
    and x."type" = public_content_entry.type
    and x."slug" = public_content_entry.slug
    and x."locale" in (v_locale, 'en')
    and x."status" = 'published' and x."published_at" <= now()
  order by (x."locale" = v_locale) desc
  limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'coverAttachmentId', v_row."cover_attachment_id", 'translationGroupId', v_row."translation_group_id", 'publishedAt', v_row."published_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', v_row."ai_generated_at", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object(
    'body', v_row."body",
    'translations', (
      select coalesce(jsonb_agg(jsonb_build_object('locale', t."locale", 'slug', t."slug") order by t."locale"), '[]'::jsonb)
      from "better_supabase"."content_entries" t
      where t."tenant_id" = v_row."tenant_id" and t."translation_group_id" = v_row."translation_group_id"
        and t."id" <> v_row."id" and t."status" = 'published' and t."published_at" <= now()
    )
  );
end;
$$;
revoke all on function "better_supabase"."public_content_entry"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."public_content_entry"(uuid, text, text, text) to anon, authenticated, service_role;

-- Published entries of a type (all types when null) in a locale (the default
-- when null), newest first, without their bodies. page_size is 1 to 100
-- (default 20); before and before_id (the last entry's publishedAt and id)
-- page back.

create or replace function "better_supabase"."public_content_entries"(tenant uuid, type text default null, locale text default null, page_size integer default 20, before timestamptz default null, before_id uuid default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(q.item order by q.published desc, q.id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'coverAttachmentId', x."cover_attachment_id", 'translationGroupId', x."translation_group_id", 'publishedAt', x."published_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', x."ai_generated_at", 'reviewedAt', x."ai_reviewed_at")) end) as item, x."published_at" as published, x."id" as id
    from "better_supabase"."content_entries" x
    where x."tenant_id" = public_content_entries.tenant
      and (public_content_entries.type is null or x."type" = public_content_entries.type)
      and x."locale" = coalesce(nullif(public_content_entries.locale, ''), 'en')
      and x."status" = 'published' and x."published_at" <= now()
      and (public_content_entries.before is null or (x."published_at", x."id") < (public_content_entries.before, coalesce(public_content_entries.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."published_at" desc, x."id" desc
    limit least(greatest(coalesce(public_content_entries.page_size, 20), 1), 100)
  ) q
$$;
revoke all on function "better_supabase"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."content_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('content.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."content_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."content_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."content_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."content_entries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.content_entries deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"content_entry","event_prefix":"content_entry"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block-data content
-- @bsb-hash sha256:9e4b04eee91188d93428de0eb8cf0821f7e044e4c04ea7a6ee57c72ff277143e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('content', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block content@3 managed
-- @bsb-hash sha256:02d8c25c79cd56ef62175370bb8b9a9ec37ea988ec997e76f382ac1f4a540cc0
-- Typed, localized content entries per organization, such as pages and posts, with a slug unique per type and locale. Entries are drafted, scheduled and published, optionally through approvals, and anyone can read published entries.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Content entries per organization: typed, localized pages and posts with a
-- slug, drafted, scheduled and published, readable by anyone once published.
create table "app_private"."content_entries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- One of options.types and options.locales; the functions check both.
  "type" text not null,
  "locale" text not null,
  "slug" text not null constraint bsb_content_entries_slug_check check (length("slug") <= 200 and "slug" ~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$'),
  "title" text not null constraint bsb_content_entries_title_check check (length("title") >= 1 and length("title") <= 300),
  "summary" text constraint bsb_content_entries_summary_check check ("summary" is null or length("summary") <= 2000),
  "body" jsonb not null default '{}'::jsonb constraint bsb_content_entries_body_check check (jsonb_typeof("body") in ('object', 'array')),
  "status" text not null default 'draft' constraint bsb_content_entries_status_check check ("status" in ('draft', 'scheduled', 'published', 'archived')),
  "publish_at" timestamptz,
  "published_at" timestamptz,
  "author_id" uuid references auth.users (id) on delete set null,
  -- Entries in one group translate each other, one per locale.
  "translation_group_id" uuid not null default gen_random_uuid(),
  "cover_attachment_id" uuid,
  -- The latest publish request, when options.requireApproval is on.
  "approval_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "type", "locale", "slug"),
  unique ("tenant_id", "translation_group_id", "locale"),
  constraint bsb_content_entries_check check ("status" <> 'scheduled' or "publish_at" is not null),
  constraint bsb_content_entries_check1 check ("status" <> 'published' or "published_at" is not null)
);
create index "content_entries_published_idx" on "app_private"."content_entries" ("tenant_id", "type", "locale", "published_at" desc, "id" desc) where "status" = 'published';
create index "content_entries_due_idx" on "app_private"."content_entries" ("publish_at") where "status" = 'scheduled';
create index "content_entries_updated_idx" on "app_private"."content_entries" ("tenant_id", "updated_at" desc);
create index "content_entries_author_idx" on "app_private"."content_entries" ("author_id");
-- What a model wrote: the model and the time, and the person who reviewed the
-- text since its last change, if anyone did.
alter table "app_private"."content_entries"
  add column "ai_model" text constraint bsb_content_entries_ai_model_check check (length("ai_model") >= 1 and length("ai_model") <= 200),
  add column "ai_generated_at" timestamptz,
  add column "ai_reviewed_by" uuid references auth.users (id) on delete set null,
  add column "ai_reviewed_at" timestamptz;
alter table "app_private"."content_entries" add constraint "bsb_content_entries_ai_origin_check"
  check (("ai_model" is null) = ("ai_generated_at" is null) and ("ai_reviewed_at" is null or "ai_model" is not null) and ("ai_reviewed_by" is null or "ai_reviewed_at" is not null));
create index "content_entries_ai_reviewed_by_idx" on "app_private"."content_entries" ("ai_reviewed_by") where "ai_reviewed_by" is not null;

create index "content_entries_cover_idx" on "app_private"."content_entries" ("cover_attachment_id");

alter table "app_private"."content_entries" enable row level security;
revoke all on "app_private"."content_entries" from public, anon, authenticated;
grant select on "app_private"."content_entries" to authenticated;
grant all on "app_private"."content_entries" to service_role;
create policy bsb_content_entries_read on "app_private"."content_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('content.read'))));
alter table "app_private"."content_entries" add constraint "bsb_content_entries_locale"
  check ("locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$');
-- An entry the caller writes: attrs is { type, locale, slug, title, summary,
-- body, coverAttachmentId, translationOf, aiOrigin }. It starts as a draft.
-- translationOf names an entry of the same type whose translation group it
-- joins; aiOrigin { model, generatedAt, reviewed } says a model wrote it.
create or replace function "app_private"."create_content_entry"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."content_entries";
  v_source "app_private"."content_entries";
  v_type text := create_content_entry.attrs ->> 'type';
  v_locale text := coalesce(nullif(create_content_entry.attrs ->> 'locale', ''), 'en');
  v_slug text := lower(trim(create_content_entry.attrs ->> 'slug'));
  v_title text := trim(create_content_entry.attrs ->> 'title');
  v_summary text := nullif(trim(create_content_entry.attrs ->> 'summary'), '');
  v_body jsonb := coalesce(create_content_entry.attrs -> 'body', '{}'::jsonb);
  v_cover uuid := nullif(create_content_entry.attrs ->> 'coverAttachmentId', '')::uuid;
  v_group uuid := gen_random_uuid();
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_content_entry.tenant is not null and coalesce(better_supabase.can('tenant', create_content_entry.tenant, 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_type is null or not (v_type = any (array['page', 'post']::text[])) then
    raise exception 'the type is not one of options.types' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  -- BCP 47 tags compare without case (RFC 5646 2.1.1); the entry keeps the
  -- spelling of options.locales.
  v_locale := (select l from unnest(array['en']::text[]) l where lower(l) = lower(v_locale) limit 1);
  if v_locale is null then
    raise exception 'the locale is not one of options.locales' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null then
    raise exception 'a cover image needs the attachments block' using errcode = '0A000', hint = 'CONTENT_MEDIA_UNSUPPORTED';
  end if;
  v_ai_origin := create_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (false)
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if nullif(create_content_entry.attrs ->> 'translationOf', '') is not null then
    select * into v_source from "app_private"."content_entries" x
    where x."id" = (create_content_entry.attrs ->> 'translationOf')::uuid
      and x."tenant_id" = create_content_entry.tenant;
    if not found then
      raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
    end if;
    if v_source."type" <> v_type then
      raise exception 'a translation has the type of the entry it translates' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    v_group := v_source."translation_group_id";
    if exists (
      select 1 from "app_private"."content_entries" x
      where x."tenant_id" = create_content_entry.tenant and x."translation_group_id" = v_group and x."locale" = v_locale
    ) then
      raise exception 'the entry already has a translation in this locale' using errcode = '23505', hint = 'CONTENT_TRANSLATION_EXISTS';
    end if;
  end if;
  v_row."tenant_id" := create_content_entry.tenant;
  v_row."type" := v_type;
  v_row."locale" := v_locale;
  if exists (
    select 1 from "app_private"."content_entries" x
    where x."tenant_id" = v_row."tenant_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from null::uuid
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  insert into "app_private"."content_entries" ("tenant_id", "type", "locale", "slug", "title", "summary", "body", "cover_attachment_id", "translation_group_id", "author_id", "created_by", "ai_model", "ai_generated_at", "ai_reviewed_by", "ai_reviewed_at")
  values (create_content_entry.tenant, v_type, v_locale, v_slug, v_title, v_summary, v_body, v_cover, v_group, auth.uid(), auth.uid(), v_ai_model, v_ai_generated_at, v_ai_reviewed_by, v_ai_reviewed_at)
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "app_private"."create_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."create_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Changes an entry's slug, title, summary, body, cover or AI origin. A change to
-- a draft withdraws its pending publish request, so the approver sees what goes
-- live. New text drops the review of generated text.
create or replace function "app_private"."update_content_entry"(entry_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."content_entries";
  v_slug text;
  v_title text;
  v_summary text;
  v_body jsonb;
  v_cover uuid;
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."content_entries" x where x."id" = update_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  v_slug := case when update_content_entry.attrs ? 'slug' then lower(trim(update_content_entry.attrs ->> 'slug')) else v_row."slug" end;
  v_title := case when update_content_entry.attrs ? 'title' then trim(update_content_entry.attrs ->> 'title') else v_row."title" end;
  v_summary := case when update_content_entry.attrs ? 'summary' then nullif(trim(update_content_entry.attrs ->> 'summary'), '') else v_row."summary" end;
  v_body := case when update_content_entry.attrs ? 'body' then coalesce(update_content_entry.attrs -> 'body', '{}'::jsonb) else v_row."body" end;
  v_cover := case when update_content_entry.attrs ? 'coverAttachmentId' then nullif(update_content_entry.attrs ->> 'coverAttachmentId', '')::uuid else v_row."cover_attachment_id" end;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null then
    raise exception 'a cover image needs the attachments block' using errcode = '0A000', hint = 'CONTENT_MEDIA_UNSUPPORTED';
  end if;
  v_ai_origin := update_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (v_title is distinct from v_row."title" or v_summary is distinct from v_row."summary" or v_body is distinct from v_row."body")
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if exists (
    select 1 from "app_private"."content_entries" x
    where x."tenant_id" = v_row."tenant_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from v_row."id"
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  update "app_private"."content_entries" x set
    "slug" = v_slug,
    "title" = v_title,
    "summary" = v_summary,
    "body" = v_body,
    "cover_attachment_id" = v_cover,
    "ai_model" = v_ai_model,
    "ai_generated_at" = v_ai_generated_at,
    "ai_reviewed_by" = v_ai_reviewed_by,
    "ai_reviewed_at" = v_ai_reviewed_at,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "app_private"."update_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."update_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Takes an entry down: archived entries leave the public reads. A draft needs
-- the write permission; a scheduled or published entry needs publish.
create or replace function "app_private"."archive_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."content_entries" x where x."id" = archive_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false)))
    or (v_row."status" in ('scheduled', 'published') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false)))) then
    raise exception 'not allowed to archive this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" = 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "app_private"."content_entries" x set
    "status" = 'archived',
    "publish_at" = null,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "app_private"."archive_content_entry"(uuid) from public, anon;
grant execute on function "app_private"."archive_content_entry"(uuid) to authenticated, service_role;

-- Brings an archived entry back as a draft; publishing it again is a separate
-- step with its own permission.
create or replace function "app_private"."restore_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."content_entries" x where x."id" = restore_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false))) then
    raise exception 'not allowed to restore this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" <> 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "app_private"."content_entries" x set
    "status" = 'draft',
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "app_private"."restore_content_entry"(uuid) from public, anon;
grant execute on function "app_private"."restore_content_entry"(uuid) to authenticated, service_role;

-- One entry with its translations, or null when there is none the caller reads.
create or replace function "app_private"."get_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."content_entries";
begin
  select * into v_row from "app_private"."content_entries" x where x."id" = get_content_entry.entry_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('translations', (
    select coalesce(jsonb_agg(jsonb_build_object('id', t."id", 'locale', t."locale", 'slug', t."slug", 'status', t."status") order by t."locale"), '[]'::jsonb)
    from "app_private"."content_entries" t
    where t."tenant_id" = v_row."tenant_id" and t."translation_group_id" = v_row."translation_group_id" and t."id" <> v_row."id"
  ));
end;
$$;
revoke execute on function "app_private"."get_content_entry"(uuid) from public, anon;
grant execute on function "app_private"."get_content_entry"(uuid) to authenticated, service_role;

-- The organization's entries, latest change first. filters is { type, locale,
-- status, translationGroupId (each a value or a list of them), search, sort,
-- direction, facet, count, limit (default 50, cap 200), after, paged,
-- total, totalCap } (ADR 0749).
create or replace function "app_private"."list_content_entries"(tenant uuid, filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_content_entries.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_content_entries.tenant is not null and coalesce(better_supabase.can('tenant', list_content_entries.tenant, 'content.read'), false))) then
    raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('type', 'locale', 'status') then
      raise exception 'facet is one of type, locale, status' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'type' then (x."type")::text when 'locale' then (x."locale")::text when 'status' then (x."status")::text end) as v
      from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'title', 'createdAt', 'publishedAt') then
    raise exception 'sort is one of updatedAt, title, createdAt, publishedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."title", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."title" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."title" <= (v_after ->> 0)::text
          and (
            (x."title" < (v_after ->> 0)::text)
            or (x."title" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."title" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (coalesce(x."published_at", '-infinity'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."published_at", '-infinity'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          coalesce(x."published_at", '-infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."published_at", '-infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."published_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."published_at", '-infinity'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."list_content_entries"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."list_content_entries"(uuid, jsonb) to authenticated, service_role;

-- Publishes an entry now: sets it live, records a frozen "published" version
-- when versions is installed and writes content_entry.published. Publish,
-- the approval and the scheduler call it; it isn't granted to anyone.
create or replace function "app_private"."content_entry_go_live"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."content_entries";
begin
  select * into v_row from "app_private"."content_entries" x where x."id" = content_entry_go_live.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_content_entry_publish"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using v_row."id", v_row."tenant_id";
    end if;
  end;
  update "app_private"."content_entries" x set
    "status" = 'published',
    "published_at" = now(),
    "publish_at" = null,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_content_entry_publish"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "app_private"."content_entry_go_live"(uuid) from public, anon, authenticated;

-- Publishes an entry now. With options.requireApproval a writer's call opens
-- a publish request instead, and the entry goes live once it is approved.
create or replace function "app_private"."publish_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."content_entries";
  v_request jsonb;
begin
  select * into v_row from "app_private"."content_entries" x where x."id" = publish_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if v_row."status" = 'published' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
      raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  return "app_private"."content_entry_go_live"(v_row."id");
end;
$$;
revoke execute on function "app_private"."publish_content_entry"(uuid) from public, anon;
grant execute on function "app_private"."publish_content_entry"(uuid) to authenticated, service_role;

-- Schedules an entry to go live at a future time; null unschedules it. With
-- options.requireApproval a writer's call opens a publish request, and the
-- entry is scheduled (or published, once the time has passed) when approved.
create or replace function "app_private"."schedule_content_entry"(entry_id uuid, at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."content_entries";
  v_request jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."content_entries" x where x."id" = schedule_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if schedule_content_entry.at is null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false)))
      or (v_row."status" = 'scheduled' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false)))) then
      raise exception 'not allowed to unschedule this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    if v_row."status" not in ('draft', 'scheduled') or v_row."publish_at" is null then
      raise exception 'the entry is not scheduled' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    update "app_private"."content_entries" x set
      "status" = 'draft',
      "publish_at" = null,
      "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  if v_row."status" = 'published' then
    raise exception 'the entry is already published; archive it before scheduling it again' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if schedule_content_entry.at <= now() then
    raise exception 'the publish time must be in the future' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  update "app_private"."content_entries" x set
    "status" = 'scheduled',
    "publish_at" = schedule_content_entry.at,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "app_private"."schedule_content_entry"(uuid, timestamptz) from public, anon;
grant execute on function "app_private"."schedule_content_entry"(uuid, timestamptz) to authenticated, service_role;

-- Runs once a publish request is approved: schedules the entry when its time
-- is still ahead, and publishes it otherwise. Approvals calls it; it isn't
-- granted to anyone.
create or replace function "app_private"."content_entry_approved"(entry_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "app_private"."content_entries";
begin
  select * into v_row from "app_private"."content_entries" x where x."id" = content_entry_approved.entry_id for update;
  if not found or v_row."status" <> 'draft' or v_row."approval_id" is null then
    return;
  end if;
  if v_row."publish_at" is not null and v_row."publish_at" > now() then
    update "app_private"."content_entries" x set "status" = 'scheduled', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    perform "app_private"."content_entry_go_live"(v_row."id");
  end if;
end;
$$;
revoke execute on function "app_private"."content_entry_approved"(uuid) from public, anon, authenticated;

-- Publishes the scheduled entries whose time has come, at most 500 a call,
-- and returns how many. The content block's publish timer calls it.
create or replace function "app_private"."publish_due_content_entries"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role publishes due entries' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  for v_id in
    select x."id" from "app_private"."content_entries" x
    where x."status" = 'scheduled' and x."publish_at" <= now()
    order by x."publish_at"
    limit 500
    for update skip locked
  loop
    perform "app_private"."content_entry_go_live"(v_id);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "app_private"."publish_due_content_entries"() from public, anon, authenticated;
grant execute on function "app_private"."publish_due_content_entries"() to service_role;

-- A published entry by type, slug and locale, or null. A slug the locale
-- lacks falls back to the default locale. Each entry lists its published
-- translations.
create or replace function "app_private"."public_content_entry"(tenant uuid, type text, slug text, locale text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_locale text := coalesce(nullif(public_content_entry.locale, ''), 'en');
  v_row "app_private"."content_entries";
begin
  select * into v_row from "app_private"."content_entries" x
  where x."tenant_id" = public_content_entry.tenant
    and x."type" = public_content_entry.type
    and x."slug" = public_content_entry.slug
    and x."locale" in (v_locale, 'en')
    and x."status" = 'published' and x."published_at" <= now()
  order by (x."locale" = v_locale) desc
  limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'coverAttachmentId', v_row."cover_attachment_id", 'translationGroupId', v_row."translation_group_id", 'publishedAt', v_row."published_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', v_row."ai_generated_at", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object(
    'body', v_row."body",
    'translations', (
      select coalesce(jsonb_agg(jsonb_build_object('locale', t."locale", 'slug', t."slug") order by t."locale"), '[]'::jsonb)
      from "app_private"."content_entries" t
      where t."tenant_id" = v_row."tenant_id" and t."translation_group_id" = v_row."translation_group_id"
        and t."id" <> v_row."id" and t."status" = 'published' and t."published_at" <= now()
    )
  );
end;
$$;
revoke all on function "app_private"."public_content_entry"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "app_private"."public_content_entry"(uuid, text, text, text) to anon, authenticated, service_role;

-- Published entries of a type (all types when null) in a locale (the default
-- when null), newest first, without their bodies. page_size is 1 to 100
-- (default 20); before and before_id (the last entry's publishedAt and id)
-- page back.

create or replace function "app_private"."public_content_entries"(tenant uuid, type text default null, locale text default null, page_size integer default 20, before timestamptz default null, before_id uuid default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(q.item order by q.published desc, q.id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'coverAttachmentId', x."cover_attachment_id", 'translationGroupId', x."translation_group_id", 'publishedAt', x."published_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', x."ai_generated_at", 'reviewedAt', x."ai_reviewed_at")) end) as item, x."published_at" as published, x."id" as id
    from "app_private"."content_entries" x
    where x."tenant_id" = public_content_entries.tenant
      and (public_content_entries.type is null or x."type" = public_content_entries.type)
      and x."locale" = coalesce(nullif(public_content_entries.locale, ''), 'en')
      and x."status" = 'published' and x."published_at" <= now()
      and (public_content_entries.before is null or (x."published_at", x."id") < (public_content_entries.before, coalesce(public_content_entries.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."published_at" desc, x."id" desc
    limit least(greatest(coalesce(public_content_entries.page_size, 20), 1), 100)
  ) q
$$;
revoke all on function "app_private"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "app_private"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."content_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('content.read'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."content_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."content_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."content_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "app_private"."content_entries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block-data content
-- @bsb-hash sha256:9e4b04eee91188d93428de0eb8cf0821f7e044e4c04ea7a6ee57c72ff277143e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('content', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block content@3 managed
-- @bsb-hash sha256:4df47545f9e75744e34e3757545c50754fcefba0ca5a59b964af41412c02bdba
-- Typed, localized content entries per organization, such as pages and posts, with a slug unique per type and locale. Entries are drafted, scheduled and published, optionally through approvals, and anyone can read published entries.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Content entries per organization: typed, localized pages and posts with a
-- slug, drafted, scheduled and published, readable by anyone once published.
create table "better_supabase"."content_entries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  -- One of options.types and options.locales; the functions check both.
  "type" text not null,
  "locale" text not null,
  "slug" text not null constraint bsb_content_entries_slug_check check (length("slug") <= 200 and "slug" ~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$'),
  "title" text not null constraint bsb_content_entries_title_check check (length("title") >= 1 and length("title") <= 300),
  "summary" text constraint bsb_content_entries_summary_check check ("summary" is null or length("summary") <= 2000),
  "body" jsonb not null default '{}'::jsonb constraint bsb_content_entries_body_check check (jsonb_typeof("body") in ('object', 'array')),
  "status" text not null default 'draft' constraint bsb_content_entries_status_check check ("status" in ('draft', 'scheduled', 'published', 'archived')),
  "publish_at" timestamptz,
  "published_at" timestamptz,
  "author_id" uuid references auth.users (id) on delete set null,
  -- Entries in one group translate each other, one per locale.
  "translation_group_id" uuid not null default gen_random_uuid(),
  "cover_attachment_id" uuid,
  -- The latest publish request, when options.requireApproval is on.
  "approval_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "type", "locale", "slug"),
  unique ("tenant_id", "translation_group_id", "locale"),
  constraint bsb_content_entries_check check ("status" <> 'scheduled' or "publish_at" is not null),
  constraint bsb_content_entries_check1 check ("status" <> 'published' or "published_at" is not null)
);
create index "content_entries_published_idx" on "better_supabase"."content_entries" ("tenant_id", "type", "locale", "published_at" desc, "id" desc) where "status" = 'published';
create index "content_entries_due_idx" on "better_supabase"."content_entries" ("publish_at") where "status" = 'scheduled';
create index "content_entries_updated_idx" on "better_supabase"."content_entries" ("tenant_id", "updated_at" desc);
create index "content_entries_author_idx" on "better_supabase"."content_entries" ("author_id");
-- What a model wrote: the model and the time, and the person who reviewed the
-- text since its last change, if anyone did.
alter table "better_supabase"."content_entries"
  add column "ai_model" text constraint bsb_content_entries_ai_model_check check (length("ai_model") >= 1 and length("ai_model") <= 200),
  add column "ai_generated_at" timestamptz,
  add column "ai_reviewed_by" uuid references auth.users (id) on delete set null,
  add column "ai_reviewed_at" timestamptz;
alter table "better_supabase"."content_entries" add constraint "bsb_content_entries_ai_origin_check"
  check (("ai_model" is null) = ("ai_generated_at" is null) and ("ai_reviewed_at" is null or "ai_model" is not null) and ("ai_reviewed_by" is null or "ai_reviewed_at" is not null));
create index "content_entries_ai_reviewed_by_idx" on "better_supabase"."content_entries" ("ai_reviewed_by") where "ai_reviewed_by" is not null;

create index "content_entries_cover_idx" on "better_supabase"."content_entries" ("cover_attachment_id");

alter table "better_supabase"."content_entries" enable row level security;
revoke all on "better_supabase"."content_entries" from public, anon, authenticated;
grant select on "better_supabase"."content_entries" to authenticated;
grant all on "better_supabase"."content_entries" to service_role;
create policy bsb_content_entries_read on "better_supabase"."content_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('content.read'))));
alter table "better_supabase"."content_entries" add constraint "bsb_content_entries_locale"
  check ("locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$');
-- An entry the caller writes: attrs is { type, locale, slug, title, summary,
-- body, coverAttachmentId, translationOf, aiOrigin }. It starts as a draft.
-- translationOf names an entry of the same type whose translation group it
-- joins; aiOrigin { model, generatedAt, reviewed } says a model wrote it.
create or replace function "better_supabase"."create_content_entry"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_source "better_supabase"."content_entries";
  v_type text := create_content_entry.attrs ->> 'type';
  v_locale text := coalesce(nullif(create_content_entry.attrs ->> 'locale', ''), 'en');
  v_slug text := lower(trim(create_content_entry.attrs ->> 'slug'));
  v_title text := trim(create_content_entry.attrs ->> 'title');
  v_summary text := nullif(trim(create_content_entry.attrs ->> 'summary'), '');
  v_body jsonb := coalesce(create_content_entry.attrs -> 'body', '{}'::jsonb);
  v_cover uuid := nullif(create_content_entry.attrs ->> 'coverAttachmentId', '')::uuid;
  v_group uuid := gen_random_uuid();
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_content_entry.tenant is not null and coalesce(better_supabase.can('tenant', create_content_entry.tenant, 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_type is null or not (v_type = any (array['page', 'post']::text[])) then
    raise exception 'the type is not one of options.types' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  -- BCP 47 tags compare without case (RFC 5646 2.1.1); the entry keeps the
  -- spelling of options.locales.
  v_locale := (select l from unnest(array['en']::text[]) l where lower(l) = lower(v_locale) limit 1);
  if v_locale is null then
    raise exception 'the locale is not one of options.locales' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null then
    raise exception 'a cover image needs the attachments block' using errcode = '0A000', hint = 'CONTENT_MEDIA_UNSUPPORTED';
  end if;
  v_ai_origin := create_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (false)
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if nullif(create_content_entry.attrs ->> 'translationOf', '') is not null then
    select * into v_source from "better_supabase"."content_entries" x
    where x."id" = (create_content_entry.attrs ->> 'translationOf')::uuid
      and x."tenant_id" = create_content_entry.tenant;
    if not found then
      raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
    end if;
    if v_source."type" <> v_type then
      raise exception 'a translation has the type of the entry it translates' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    v_group := v_source."translation_group_id";
    if exists (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = create_content_entry.tenant and x."translation_group_id" = v_group and x."locale" = v_locale
    ) then
      raise exception 'the entry already has a translation in this locale' using errcode = '23505', hint = 'CONTENT_TRANSLATION_EXISTS';
    end if;
  end if;
  v_row."tenant_id" := create_content_entry.tenant;
  v_row."type" := v_type;
  v_row."locale" := v_locale;
  if exists (
    select 1 from "better_supabase"."content_entries" x
    where x."tenant_id" = v_row."tenant_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from null::uuid
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  insert into "better_supabase"."content_entries" ("tenant_id", "type", "locale", "slug", "title", "summary", "body", "cover_attachment_id", "translation_group_id", "author_id", "created_by", "ai_model", "ai_generated_at", "ai_reviewed_by", "ai_reviewed_at")
  values (create_content_entry.tenant, v_type, v_locale, v_slug, v_title, v_summary, v_body, v_cover, v_group, auth.uid(), auth.uid(), v_ai_model, v_ai_generated_at, v_ai_reviewed_by, v_ai_reviewed_at)
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."create_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Changes an entry's slug, title, summary, body, cover or AI origin. A change to
-- a draft withdraws its pending publish request, so the approver sees what goes
-- live. New text drops the review of generated text.
create or replace function "better_supabase"."update_content_entry"(entry_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_slug text;
  v_title text;
  v_summary text;
  v_body jsonb;
  v_cover uuid;
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = update_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  v_slug := case when update_content_entry.attrs ? 'slug' then lower(trim(update_content_entry.attrs ->> 'slug')) else v_row."slug" end;
  v_title := case when update_content_entry.attrs ? 'title' then trim(update_content_entry.attrs ->> 'title') else v_row."title" end;
  v_summary := case when update_content_entry.attrs ? 'summary' then nullif(trim(update_content_entry.attrs ->> 'summary'), '') else v_row."summary" end;
  v_body := case when update_content_entry.attrs ? 'body' then coalesce(update_content_entry.attrs -> 'body', '{}'::jsonb) else v_row."body" end;
  v_cover := case when update_content_entry.attrs ? 'coverAttachmentId' then nullif(update_content_entry.attrs ->> 'coverAttachmentId', '')::uuid else v_row."cover_attachment_id" end;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null then
    raise exception 'a cover image needs the attachments block' using errcode = '0A000', hint = 'CONTENT_MEDIA_UNSUPPORTED';
  end if;
  v_ai_origin := update_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (v_title is distinct from v_row."title" or v_summary is distinct from v_row."summary" or v_body is distinct from v_row."body")
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."content_entries" x
    where x."tenant_id" = v_row."tenant_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from v_row."id"
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  update "better_supabase"."content_entries" x set
    "slug" = v_slug,
    "title" = v_title,
    "summary" = v_summary,
    "body" = v_body,
    "cover_attachment_id" = v_cover,
    "ai_model" = v_ai_model,
    "ai_generated_at" = v_ai_generated_at,
    "ai_reviewed_by" = v_ai_reviewed_by,
    "ai_reviewed_at" = v_ai_reviewed_at,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."update_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Takes an entry down: archived entries leave the public reads. A draft needs
-- the write permission; a scheduled or published entry needs publish.
create or replace function "better_supabase"."archive_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = archive_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false)))
    or (v_row."status" in ('scheduled', 'published') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false)))) then
    raise exception 'not allowed to archive this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" = 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'archived',
    "publish_at" = null,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."archive_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_content_entry"(uuid) to authenticated, service_role;

-- Brings an archived entry back as a draft; publishing it again is a separate
-- step with its own permission.
create or replace function "better_supabase"."restore_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = restore_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false))) then
    raise exception 'not allowed to restore this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" <> 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'draft',
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."restore_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_content_entry"(uuid) to authenticated, service_role;

-- One entry with its translations, or null when there is none the caller reads.
create or replace function "better_supabase"."get_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = get_content_entry.entry_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('translations', (
    select coalesce(jsonb_agg(jsonb_build_object('id', t."id", 'locale', t."locale", 'slug', t."slug", 'status', t."status") order by t."locale"), '[]'::jsonb)
    from "better_supabase"."content_entries" t
    where t."tenant_id" = v_row."tenant_id" and t."translation_group_id" = v_row."translation_group_id" and t."id" <> v_row."id"
  ));
end;
$$;
revoke execute on function "better_supabase"."get_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."get_content_entry"(uuid) to authenticated, service_role;

-- The organization's entries, latest change first. filters is { type, locale,
-- status, translationGroupId (each a value or a list of them), search, sort,
-- direction, facet, count, limit (default 50, cap 200), after, paged,
-- total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_content_entries"(tenant uuid, filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_content_entries.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_content_entries.tenant is not null and coalesce(better_supabase.can('tenant', list_content_entries.tenant, 'content.read'), false))) then
    raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('type', 'locale', 'status') then
      raise exception 'facet is one of type, locale, status' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'type' then (x."type")::text when 'locale' then (x."locale")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'title', 'createdAt', 'publishedAt') then
    raise exception 'sort is one of updatedAt, title, createdAt, publishedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."title", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."title" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."title" <= (v_after ->> 0)::text
          and (
            (x."title" < (v_after ->> 0)::text)
            or (x."title" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."title" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (coalesce(x."published_at", '-infinity'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."published_at", '-infinity'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          coalesce(x."published_at", '-infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."published_at", '-infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."published_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."published_at", '-infinity'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_content_entries"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_content_entries"(uuid, jsonb) to authenticated, service_role;

-- Publishes an entry now: sets it live, records a frozen "published" version
-- when versions is installed and writes content_entry.published. Publish,
-- the approval and the scheduler call it; it isn't granted to anyone.
create or replace function "better_supabase"."content_entry_go_live"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = content_entry_go_live.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_content_entry_publish"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using v_row."id", v_row."tenant_id";
    end if;
  end;
  update "better_supabase"."content_entries" x set
    "status" = 'published',
    "published_at" = now(),
    "publish_at" = null,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_content_entry_publish"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."content_entry_go_live"(uuid) from public, anon, authenticated;

-- Publishes an entry now. With options.requireApproval a writer's call opens
-- a publish request instead, and the entry goes live once it is approved.
create or replace function "better_supabase"."publish_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_request jsonb;
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = publish_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if v_row."status" = 'published' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
      raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  return "better_supabase"."content_entry_go_live"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."publish_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."publish_content_entry"(uuid) to authenticated, service_role;

-- Schedules an entry to go live at a future time; null unschedules it. With
-- options.requireApproval a writer's call opens a publish request, and the
-- entry is scheduled (or published, once the time has passed) when approved.
create or replace function "better_supabase"."schedule_content_entry"(entry_id uuid, at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_request jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = schedule_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if schedule_content_entry.at is null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false)))
      or (v_row."status" = 'scheduled' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false)))) then
      raise exception 'not allowed to unschedule this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    if v_row."status" not in ('draft', 'scheduled') or v_row."publish_at" is null then
      raise exception 'the entry is not scheduled' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    update "better_supabase"."content_entries" x set
      "status" = 'draft',
      "publish_at" = null,
      "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  if v_row."status" = 'published' then
    raise exception 'the entry is already published; archive it before scheduling it again' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if schedule_content_entry.at <= now() then
    raise exception 'the publish time must be in the future' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'scheduled',
    "publish_at" = schedule_content_entry.at,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."schedule_content_entry"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."schedule_content_entry"(uuid, timestamptz) to authenticated, service_role;

-- Runs once a publish request is approved: schedules the entry when its time
-- is still ahead, and publishes it otherwise. Approvals calls it; it isn't
-- granted to anyone.
create or replace function "better_supabase"."content_entry_approved"(entry_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = content_entry_approved.entry_id for update;
  if not found or v_row."status" <> 'draft' or v_row."approval_id" is null then
    return;
  end if;
  if v_row."publish_at" is not null and v_row."publish_at" > now() then
    update "better_supabase"."content_entries" x set "status" = 'scheduled', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    perform "better_supabase"."content_entry_go_live"(v_row."id");
  end if;
end;
$$;
revoke execute on function "better_supabase"."content_entry_approved"(uuid) from public, anon, authenticated;

-- Publishes the scheduled entries whose time has come, at most 500 a call,
-- and returns how many. The content block's publish timer calls it.
create or replace function "better_supabase"."publish_due_content_entries"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role publishes due entries' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  for v_id in
    select x."id" from "better_supabase"."content_entries" x
    where x."status" = 'scheduled' and x."publish_at" <= now()
    order by x."publish_at"
    limit 500
    for update skip locked
  loop
    perform "better_supabase"."content_entry_go_live"(v_id);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."publish_due_content_entries"() from public, anon, authenticated;
grant execute on function "better_supabase"."publish_due_content_entries"() to service_role;

-- A published entry by type, slug and locale, or null. A slug the locale
-- lacks falls back to the default locale. Each entry lists its published
-- translations.
create or replace function "better_supabase"."public_content_entry"(tenant uuid, type text, slug text, locale text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_locale text := coalesce(nullif(public_content_entry.locale, ''), 'en');
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x
  where x."tenant_id" = public_content_entry.tenant
    and x."type" = public_content_entry.type
    and x."slug" = public_content_entry.slug
    and x."locale" in (v_locale, 'en')
    and x."status" = 'published' and x."published_at" <= now()
  order by (x."locale" = v_locale) desc
  limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'coverAttachmentId', v_row."cover_attachment_id", 'translationGroupId', v_row."translation_group_id", 'publishedAt', v_row."published_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', v_row."ai_generated_at", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object(
    'body', v_row."body",
    'translations', (
      select coalesce(jsonb_agg(jsonb_build_object('locale', t."locale", 'slug', t."slug") order by t."locale"), '[]'::jsonb)
      from "better_supabase"."content_entries" t
      where t."tenant_id" = v_row."tenant_id" and t."translation_group_id" = v_row."translation_group_id"
        and t."id" <> v_row."id" and t."status" = 'published' and t."published_at" <= now()
    )
  );
end;
$$;
revoke all on function "better_supabase"."public_content_entry"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."public_content_entry"(uuid, text, text, text) to anon, authenticated, service_role;

-- Published entries of a type (all types when null) in a locale (the default
-- when null), newest first, without their bodies. page_size is 1 to 100
-- (default 20); before and before_id (the last entry's publishedAt and id)
-- page back.

create or replace function "better_supabase"."public_content_entries"(tenant uuid, type text default null, locale text default null, page_size integer default 20, before timestamptz default null, before_id uuid default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(q.item order by q.published desc, q.id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'coverAttachmentId', x."cover_attachment_id", 'translationGroupId', x."translation_group_id", 'publishedAt', x."published_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', x."ai_generated_at", 'reviewedAt', x."ai_reviewed_at")) end) as item, x."published_at" as published, x."id" as id
    from "better_supabase"."content_entries" x
    where x."tenant_id" = public_content_entries.tenant
      and (public_content_entries.type is null or x."type" = public_content_entries.type)
      and x."locale" = coalesce(nullif(public_content_entries.locale, ''), 'en')
      and x."status" = 'published' and x."published_at" <= now()
      and (public_content_entries.before is null or (x."published_at", x."id") < (public_content_entries.before, coalesce(public_content_entries.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."published_at" desc, x."id" desc
    limit least(greatest(coalesce(public_content_entries.page_size, 20), 1), 100)
  ) q
$$;
revoke all on function "better_supabase"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."content_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('content.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."content_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."content_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."content_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."content_entries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.content.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."create_content_entry"(tenant uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_content_entry"($1, $2) $$;
revoke execute on function "api"."create_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "api"."create_content_entry"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."update_content_entry"(entry_id uuid, attrs jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_content_entry"($1, $2) $$;
revoke execute on function "api"."update_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "api"."update_content_entry"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."archive_content_entry"(entry_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_content_entry"($1) $$;
revoke execute on function "api"."archive_content_entry"(uuid) from public, anon;
grant execute on function "api"."archive_content_entry"(uuid) to authenticated, service_role;

create or replace function "api"."restore_content_entry"(entry_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."restore_content_entry"($1) $$;
revoke execute on function "api"."restore_content_entry"(uuid) from public, anon;
grant execute on function "api"."restore_content_entry"(uuid) to authenticated, service_role;

create or replace function "api"."get_content_entry"(entry_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_content_entry"($1) $$;
revoke execute on function "api"."get_content_entry"(uuid) from public, anon;
grant execute on function "api"."get_content_entry"(uuid) to authenticated, service_role;

create or replace function "api"."list_content_entries"(tenant uuid, filters jsonb default '{}'::jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_content_entries"($1, $2) $$;
revoke execute on function "api"."list_content_entries"(uuid, jsonb) from public, anon;
grant execute on function "api"."list_content_entries"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."publish_content_entry"(entry_id uuid)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."publish_content_entry"($1) $$;
revoke execute on function "api"."publish_content_entry"(uuid) from public, anon;
grant execute on function "api"."publish_content_entry"(uuid) to authenticated, service_role;

create or replace function "api"."schedule_content_entry"(entry_id uuid, at timestamptz)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."schedule_content_entry"($1, $2) $$;
revoke execute on function "api"."schedule_content_entry"(uuid, timestamptz) from public, anon;
grant execute on function "api"."schedule_content_entry"(uuid, timestamptz) to authenticated, service_role;

create or replace function "api"."publish_due_content_entries"()
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."publish_due_content_entries"() $$;
revoke execute on function "api"."publish_due_content_entries"() from public, anon, authenticated;
grant execute on function "api"."publish_due_content_entries"() to service_role;

create or replace function "api"."public_content_entry"(tenant uuid, type text, slug text, locale text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."public_content_entry"($1, $2, $3, $4) $$;
revoke execute on function "api"."public_content_entry"(uuid, text, text, text) from public;
grant execute on function "api"."public_content_entry"(uuid, text, text, text) to anon, authenticated, service_role;

create or replace function "api"."public_content_entries"(tenant uuid, type text default null, locale text default null, page_size integer default 20, before timestamptz default null, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."public_content_entries"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) from public;
grant execute on function "api"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) to anon, authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block-data content
-- @bsb-hash sha256:9e4b04eee91188d93428de0eb8cf0821f7e044e4c04ea7a6ee57c72ff277143e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('content', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block content@3 managed
-- @bsb-hash sha256:f597662faa05420a495cb418091f18d97a8495ea9eba0cfdc2b1c80a7838014c
-- Typed, localized content entries per organization, such as pages and posts, with a slug unique per type and locale. Entries are drafted, scheduled and published, optionally through approvals, and anyone can read published entries.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Content entries per organization: typed, localized pages and posts with a
-- slug, drafted, scheduled and published, readable by anyone once published.
-- better_supabase.content_entries is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."content_entries" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."content_entries" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."content_entries" add column if not exists "type" text;
alter table "better_supabase"."content_entries" add column if not exists "locale" text;
alter table "better_supabase"."content_entries" add column if not exists "slug" text constraint bsb_content_entries_slug_check check (length("slug") <= 200 and "slug" ~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$');
alter table "better_supabase"."content_entries" add column if not exists "title" text constraint bsb_content_entries_title_check check (length("title") >= 1 and length("title") <= 300);
alter table "better_supabase"."content_entries" add column if not exists "summary" text constraint bsb_content_entries_summary_check check ("summary" is null or length("summary") <= 2000);
alter table "better_supabase"."content_entries" add column if not exists "body" jsonb not null default '{}'::jsonb constraint bsb_content_entries_body_check check (jsonb_typeof("body") in ('object', 'array'));
alter table "better_supabase"."content_entries" add column if not exists "status" text not null default 'draft' constraint bsb_content_entries_status_check check ("status" in ('draft', 'scheduled', 'published', 'archived'));
alter table "better_supabase"."content_entries" add column if not exists "publish_at" timestamptz;
alter table "better_supabase"."content_entries" add column if not exists "published_at" timestamptz;
alter table "better_supabase"."content_entries" add column if not exists "author_id" uuid references auth.users (id) on delete set null;
alter table "better_supabase"."content_entries" add column if not exists "translation_group_id" uuid not null default gen_random_uuid();
alter table "better_supabase"."content_entries" add column if not exists "cover_attachment_id" uuid;
alter table "better_supabase"."content_entries" add column if not exists "approval_id" uuid;
alter table "better_supabase"."content_entries" add column if not exists "created_by" uuid;
alter table "better_supabase"."content_entries" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."content_entries" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "content_entries_id_idx" on "better_supabase"."content_entries" ("id");
create index if not exists "content_entries_published_idx" on "better_supabase"."content_entries" ("tenant_id", "type", "locale", "published_at" desc, "id" desc) where "status" = 'published';
create index if not exists "content_entries_due_idx" on "better_supabase"."content_entries" ("publish_at") where "status" = 'scheduled';
create index if not exists "content_entries_updated_idx" on "better_supabase"."content_entries" ("tenant_id", "updated_at" desc);
create index if not exists "content_entries_author_idx" on "better_supabase"."content_entries" ("author_id");
-- What a model wrote: the model and the time, and the person who reviewed the
-- text since its last change, if anyone did.
alter table "better_supabase"."content_entries"
  add column if not exists "ai_model" text constraint bsb_content_entries_ai_model_check check (length("ai_model") >= 1 and length("ai_model") <= 200),
  add column if not exists "ai_generated_at" timestamptz,
  add column if not exists "ai_reviewed_by" uuid references auth.users (id) on delete set null,
  add column if not exists "ai_reviewed_at" timestamptz;
create index if not exists "content_entries_ai_reviewed_by_idx" on "better_supabase"."content_entries" ("ai_reviewed_by") where "ai_reviewed_by" is not null;

create index if not exists "content_entries_cover_idx" on "better_supabase"."content_entries" ("cover_attachment_id");

alter table "better_supabase"."content_entries" enable row level security;
grant select on "better_supabase"."content_entries" to authenticated;
grant all on "better_supabase"."content_entries" to service_role;
create policy bsb_content_entries_select on "better_supabase"."content_entries"
  for select to authenticated
  using ("tenant_id" = any(array(select better_supabase.tenant_ids_with('content.read'))));

-- An entry the caller writes: attrs is { type, locale, slug, title, summary,
-- body, coverAttachmentId, translationOf, aiOrigin }. It starts as a draft.
-- translationOf names an entry of the same type whose translation group it
-- joins; aiOrigin { model, generatedAt, reviewed } says a model wrote it.
create or replace function "better_supabase"."create_content_entry"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_source "better_supabase"."content_entries";
  v_type text := create_content_entry.attrs ->> 'type';
  v_locale text := coalesce(nullif(create_content_entry.attrs ->> 'locale', ''), 'en');
  v_slug text := lower(trim(create_content_entry.attrs ->> 'slug'));
  v_title text := trim(create_content_entry.attrs ->> 'title');
  v_summary text := nullif(trim(create_content_entry.attrs ->> 'summary'), '');
  v_body jsonb := coalesce(create_content_entry.attrs -> 'body', '{}'::jsonb);
  v_cover uuid := nullif(create_content_entry.attrs ->> 'coverAttachmentId', '')::uuid;
  v_group uuid := gen_random_uuid();
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_content_entry.tenant is not null and coalesce(better_supabase.can('tenant', create_content_entry.tenant, 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_type is null or not (v_type = any (array['page', 'post']::text[])) then
    raise exception 'the type is not one of options.types' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  -- BCP 47 tags compare without case (RFC 5646 2.1.1); the entry keeps the
  -- spelling of options.locales.
  v_locale := (select l from unnest(array['en']::text[]) l where lower(l) = lower(v_locale) limit 1);
  if v_locale is null then
    raise exception 'the locale is not one of options.locales' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null then
    raise exception 'a cover image needs the attachments block' using errcode = '0A000', hint = 'CONTENT_MEDIA_UNSUPPORTED';
  end if;
  v_ai_origin := create_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (false)
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if nullif(create_content_entry.attrs ->> 'translationOf', '') is not null then
    select * into v_source from "better_supabase"."content_entries" x
    where x."id" = (create_content_entry.attrs ->> 'translationOf')::uuid
      and x."tenant_id" = create_content_entry.tenant;
    if not found then
      raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
    end if;
    if v_source."type" <> better_supabase.try_column_type(v_type, (null::"better_supabase"."content_entries")."type") then
      raise exception 'a translation has the type of the entry it translates' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    v_group := v_source."translation_group_id";
    if exists (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = create_content_entry.tenant and x."translation_group_id" = v_group and x."locale" = better_supabase.try_column_type(v_locale, (null::"better_supabase"."content_entries")."locale")
    ) then
      raise exception 'the entry already has a translation in this locale' using errcode = '23505', hint = 'CONTENT_TRANSLATION_EXISTS';
    end if;
  end if;
  v_row."tenant_id" := create_content_entry.tenant;
  v_row."type" := better_supabase.as_column_type(v_type, (null::"better_supabase"."content_entries")."type");
  v_row."locale" := better_supabase.as_column_type(v_locale, (null::"better_supabase"."content_entries")."locale");
  if exists (
    select 1 from "better_supabase"."content_entries" x
    where x."tenant_id" = v_row."tenant_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from null::uuid
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  insert into "better_supabase"."content_entries" ("tenant_id", "type", "locale", "slug", "title", "summary", "body", "cover_attachment_id", "translation_group_id", "author_id", "created_by", "ai_model", "ai_generated_at", "ai_reviewed_by", "ai_reviewed_at")
  values (create_content_entry.tenant, better_supabase.as_column_type(v_type, (null::"better_supabase"."content_entries")."type"), better_supabase.as_column_type(v_locale, (null::"better_supabase"."content_entries")."locale"), v_slug, v_title, v_summary, v_body, v_cover, v_group, auth.uid(), auth.uid(), v_ai_model, v_ai_generated_at, v_ai_reviewed_by, v_ai_reviewed_at)
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."create_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Changes an entry's slug, title, summary, body, cover or AI origin. A change to
-- a draft withdraws its pending publish request, so the approver sees what goes
-- live. New text drops the review of generated text.
create or replace function "better_supabase"."update_content_entry"(entry_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_slug text;
  v_title text;
  v_summary text;
  v_body jsonb;
  v_cover uuid;
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = update_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  v_slug := case when update_content_entry.attrs ? 'slug' then lower(trim(update_content_entry.attrs ->> 'slug')) else v_row."slug" end;
  v_title := case when update_content_entry.attrs ? 'title' then trim(update_content_entry.attrs ->> 'title') else v_row."title" end;
  v_summary := case when update_content_entry.attrs ? 'summary' then nullif(trim(update_content_entry.attrs ->> 'summary'), '') else v_row."summary" end;
  v_body := case when update_content_entry.attrs ? 'body' then coalesce(update_content_entry.attrs -> 'body', '{}'::jsonb) else v_row."body" end;
  v_cover := case when update_content_entry.attrs ? 'coverAttachmentId' then nullif(update_content_entry.attrs ->> 'coverAttachmentId', '')::uuid else v_row."cover_attachment_id" end;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null then
    raise exception 'a cover image needs the attachments block' using errcode = '0A000', hint = 'CONTENT_MEDIA_UNSUPPORTED';
  end if;
  v_ai_origin := update_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (v_title is distinct from v_row."title" or v_summary is distinct from v_row."summary" or v_body is distinct from v_row."body")
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."content_entries" x
    where x."tenant_id" = v_row."tenant_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from v_row."id"
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  update "better_supabase"."content_entries" x set
    "slug" = v_slug,
    "title" = v_title,
    "summary" = v_summary,
    "body" = v_body,
    "cover_attachment_id" = v_cover,
    "ai_model" = v_ai_model,
    "ai_generated_at" = v_ai_generated_at,
    "ai_reviewed_by" = v_ai_reviewed_by,
    "ai_reviewed_at" = v_ai_reviewed_at,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."update_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Takes an entry down: archived entries leave the public reads. A draft needs
-- the write permission; a scheduled or published entry needs publish.
create or replace function "better_supabase"."archive_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = archive_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false)))
    or (v_row."status" in ('scheduled', 'published') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false)))) then
    raise exception 'not allowed to archive this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" = 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "better_supabase"."content_entries" x set
    "status" = better_supabase.as_column_type('archived', (null::"better_supabase"."content_entries")."status"),
    "publish_at" = null,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."archive_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_content_entry"(uuid) to authenticated, service_role;

-- Brings an archived entry back as a draft; publishing it again is a separate
-- step with its own permission.
create or replace function "better_supabase"."restore_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = restore_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false))) then
    raise exception 'not allowed to restore this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" <> 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "better_supabase"."content_entries" x set
    "status" = better_supabase.as_column_type('draft', (null::"better_supabase"."content_entries")."status"),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."restore_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_content_entry"(uuid) to authenticated, service_role;

-- One entry with its translations, or null when there is none the caller reads.
create or replace function "better_supabase"."get_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = get_content_entry.entry_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('translations', (
    select coalesce(jsonb_agg(jsonb_build_object('id', t."id", 'locale', t."locale", 'slug', t."slug", 'status', t."status") order by t."locale"), '[]'::jsonb)
    from "better_supabase"."content_entries" t
    where t."tenant_id" = v_row."tenant_id" and t."translation_group_id" = v_row."translation_group_id" and t."id" <> v_row."id"
  ));
end;
$$;
revoke execute on function "better_supabase"."get_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."get_content_entry"(uuid) to authenticated, service_role;

-- The organization's entries, latest change first. filters is { type, locale,
-- status, translationGroupId (each a value or a list of them), search, sort,
-- direction, facet, count, limit (default 50, cap 200), after, paged,
-- total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_content_entries"(tenant uuid, filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_content_entries.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_content_entries.tenant is not null and coalesce(better_supabase.can('tenant', list_content_entries.tenant, 'content.read'), false))) then
    raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('type', 'locale', 'status') then
      raise exception 'facet is one of type, locale, status' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'type' then (x."type")::text when 'locale' then (x."locale")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'title', 'createdAt', 'publishedAt') then
    raise exception 'sort is one of updatedAt, title, createdAt, publishedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."title", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."title" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."title" <= (v_after ->> 0)::text
          and (
            (x."title" < (v_after ->> 0)::text)
            or (x."title" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."title" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (coalesce(x."published_at", '-infinity'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."published_at", '-infinity'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          coalesce(x."published_at", '-infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."published_at", '-infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."published_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."published_at", '-infinity'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."content_entries" x
      where x."tenant_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_content_entries"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_content_entries"(uuid, jsonb) to authenticated, service_role;

-- Publishes an entry now: sets it live, records a frozen "published" version
-- when versions is installed and writes content_entry.published. Publish,
-- the approval and the scheduler call it; it isn't granted to anyone.
create or replace function "better_supabase"."content_entry_go_live"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = content_entry_go_live.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_content_entry_publish"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using v_row."id", v_row."tenant_id";
    end if;
  end;
  update "better_supabase"."content_entries" x set
    "status" = better_supabase.as_column_type('published', (null::"better_supabase"."content_entries")."status"),
    "published_at" = now(),
    "publish_at" = null,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_content_entry_publish"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."content_entry_go_live"(uuid) from public, anon, authenticated;

-- Publishes an entry now. With options.requireApproval a writer's call opens
-- a publish request instead, and the entry goes live once it is approved.
create or replace function "better_supabase"."publish_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_request jsonb;
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = publish_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if v_row."status" = 'published' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
      raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  return "better_supabase"."content_entry_go_live"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."publish_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."publish_content_entry"(uuid) to authenticated, service_role;

-- Schedules an entry to go live at a future time; null unschedules it. With
-- options.requireApproval a writer's call opens a publish request, and the
-- entry is scheduled (or published, once the time has passed) when approved.
create or replace function "better_supabase"."schedule_content_entry"(entry_id uuid, at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_request jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = schedule_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if schedule_content_entry.at is null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.write'), false)))
      or (v_row."status" = 'scheduled' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false)))) then
      raise exception 'not allowed to unschedule this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    if v_row."status" not in ('draft', 'scheduled') or v_row."publish_at" is null then
      raise exception 'the entry is not scheduled' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    update "better_supabase"."content_entries" x set
      "status" = better_supabase.as_column_type('draft', (null::"better_supabase"."content_entries")."status"),
      "publish_at" = null,
      "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  if v_row."status" = 'published' then
    raise exception 'the entry is already published; archive it before scheduling it again' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if schedule_content_entry.at <= now() then
    raise exception 'the publish time must be in the future' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_row."tenant_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  update "better_supabase"."content_entries" x set
    "status" = better_supabase.as_column_type('scheduled', (null::"better_supabase"."content_entries")."status"),
    "publish_at" = schedule_content_entry.at,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."schedule_content_entry"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."schedule_content_entry"(uuid, timestamptz) to authenticated, service_role;

-- Runs once a publish request is approved: schedules the entry when its time
-- is still ahead, and publishes it otherwise. Approvals calls it; it isn't
-- granted to anyone.
create or replace function "better_supabase"."content_entry_approved"(entry_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = content_entry_approved.entry_id for update;
  if not found or v_row."status" <> 'draft' or v_row."approval_id" is null then
    return;
  end if;
  if v_row."publish_at" is not null and v_row."publish_at" > now() then
    update "better_supabase"."content_entries" x set "status" = better_supabase.as_column_type('scheduled', (null::"better_supabase"."content_entries")."status"), "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    perform "better_supabase"."content_entry_go_live"(v_row."id");
  end if;
end;
$$;
revoke execute on function "better_supabase"."content_entry_approved"(uuid) from public, anon, authenticated;

-- Publishes the scheduled entries whose time has come, at most 500 a call,
-- and returns how many. The content block's publish timer calls it.
create or replace function "better_supabase"."publish_due_content_entries"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role publishes due entries' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  for v_id in
    select x."id" from "better_supabase"."content_entries" x
    where x."status" = 'scheduled' and x."publish_at" <= now()
    order by x."publish_at"
    limit 500
    for update skip locked
  loop
    perform "better_supabase"."content_entry_go_live"(v_id);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."publish_due_content_entries"() from public, anon, authenticated;
grant execute on function "better_supabase"."publish_due_content_entries"() to service_role;

-- A published entry by type, slug and locale, or null. A slug the locale
-- lacks falls back to the default locale. Each entry lists its published
-- translations.
create or replace function "better_supabase"."public_content_entry"(tenant uuid, type text, slug text, locale text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_locale text := coalesce(nullif(public_content_entry.locale, ''), 'en');
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x
  where x."tenant_id" = public_content_entry.tenant
    and x."type" = better_supabase.try_column_type(public_content_entry.type, (null::"better_supabase"."content_entries")."type")
    and x."slug" = public_content_entry.slug
    and x."locale" in (better_supabase.try_column_type(v_locale, (null::"better_supabase"."content_entries")."locale"), 'en')
    and x."status" = 'published' and x."published_at" <= now()
  order by (x."locale" = better_supabase.try_column_type(v_locale, (null::"better_supabase"."content_entries")."locale")) desc
  limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'coverAttachmentId', v_row."cover_attachment_id", 'translationGroupId', v_row."translation_group_id", 'publishedAt', v_row."published_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', v_row."ai_generated_at", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object(
    'body', v_row."body",
    'translations', (
      select coalesce(jsonb_agg(jsonb_build_object('locale', t."locale", 'slug', t."slug") order by t."locale"), '[]'::jsonb)
      from "better_supabase"."content_entries" t
      where t."tenant_id" = v_row."tenant_id" and t."translation_group_id" = v_row."translation_group_id"
        and t."id" <> v_row."id" and t."status" = 'published' and t."published_at" <= now()
    )
  );
end;
$$;
revoke all on function "better_supabase"."public_content_entry"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."public_content_entry"(uuid, text, text, text) to anon, authenticated, service_role;

-- Published entries of a type (all types when null) in a locale (the default
-- when null), newest first, without their bodies. page_size is 1 to 100
-- (default 20); before and before_id (the last entry's publishedAt and id)
-- page back.

create or replace function "better_supabase"."public_content_entries"(tenant uuid, type text default null, locale text default null, page_size integer default 20, before timestamptz default null, before_id uuid default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(q.item order by q.published desc, q.id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'coverAttachmentId', x."cover_attachment_id", 'translationGroupId', x."translation_group_id", 'publishedAt', x."published_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', x."ai_generated_at", 'reviewedAt', x."ai_reviewed_at")) end) as item, x."published_at" as published, x."id" as id
    from "better_supabase"."content_entries" x
    where x."tenant_id" = public_content_entries.tenant
      and (public_content_entries.type is null or x."type" = better_supabase.try_column_type(public_content_entries.type, (null::"better_supabase"."content_entries")."type"))
      and x."locale" = better_supabase.try_column_type(coalesce(nullif(public_content_entries.locale, ''), 'en'), (null::"better_supabase"."content_entries")."locale")
      and x."status" = 'published' and x."published_at" <= now()
      and (public_content_entries.before is null or (x."published_at", x."id") < (public_content_entries.before, coalesce(public_content_entries.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."published_at" desc, x."id" desc
    limit least(greatest(coalesce(public_content_entries.page_size, 20), 1), 100)
  ) q
$$;
revoke all on function "better_supabase"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."content_entries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('content.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."content_entries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."content_entries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."content_entries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."content_entries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block-data content
-- @bsb-hash sha256:9e4b04eee91188d93428de0eb8cf0821f7e044e4c04ea7a6ee57c72ff277143e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('content', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block content@3 managed
-- @bsb-hash sha256:31c6933e42ad0c5e1d94fff9d7398e68bc11df39bd4492fc7e4963f002420ee6
-- Typed, localized content entries per organization, such as pages and posts, with a slug unique per type and locale. Entries are drafted, scheduled and published, optionally through approvals, and anyone can read published entries.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Content entries per organization: typed, localized pages and posts with a
-- slug, drafted, scheduled and published, readable by anyone once published.
create table "better_supabase"."content_entries" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  -- One of options.types and options.locales; the functions check both.
  "type" text not null,
  "locale" text not null,
  "slug" text not null constraint bsb_content_entries_slug_check check (length("slug") <= 200 and "slug" ~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$'),
  "title" text not null constraint bsb_content_entries_title_check check (length("title") >= 1 and length("title") <= 300),
  "summary" text constraint bsb_content_entries_summary_check check ("summary" is null or length("summary") <= 2000),
  "body" jsonb not null default '{}'::jsonb constraint bsb_content_entries_body_check check (jsonb_typeof("body") in ('object', 'array')),
  "status" text not null default 'draft' constraint bsb_content_entries_status_check check ("status" in ('draft', 'scheduled', 'published', 'archived')),
  "publish_at" timestamptz,
  "published_at" timestamptz,
  "author_id" uuid references auth.users (id) on delete set null,
  -- Entries in one group translate each other, one per locale.
  "translation_group_id" uuid not null default gen_random_uuid(),
  "cover_attachment_id" uuid,
  -- The latest publish request, when options.requireApproval is on.
  "approval_id" uuid,
  "created_by" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "type", "locale", "slug"),
  unique ("org_id", "translation_group_id", "locale"),
  constraint bsb_content_entries_check check ("status" <> 'scheduled' or "publish_at" is not null),
  constraint bsb_content_entries_check1 check ("status" <> 'published' or "published_at" is not null)
);
create index "content_entries_published_idx" on "better_supabase"."content_entries" ("org_id", "type", "locale", "published_at" desc, "id" desc) where "status" = 'published';
create index "content_entries_due_idx" on "better_supabase"."content_entries" ("publish_at") where "status" = 'scheduled';
create index "content_entries_updated_idx" on "better_supabase"."content_entries" ("org_id", "updated_at" desc);
create index "content_entries_author_idx" on "better_supabase"."content_entries" ("author_id");
-- What a model wrote: the model and the time, and the person who reviewed the
-- text since its last change, if anyone did.
alter table "better_supabase"."content_entries"
  add column "ai_model" text constraint bsb_content_entries_ai_model_check check (length("ai_model") >= 1 and length("ai_model") <= 200),
  add column "ai_generated_at" timestamptz,
  add column "ai_reviewed_by" uuid references auth.users (id) on delete set null,
  add column "ai_reviewed_at" timestamptz;
alter table "better_supabase"."content_entries" add constraint "bsb_content_entries_ai_origin_check"
  check (("ai_model" is null) = ("ai_generated_at" is null) and ("ai_reviewed_at" is null or "ai_model" is not null) and ("ai_reviewed_by" is null or "ai_reviewed_at" is not null));
create index "content_entries_ai_reviewed_by_idx" on "better_supabase"."content_entries" ("ai_reviewed_by") where "ai_reviewed_by" is not null;

create index "content_entries_cover_idx" on "better_supabase"."content_entries" ("cover_attachment_id");

alter table "better_supabase"."content_entries" enable row level security;
revoke all on "better_supabase"."content_entries" from public, anon, authenticated;
grant select on "better_supabase"."content_entries" to authenticated;
grant all on "better_supabase"."content_entries" to service_role;
create policy bsb_content_entries_read on "better_supabase"."content_entries"
  for select to authenticated
  using ("org_id" = any(array(select better_supabase.tenant_ids_with('content.read'))));
alter table "better_supabase"."content_entries" add constraint "bsb_content_entries_locale"
  check ("locale" ~ '^[a-z]{2,3}(-[A-Za-z0-9]{2,8})*$');
-- An entry the caller writes: attrs is { type, locale, slug, title, summary,
-- body, coverAttachmentId, translationOf, aiOrigin }. It starts as a draft.
-- translationOf names an entry of the same type whose translation group it
-- joins; aiOrigin { model, generatedAt, reviewed } says a model wrote it.
create or replace function "better_supabase"."create_content_entry"(tenant uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_source "better_supabase"."content_entries";
  v_type text := create_content_entry.attrs ->> 'type';
  v_locale text := coalesce(nullif(create_content_entry.attrs ->> 'locale', ''), 'en');
  v_slug text := lower(trim(create_content_entry.attrs ->> 'slug'));
  v_title text := trim(create_content_entry.attrs ->> 'title');
  v_summary text := nullif(trim(create_content_entry.attrs ->> 'summary'), '');
  v_body jsonb := coalesce(create_content_entry.attrs -> 'body', '{}'::jsonb);
  v_cover uuid := nullif(create_content_entry.attrs ->> 'coverAttachmentId', '')::uuid;
  v_group uuid := gen_random_uuid();
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (create_content_entry.tenant is not null and coalesce(better_supabase.can('tenant', create_content_entry.tenant, 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(create_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_type is null or not (v_type = any (array['page', 'post']::text[])) then
    raise exception 'the type is not one of options.types' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  -- BCP 47 tags compare without case (RFC 5646 2.1.1); the entry keeps the
  -- spelling of options.locales.
  v_locale := (select l from unnest(array['en']::text[]) l where lower(l) = lower(v_locale) limit 1);
  if v_locale is null then
    raise exception 'the locale is not one of options.locales' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null then
    raise exception 'a cover image needs the attachments block' using errcode = '0A000', hint = 'CONTENT_MEDIA_UNSUPPORTED';
  end if;
  v_ai_origin := create_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (false)
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if nullif(create_content_entry.attrs ->> 'translationOf', '') is not null then
    select * into v_source from "better_supabase"."content_entries" x
    where x."id" = (create_content_entry.attrs ->> 'translationOf')::uuid
      and x."org_id" = create_content_entry.tenant;
    if not found then
      raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
    end if;
    if v_source."type" <> v_type then
      raise exception 'a translation has the type of the entry it translates' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    v_group := v_source."translation_group_id";
    if exists (
      select 1 from "better_supabase"."content_entries" x
      where x."org_id" = create_content_entry.tenant and x."translation_group_id" = v_group and x."locale" = v_locale
    ) then
      raise exception 'the entry already has a translation in this locale' using errcode = '23505', hint = 'CONTENT_TRANSLATION_EXISTS';
    end if;
  end if;
  v_row."org_id" := create_content_entry.tenant;
  v_row."type" := v_type;
  v_row."locale" := v_locale;
  if exists (
    select 1 from "better_supabase"."content_entries" x
    where x."org_id" = v_row."org_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from null::uuid
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  insert into "better_supabase"."content_entries" ("org_id", "type", "locale", "slug", "title", "summary", "body", "cover_attachment_id", "translation_group_id", "author_id", "created_by", "ai_model", "ai_generated_at", "ai_reviewed_by", "ai_reviewed_at")
  values (create_content_entry.tenant, v_type, v_locale, v_slug, v_title, v_summary, v_body, v_cover, v_group, auth.uid(), auth.uid(), v_ai_model, v_ai_generated_at, v_ai_reviewed_by, v_ai_reviewed_at)
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."create_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."create_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Changes an entry's slug, title, summary, body, cover or AI origin. A change to
-- a draft withdraws its pending publish request, so the approver sees what goes
-- live. New text drops the review of generated text.
create or replace function "better_supabase"."update_content_entry"(entry_id uuid, attrs jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_slug text;
  v_title text;
  v_summary text;
  v_body jsonb;
  v_cover uuid;
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = update_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.write'), false))) then
    raise exception 'not allowed to write content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if jsonb_typeof(update_content_entry.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  v_slug := case when update_content_entry.attrs ? 'slug' then lower(trim(update_content_entry.attrs ->> 'slug')) else v_row."slug" end;
  v_title := case when update_content_entry.attrs ? 'title' then trim(update_content_entry.attrs ->> 'title') else v_row."title" end;
  v_summary := case when update_content_entry.attrs ? 'summary' then nullif(trim(update_content_entry.attrs ->> 'summary'), '') else v_row."summary" end;
  v_body := case when update_content_entry.attrs ? 'body' then coalesce(update_content_entry.attrs -> 'body', '{}'::jsonb) else v_row."body" end;
  v_cover := case when update_content_entry.attrs ? 'coverAttachmentId' then nullif(update_content_entry.attrs ->> 'coverAttachmentId', '')::uuid else v_row."cover_attachment_id" end;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'an entry needs a title of 1 to 300 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_slug is null or length(v_slug) > 200 or v_slug !~ '^[a-z0-9]+(?:[-/][a-z0-9]+)*$' then
    raise exception 'a slug is lowercase letters and digits joined by dashes, with / between segments, at most 200 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if length(v_summary) > 2000 then
    raise exception 'a summary is at most 2000 characters' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if jsonb_typeof(v_body) not in ('object', 'array') then
    raise exception 'an entry''s body is a JSON object or array' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if octet_length(v_body::text) > 1000000 then
    raise exception 'an entry''s body is at most 1000000 bytes of JSON' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_cover is not null then
    raise exception 'a cover image needs the attachments block' using errcode = '0A000', hint = 'CONTENT_MEDIA_UNSUPPORTED';
  end if;
  v_ai_origin := update_content_entry.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (v_title is distinct from v_row."title" or v_summary is distinct from v_row."summary" or v_body is distinct from v_row."body")
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'CONTENT_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if exists (
    select 1 from "better_supabase"."content_entries" x
    where x."org_id" = v_row."org_id" and x."type" = v_row."type"
      and x."locale" = v_row."locale" and x."slug" = v_slug
      and x."id" is distinct from v_row."id"
  ) then
    raise exception 'another entry of this type and locale has this slug' using errcode = '23505', hint = 'CONTENT_SLUG_TAKEN';
  end if;
  update "better_supabase"."content_entries" x set
    "slug" = v_slug,
    "title" = v_title,
    "summary" = v_summary,
    "body" = v_body,
    "cover_attachment_id" = v_cover,
    "ai_model" = v_ai_model,
    "ai_generated_at" = v_ai_generated_at,
    "ai_reviewed_by" = v_ai_reviewed_by,
    "ai_reviewed_at" = v_ai_reviewed_at,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."update_content_entry"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."update_content_entry"(uuid, jsonb) to authenticated, service_role;

-- Takes an entry down: archived entries leave the public reads. A draft needs
-- the write permission; a scheduled or published entry needs publish.
create or replace function "better_supabase"."archive_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = archive_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.write'), false)))
    or (v_row."status" in ('scheduled', 'published') and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.publish'), false)))) then
    raise exception 'not allowed to archive this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" = 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'archived',
    "publish_at" = null,
    "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."archive_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."archive_content_entry"(uuid) to authenticated, service_role;

-- Brings an archived entry back as a draft; publishing it again is a separate
-- step with its own permission.
create or replace function "better_supabase"."restore_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = restore_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.write'), false))) then
    raise exception 'not allowed to restore this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_row."status" <> 'archived' then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'draft',
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."restore_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."restore_content_entry"(uuid) to authenticated, service_role;

-- One entry with its translations, or null when there is none the caller reads.
create or replace function "better_supabase"."get_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = get_content_entry.entry_id;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.read'), false))) then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('translations', (
    select coalesce(jsonb_agg(jsonb_build_object('id', t."id", 'locale', t."locale", 'slug', t."slug", 'status', t."status") order by t."locale"), '[]'::jsonb)
    from "better_supabase"."content_entries" t
    where t."org_id" = v_row."org_id" and t."translation_group_id" = v_row."translation_group_id" and t."id" <> v_row."id"
  ));
end;
$$;
revoke execute on function "better_supabase"."get_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."get_content_entry"(uuid) to authenticated, service_role;

-- The organization's entries, latest change first. filters is { type, locale,
-- status, translationGroupId (each a value or a list of them), search, sort,
-- direction, facet, count, limit (default 50, cap 200), after, paged,
-- total, totalCap } (ADR 0749).
create or replace function "better_supabase"."list_content_entries"(tenant uuid, filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(list_content_entries.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 50), 1), 200);
  v_after jsonb := v_filters -> 'after';
  v_paged boolean := coalesce((v_filters ->> 'paged')::boolean, false);
  v_total_cap integer := least(greatest(coalesce((v_filters ->> 'totalCap')::integer, 10000), 1), 100000);
  v_items jsonb;
  v_more boolean;
  v_next jsonb;
  v_total integer;
  v_sort text := nullif(v_filters ->> 'sort', '');
  v_dir text := nullif(v_filters ->> 'direction', '');
  v_facet text := nullif(v_filters ->> 'facet', '');
  v_count boolean := coalesce((v_filters ->> 'count')::boolean, false);
  v_result jsonb;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (list_content_entries.tenant is not null and coalesce(better_supabase.can('tenant', list_content_entries.tenant, 'content.read'), false))) then
    raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('type', 'locale', 'status') then
      raise exception 'facet is one of type, locale, status' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'type' then (x."type")::text when 'locale' then (x."locale")::text when 'status' then (x."status")::text end) as v
      from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    )
    select jsonb_build_object('facet', v_facet, 'values', coalesce(jsonb_agg(jsonb_build_object('value', g.v, 'count', jsonb_build_object('value', g.n, 'exact', g.exact)) order by g.n desc, g.v), '[]'::jsonb))
    into v_result
    from (
      select s.v, count(*) as n, (select count(*) from s) <= v_total_cap as exact
      from s where s.v is not null group by s.v order by n desc, s.v limit 100
    ) g;
    return v_result;
  end if;
  if v_count then
    select count(*) into v_total from (
      select 1 from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'title', 'createdAt', 'publishedAt') then
    raise exception 'sort is one of updatedAt, title, createdAt, publishedAt' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."updated_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."updated_at" < (v_after ->> 0)::timestamptz)
            or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."title", x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by x."title" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."title")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."title" <= (v_after ->> 0)::text
          and (
            (x."title" < (v_after ->> 0)::text)
            or (x."title" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."title" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (coalesce(x."published_at", '-infinity'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."published_at", '-infinity'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'publishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."org_id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'body', x."body", 'status', x."status", 'publishAt', x."publish_at", 'publishedAt', x."published_at", 'authorId', x."author_id", 'translationGroupId', x."translation_group_id", 'coverAttachmentId', x."cover_attachment_id", 'approvalId', x."approval_id", 'approvalStatus', null::text, 'createdBy', x."created_by", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) as j, jsonb_build_array((coalesce(x."published_at", '-infinity'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (
          coalesce(x."published_at", '-infinity'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."published_at", '-infinity'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."published_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."published_at", '-infinity'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."content_entries" x
      where x."org_id" = list_content_entries.tenant
        and (
      not (
        v_filters -> 'type' is not null
        and jsonb_typeof(v_filters -> 'type') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'type') = 'array'
          and jsonb_array_length(v_filters -> 'type') = 0
        )
      )
      or x."type"::text = any((case
        when jsonb_typeof(v_filters -> 'type') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'type'))
        else array[v_filters ->> 'type']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'locale' is not null
        and jsonb_typeof(v_filters -> 'locale') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'locale') = 'array'
          and jsonb_array_length(v_filters -> 'locale') = 0
        )
      )
      or x."locale"::text = any((case
        when jsonb_typeof(v_filters -> 'locale') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'locale'))
        else array[v_filters ->> 'locale']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'translationGroupId' is not null
        and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'translationGroupId') = 'array'
          and jsonb_array_length(v_filters -> 'translationGroupId') = 0
        )
      )
      or x."translation_group_id" = any((case
        when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'translationGroupId'))
        else array[v_filters ->> 'translationGroupId']
      end)::uuid[])
    )
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."list_content_entries"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."list_content_entries"(uuid, jsonb) to authenticated, service_role;

-- Publishes an entry now: sets it live, records a frozen "published" version
-- when versions is installed and writes content_entry.published. Publish,
-- the approval and the scheduler call it; it isn't granted to anyone.
create or replace function "better_supabase"."content_entry_go_live"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = content_entry_go_live.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_content_entry_publish"(uuid, uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::uuid)', v_hook::oid::regproc)
        using v_row."id", v_row."org_id";
    end if;
  end;
  update "better_supabase"."content_entries" x set
    "status" = 'published',
    "published_at" = now(),
    "publish_at" = null,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_content_entry_publish"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_row."id";
    end if;
  end;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."content_entry_go_live"(uuid) from public, anon, authenticated;

-- Publishes an entry now. With options.requireApproval a writer's call opens
-- a publish request instead, and the entry goes live once it is approved.
create or replace function "better_supabase"."publish_content_entry"(entry_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_request jsonb;
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = publish_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if v_row."status" = 'published' then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.read'), false))) then
      raise exception 'not allowed to read content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  return "better_supabase"."content_entry_go_live"(v_row."id");
end;
$$;
revoke execute on function "better_supabase"."publish_content_entry"(uuid) from public, anon;
grant execute on function "better_supabase"."publish_content_entry"(uuid) to authenticated, service_role;

-- Schedules an entry to go live at a future time; null unschedules it. With
-- options.requireApproval a writer's call opens a publish request, and the
-- entry is scheduled (or published, once the time has passed) when approved.
create or replace function "better_supabase"."schedule_content_entry"(entry_id uuid, at timestamptz)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
  v_request jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."content_entries" x where x."id" = schedule_content_entry.entry_id for update;
  if not found then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.read'), false))) then
    raise exception 'no such content entry' using errcode = 'P0002', hint = 'CONTENT_NOT_FOUND';
  end if;
  if schedule_content_entry.at is null then
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.write'), false)))
      or (v_row."status" = 'scheduled' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.publish'), false)))) then
      raise exception 'not allowed to unschedule this entry' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
    end if;
    if v_row."status" not in ('draft', 'scheduled') or v_row."publish_at" is null then
      raise exception 'the entry is not scheduled' using errcode = '22023', hint = 'CONTENT_INVALID';
    end if;
    update "better_supabase"."content_entries" x set
      "status" = 'draft',
      "publish_at" = null,
      "approval_id" = case when x."status" = 'draft' then null else x."approval_id" end,
      "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
  end if;
  if v_row."status" = 'published' then
    raise exception 'the entry is already published; archive it before scheduling it again' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  if schedule_content_entry.at <= now() then
    raise exception 'the publish time must be in the future' using errcode = '22023', hint = 'CONTENT_INVALID';
  end if;
  
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_row."org_id" is not null and coalesce(better_supabase.can('tenant', v_row."org_id", 'content.publish'), false))) then
    raise exception 'not allowed to publish content' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  update "better_supabase"."content_entries" x set
    "status" = 'scheduled',
    "publish_at" = schedule_content_entry.at,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."org_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', null::text, 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$$;
revoke execute on function "better_supabase"."schedule_content_entry"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."schedule_content_entry"(uuid, timestamptz) to authenticated, service_role;

-- Runs once a publish request is approved: schedules the entry when its time
-- is still ahead, and publishes it otherwise. Approvals calls it; it isn't
-- granted to anyone.
create or replace function "better_supabase"."content_entry_approved"(entry_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x where x."id" = content_entry_approved.entry_id for update;
  if not found or v_row."status" <> 'draft' or v_row."approval_id" is null then
    return;
  end if;
  if v_row."publish_at" is not null and v_row."publish_at" > now() then
    update "better_supabase"."content_entries" x set "status" = 'scheduled', "updated_at" = now()
    where x."id" = v_row."id"
    returning * into v_row;
    null;
  else
    perform "better_supabase"."content_entry_go_live"(v_row."id");
  end if;
end;
$$;
revoke execute on function "better_supabase"."content_entry_approved"(uuid) from public, anon, authenticated;

-- Publishes the scheduled entries whose time has come, at most 500 a call,
-- and returns how many. The content block's publish timer calls it.
create or replace function "better_supabase"."publish_due_content_entries"()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_count integer := 0;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role publishes due entries' using errcode = '42501', hint = 'CONTENT_FORBIDDEN';
  end if;
  for v_id in
    select x."id" from "better_supabase"."content_entries" x
    where x."status" = 'scheduled' and x."publish_at" <= now()
    order by x."publish_at"
    limit 500
    for update skip locked
  loop
    perform "better_supabase"."content_entry_go_live"(v_id);
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke execute on function "better_supabase"."publish_due_content_entries"() from public, anon, authenticated;
grant execute on function "better_supabase"."publish_due_content_entries"() to service_role;

-- A published entry by type, slug and locale, or null. A slug the locale
-- lacks falls back to the default locale. Each entry lists its published
-- translations.
create or replace function "better_supabase"."public_content_entry"(tenant uuid, type text, slug text, locale text default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_locale text := coalesce(nullif(public_content_entry.locale, ''), 'en');
  v_row "better_supabase"."content_entries";
begin
  select * into v_row from "better_supabase"."content_entries" x
  where x."org_id" = public_content_entry.tenant
    and x."type" = public_content_entry.type
    and x."slug" = public_content_entry.slug
    and x."locale" in (v_locale, 'en')
    and x."status" = 'published' and x."published_at" <= now()
  order by (x."locale" = v_locale) desc
  limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'coverAttachmentId', v_row."cover_attachment_id", 'translationGroupId', v_row."translation_group_id", 'publishedAt', v_row."published_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', v_row."ai_generated_at", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object(
    'body', v_row."body",
    'translations', (
      select coalesce(jsonb_agg(jsonb_build_object('locale', t."locale", 'slug', t."slug") order by t."locale"), '[]'::jsonb)
      from "better_supabase"."content_entries" t
      where t."org_id" = v_row."org_id" and t."translation_group_id" = v_row."translation_group_id"
        and t."id" <> v_row."id" and t."status" = 'published' and t."published_at" <= now()
    )
  );
end;
$$;
revoke all on function "better_supabase"."public_content_entry"(uuid, text, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."public_content_entry"(uuid, text, text, text) to anon, authenticated, service_role;

-- Published entries of a type (all types when null) in a locale (the default
-- when null), newest first, without their bodies. page_size is 1 to 100
-- (default 20); before and before_id (the last entry's publishedAt and id)
-- page back.

create or replace function "better_supabase"."public_content_entries"(tenant uuid, type text default null, locale text default null, page_size integer default 20, before timestamptz default null, before_id uuid default null)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(q.item order by q.published desc, q.id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'type', x."type", 'locale', x."locale", 'slug', x."slug", 'title', x."title", 'summary', x."summary", 'coverAttachmentId', x."cover_attachment_id", 'translationGroupId', x."translation_group_id", 'publishedAt', x."published_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('generatedAt', x."ai_generated_at", 'reviewedAt', x."ai_reviewed_at")) end) as item, x."published_at" as published, x."id" as id
    from "better_supabase"."content_entries" x
    where x."org_id" = public_content_entries.tenant
      and (public_content_entries.type is null or x."type" = public_content_entries.type)
      and x."locale" = coalesce(nullif(public_content_entries.locale, ''), 'en')
      and x."status" = 'published' and x."published_at" <= now()
      and (public_content_entries.before is null or (x."published_at", x."id") < (public_content_entries.before, coalesce(public_content_entries.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."published_at" desc, x."id" desc
    limit least(greatest(coalesce(public_content_entries.page_size, 20), 1), 100)
  ) q
$$;
revoke all on function "better_supabase"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) from public, anon, authenticated;
grant execute on function "better_supabase"."public_content_entries"(uuid, text, text, integer, timestamptz, uuid) to anon, authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."content_entries" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("org_id" = any(array(select better_supabase.tenant_ids_with('content.read'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."content_entries" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."content_entries" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."content_entries" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at before update on "better_supabase"."content_entries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_142_content.sql
-- better-supabase module: content
-- @bsb-block-data content
-- @bsb-hash sha256:9e4b04eee91188d93428de0eb8cf0821f7e044e4c04ea7a6ee57c72ff277143e
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('content', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
