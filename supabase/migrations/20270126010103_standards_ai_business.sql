-- The six functions are created again below with a new trailing argument that has a default; with
-- the old overload next to them, a named call would be ambiguous.
-- squawk-ignore-file ban-drop-function
-- The checks, the foreign keys and the two partial indexes are on columns this migration adds. Every
-- row holds null or the default, so the scan rejects nothing and the indexes start empty.
-- squawk-ignore-file constraint-missing-not-valid, adding-foreign-key-constraint
-- squawk-ignore-file require-concurrent-index-creation
SET local check_function_bodies = off;

DROP FUNCTION "api"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb);

DROP FUNCTION "api"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text);

DROP FUNCTION "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb);

DROP FUNCTION "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text);

DROP FUNCTION "public"."search_notes"(extensions.vector, integer);

DROP FUNCTION "public"."search_notes_scores"(extensions.vector, integer);

CREATE TABLE "better_supabase"."ai_notice_receipts" (
  "chat_id"        uuid                     NOT NULL,
  "user_id"        uuid                     NOT NULL,
  "notice_version" text                     NOT NULL,
  "locale"         text,
  "shown_at"       timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "ai_notice_receipts_pkey" PRIMARY KEY (chat_id, user_id, notice_version),
  CONSTRAINT "bsb_ai_notice_receipts_locale_check" CHECK (((length(locale) >= 2) AND (length(locale) <= 35))),
  CONSTRAINT "bsb_ai_notice_receipts_notice_version_check" CHECK (((length(notice_version) >= 1) AND (length(notice_version) <= 100)))
);

ALTER TABLE "better_supabase"."ai_notice_receipts"
  ENABLE ROW LEVEL SECURITY;

CREATE TABLE "better_supabase"."eval_calibrations" (
  "id"            uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "tenant_id"     uuid,
  "scorer"        jsonb                    NOT NULL,
  "scorer_hash"   text                     NOT NULL,
  "items"         integer                  NOT NULL,
  "agreed"        integer                  NOT NULL,
  "false_passes"  integer                  NOT NULL,
  "false_fails"   integer                  NOT NULL,
  "agreement_bps" integer                  NOT NULL,
  "created_at"    timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "bsb_eval_calibrations_agreement_bps_check" CHECK (((agreement_bps >= 0) AND (agreement_bps <= 10000))),
  CONSTRAINT "bsb_eval_calibrations_check" CHECK (((agreed >= 0) AND (agreed <= items))),
  CONSTRAINT "bsb_eval_calibrations_false_fails_check" CHECK ((false_fails >= 0)),
  CONSTRAINT "bsb_eval_calibrations_false_passes_check" CHECK ((false_passes >= 0)),
  CONSTRAINT "bsb_eval_calibrations_items_check" CHECK ((items >= 1)),
  CONSTRAINT "bsb_eval_calibrations_scorer_check" CHECK ((jsonb_typeof(scorer) = 'object'::text)),
  CONSTRAINT "eval_calibrations_pkey" PRIMARY KEY (id)
);

ALTER TABLE "better_supabase"."eval_calibrations"
  ENABLE ROW LEVEL SECURITY;

CREATE TABLE "better_supabase"."eval_monitor_scores" (
  "monitor_id" uuid                     NOT NULL,
  "run_id"     uuid                     NOT NULL,
  "scores"     jsonb                    NOT NULL DEFAULT '{}'::jsonb,
  "passed"     boolean                  NOT NULL,
  "error"      text,
  "created_at" timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "bsb_eval_monitor_scores_scores_check" CHECK ((jsonb_typeof(scores) = 'object'::text)),
  CONSTRAINT "eval_monitor_scores_pkey" PRIMARY KEY (monitor_id, run_id)
);

ALTER TABLE "better_supabase"."eval_monitor_scores"
  ENABLE ROW LEVEL SECURITY;

CREATE TABLE "better_supabase"."eval_monitors" (
  "id"              uuid                     NOT NULL DEFAULT gen_random_uuid(),
  "tenant_id"       uuid,
  "name"            text                     NOT NULL,
  "agent_id"        text,
  "sample_bps"      integer                  NOT NULL,
  "scorers"         jsonb                    NOT NULL,
  "alert_below_bps" integer,
  "window_size"     integer                  NOT NULL DEFAULT 100,
  "enabled"         boolean                  NOT NULL DEFAULT true,
  "notified_status" text                     NOT NULL DEFAULT 'ok'::text,
  "created_at"      timestamp with time zone NOT NULL DEFAULT now(),
  CONSTRAINT "bsb_eval_monitors_alert_below_bps_check" CHECK (((alert_below_bps >= 1) AND (alert_below_bps <= 10000))),
  CONSTRAINT "bsb_eval_monitors_name_check" CHECK ((name ~ '^[a-z0-9][a-z0-9_.:/-]{0,127}$'::text)),
  CONSTRAINT "bsb_eval_monitors_notified_status_check" CHECK ((notified_status = ANY (ARRAY['ok'::text, 'failing'::text]))),
  CONSTRAINT "bsb_eval_monitors_sample_bps_check" CHECK (((sample_bps >= 1) AND (sample_bps <= 10000))),
  CONSTRAINT "bsb_eval_monitors_scorers_check" CHECK ((jsonb_typeof(scorers) = 'array'::text)),
  CONSTRAINT "bsb_eval_monitors_window_size_check" CHECK (((window_size >= 20) AND (window_size <= 1000))),
  CONSTRAINT "eval_monitors_pkey" PRIMARY KEY (id)
);

ALTER TABLE "better_supabase"."eval_monitors"
  ENABLE ROW LEVEL SECURITY;

ALTER TABLE "better_supabase"."content_entries"
  ADD COLUMN "ai_model" text;

ALTER TABLE "better_supabase"."content_entries"
  ADD COLUMN "ai_generated_at" timestamp WITH time zone;

ALTER TABLE "better_supabase"."content_entries"
  ADD COLUMN "ai_reviewed_by" uuid;

ALTER TABLE "better_supabase"."content_entries"
  ADD COLUMN "ai_reviewed_at" timestamp WITH time zone;

ALTER TABLE "better_supabase"."e_invoice_deliveries"
  ADD COLUMN "response_code" text;

ALTER TABLE "better_supabase"."eval_items"
  ADD COLUMN "split" text NOT NULL DEFAULT 'main'::text;

ALTER TABLE "better_supabase"."eval_runs"
  ADD COLUMN "split" text NOT NULL DEFAULT 'main'::text;

ALTER TABLE "better_supabase"."posts"
  ADD COLUMN "ai_model" text;

ALTER TABLE "better_supabase"."posts"
  ADD COLUMN "ai_generated_at" timestamp WITH time zone;

ALTER TABLE "better_supabase"."posts"
  ADD COLUMN "ai_reviewed_by" uuid;

ALTER TABLE "better_supabase"."posts"
  ADD COLUMN "ai_reviewed_at" timestamp WITH time zone;

CREATE OR REPLACE FUNCTION api.acknowledge_eval_monitor_status (
  monitor uuid,
  status  text
)
  RETURNS void
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."acknowledge_eval_monitor_status"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.create_eval_run (
  dataset        uuid,
  prompt_name    text,
  prompt_version integer,
  model          text,
  scorers        jsonb   DEFAULT '[]'::jsonb,
  config         jsonb   DEFAULT '{}'::jsonb,
  split          text    DEFAULT 'main'::text,
  calibration    jsonb   DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."create_eval_run"($1, $2, $3, $4, $5, $6, $7, $8) $function$;

CREATE OR REPLACE FUNCTION api.data_export_columns (
  id uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."data_export_columns"($1) $function$;

CREATE OR REPLACE FUNCTION api.get_eval_calibration (
  scorer jsonb,
  tenant uuid  DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."get_eval_calibration"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.get_eval_monitor (
  monitor uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."get_eval_monitor"($1) $function$;

CREATE OR REPLACE FUNCTION api.get_eval_monitor_health (
  monitor uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."get_eval_monitor_health"($1) $function$;

CREATE OR REPLACE FUNCTION api.knowledge_search (
  tenant          uuid,
  query_embedding extensions.vector DEFAULT NULL::extensions.vector,
  query_text      text              DEFAULT NULL::text,
  scopes          jsonb             DEFAULT NULL::jsonb,
  k               integer           DEFAULT 8,
  filter          jsonb             DEFAULT NULL::jsonb,
  collections     uuid[]            DEFAULT NULL::uuid[],
  priority_order  boolean           DEFAULT true,
  model           text              DEFAULT NULL::text,
  ef_search       integer           DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."knowledge_search"($1, $2, $3, $4, $5, $6, $7, $8, $9, $10) $function$;

CREATE OR REPLACE FUNCTION api.list_ai_notices (
  chat uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_ai_notices"($1) $function$;

CREATE OR REPLACE FUNCTION api.list_eval_monitor_samples (
  monitor  uuid,
  max_rows integer DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_eval_monitor_samples"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.list_eval_monitors (
  tenant   uuid    DEFAULT NULL::uuid,
  max_rows integer DEFAULT 200
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$ select "better_supabase"."list_eval_monitors"($1, $2) $function$;

CREATE OR REPLACE FUNCTION api.probe_knowledge_recall (
  tenant    uuid    DEFAULT NULL::uuid,
  sample    integer DEFAULT 50,
  k         integer DEFAULT 8,
  ef_search integer DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."probe_knowledge_recall"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.record_ai_notice (
  chat    uuid,
  version text,
  locale  text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."record_ai_notice"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.record_e_invoice_response (
  delivery      uuid,
  response_code text,
  reason        text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."record_e_invoice_response"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.record_eval_calibration (
  scorer jsonb,
  labels jsonb,
  tenant uuid  DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."record_eval_calibration"($1, $2, $3) $function$;

CREATE OR REPLACE FUNCTION api.record_eval_monitor_score (
  monitor uuid,
  run     uuid,
  scores  jsonb DEFAULT '{}'::jsonb,
  error   text  DEFAULT NULL::text
)
  RETURNS void
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."record_eval_monitor_score"($1, $2, $3, $4) $function$;

CREATE OR REPLACE FUNCTION api.upsert_eval_monitor (
  name            text,
  sample_bps      integer,
  scorers         jsonb,
  tenant          uuid    DEFAULT NULL::uuid,
  agent           text    DEFAULT NULL::text,
  alert_below_bps integer DEFAULT NULL::integer,
  window_size     integer DEFAULT 100,
  enabled         boolean DEFAULT true,
  calibration     jsonb   DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE sql
  SET search_path TO ''
  AS $function$ select "better_supabase"."upsert_eval_monitor"($1, $2, $3, $4, $5, $6, $7, $8, $9) $function$;

CREATE OR REPLACE FUNCTION better_supabase.acknowledge_eval_monitor_status (
  monitor uuid,
  status  text
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
begin
  if acknowledge_eval_monitor_status.status not in ('ok', 'failing') then
    raise exception 'status must be ok or failing' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_monitors" x set "notified_status" = acknowledge_eval_monitor_status.status
  where x."id" = acknowledge_eval_monitor_status.monitor;
  if not found then
    raise exception 'No eval monitor %', acknowledge_eval_monitor_status.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.archive_content_entry (
  entry_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
  perform "better_supabase".emit_event('content_entry.archived', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"), 'content-entries/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/content');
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.archive_post (
  post_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."posts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."posts" x where x."id" = archive_post.post_id for update;
  if not found then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.read'), false) and (v_row."moderation_status" = 'visible' or coalesce(v_row."author_id" = (select auth.uid()), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)))) then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)) or coalesce(v_row."author_id" = auth.uid(), false)) then
    raise exception 'not allowed to change this post' using errcode = '42501', hint = 'POST_FORBIDDEN';
  end if;
  if v_row."archived_at" is not null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'mine', coalesce(v_row."author_id" = (select auth.uid()), false), 'title', v_row."title", 'body', v_row."body", 'status', v_row."status", 'moderation', v_row."moderation_status", 'pinnedAt', v_row."pinned_at", 'lockedAt', v_row."locked_at", 'archivedAt', v_row."archived_at", 'mergedIntoId', v_row."merged_into_id", 'replyCount', v_row."reply_count", 'lastActivityAt', v_row."last_activity_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('votes', "better_supabase"."vote_tally"(v_row."tenant_id", 'post', v_row."id"::text));
  end if;
  update "better_supabase"."posts" x set
    "archived_at" = now(),
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('post.archived', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id"), 'posts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/posts');
  perform better_supabase.audit_event(
    event_type => 'post.archived',
    category => 'data',
    target_type => 'post',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'post archived',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'mine', coalesce(v_row."author_id" = (select auth.uid()), false), 'title', v_row."title", 'body', v_row."body", 'status', v_row."status", 'moderation', v_row."moderation_status", 'pinnedAt', v_row."pinned_at", 'lockedAt', v_row."locked_at", 'archivedAt', v_row."archived_at", 'mergedIntoId', v_row."merged_into_id", 'replyCount', v_row."reply_count", 'lastActivityAt', v_row."last_activity_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('votes', "better_supabase"."vote_tally"(v_row."tenant_id", 'post', v_row."id"::text));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.compare_eval_runs (
  base           uuid,
  candidate      uuid,
  score_drop     numeric DEFAULT NULL::numeric,
  allow_mismatch boolean DEFAULT false
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_base "better_supabase"."eval_runs"%rowtype;
  v_candidate "better_supabase"."eval_runs"%rowtype;
  v_base_summary jsonb;
  v_candidate_summary jsonb;
  v_mismatches jsonb;
begin
  select x.* into v_base from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.base;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.base using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  select x.* into v_candidate from "better_supabase"."eval_runs" x where x."id" = compare_eval_runs.candidate;
  if not found then
    raise exception 'No eval run %', compare_eval_runs.candidate using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
  end if;
  if v_base."dataset_id" <> v_candidate."dataset_id" then
    raise exception 'Runs belong to different datasets' using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  select coalesce(jsonb_agg(k.key order by k.key), '[]'::jsonb) into v_mismatches
  from (
    select c.key from unnest(array['temperature', 'topP', 'maxOutputTokens', 'seed']) as c(key)
    where v_base."config" -> c.key is distinct from v_candidate."config" -> c.key
    union all
    select 'split' where v_base."split" <> v_candidate."split"
    union all
    select 'scorers'
    where coalesce(v_base."scorer_hash", encode(extensions.digest(v_base."scorers"::text, 'sha256'), 'hex'))
      is distinct from coalesce(v_candidate."scorer_hash", encode(extensions.digest(v_candidate."scorers"::text, 'sha256'), 'hex'))
  ) k;
  if jsonb_array_length(v_mismatches) > 0 and not coalesce(compare_eval_runs.allow_mismatch, false) then
    raise exception 'The runs differ in %; pass allow_mismatch to compare them anyway', v_mismatches::text using errcode = '22023', hint = 'AI_EVAL_RUN_MISMATCH';
  end if;
  v_base_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.base);
  v_candidate_summary := "better_supabase"."eval_run_summary"(compare_eval_runs.candidate);
  return (
    with joined as materialized (
      select coalesce(b."item_id", c."item_id") as item,
        b."passed" as base_passed, c."passed" as candidate_passed,
        (select avg((e.value ->> 'score')::numeric) from jsonb_each(b."scores") e) as base_score, (select avg((e.value ->> 'score')::numeric) from jsonb_each(c."scores") e) as candidate_score,
        b."output" as base_output, c."output" as candidate_output
      from (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.base) b
      full join (select * from "better_supabase"."eval_results" where "run_id" = compare_eval_runs.candidate) c on c."item_id" = b."item_id"
    ), tagged as (
      select j.*, case
        when j.base_passed is null or j.candidate_passed is null then 'missing'
        when j.base_passed and not j.candidate_passed then 'regression'
        when not j.base_passed and j.candidate_passed then 'improvement'
        when compare_eval_runs.score_drop is not null and j.base_score - j.candidate_score > compare_eval_runs.score_drop then 'regression'
        when compare_eval_runs.score_drop is not null and j.candidate_score - j.base_score > compare_eval_runs.score_drop then 'improvement'
        else 'unchanged' end as kind
      from joined j
    )
    select jsonb_build_object(
      'base', v_base_summary,
      'candidate', v_candidate_summary,
      'mismatches', v_mismatches,
      'pass_rate_delta', round(coalesce((v_candidate_summary ->> 'passRate')::numeric, 0) - coalesce((v_base_summary ->> 'passRate')::numeric, 0), 4),
      'regressions', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score, 'base_output', t.base_output, 'candidate_output', t.candidate_output) order by t.item) filter (where t.kind = 'regression'), '[]'::jsonb),
      'improvements', coalesce(jsonb_agg(jsonb_build_object('item_id', t.item, 'base_score', t.base_score, 'candidate_score', t.candidate_score) order by t.item) filter (where t.kind = 'improvement'), '[]'::jsonb),
      'unchanged', count(*) filter (where t.kind = 'unchanged'),
      'missing', count(*) filter (where t.kind = 'missing')
    )
    from tagged t
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.content_entry_go_live (
  entry_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
  perform "better_supabase".emit_event('content_entry.published', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"), 'content-entries/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/content');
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_content_entry (
  tenant uuid,
  attrs  jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
  perform "better_supabase".emit_event('content_entry.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"), 'content-entries/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/content');
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_eval_items (
  dataset uuid,
  items   jsonb
)
  RETURNS integer
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_count integer;
begin
  if not exists (select 1 from "better_supabase"."eval_datasets" x where x."id" = create_eval_items.dataset) then
    raise exception 'No eval dataset %', create_eval_items.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(create_eval_items.items) is distinct from 'array' then
    raise exception 'items must be a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where jsonb_typeof(e.value) <> 'object' or not (e.value ? 'input')) then
    raise exception 'every item needs an input' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (select 1 from jsonb_array_elements(create_eval_items.items) e where coalesce(e.value ->> 'split', 'main') not in ('main', 'holdout')) then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if (select count(*) from "better_supabase"."eval_items" x where x."dataset_id" = create_eval_items.dataset) + jsonb_array_length(create_eval_items.items) > 5000 then
    raise exception 'A dataset holds at most 5000 items' using errcode = '54000', hint = 'AI_EVAL_DATASET_FULL';
  end if;
  insert into "better_supabase"."eval_items" ("dataset_id", "input", "expected", "metadata", "split")
  select create_eval_items.dataset, e.value -> 'input', e.value -> 'expected', coalesce(e.value -> 'metadata', '{}'::jsonb), coalesce(e.value ->> 'split', 'main')
  from jsonb_array_elements(create_eval_items.items) e;
  get diagnostics v_count = row_count;
  return v_count;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_eval_run (
  dataset        uuid,
  prompt_name    text,
  prompt_version integer,
  model          text,
  scorers        jsonb   DEFAULT '[]'::jsonb,
  config         jsonb   DEFAULT '{}'::jsonb,
  split          text    DEFAULT 'main'::text,
  calibration    jsonb   DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_dataset "better_supabase"."eval_datasets"%rowtype;
  v_row "better_supabase"."eval_runs"%rowtype;
  v_scorers jsonb := coalesce(create_eval_run.scorers, '[]'::jsonb);
  v_config jsonb := coalesce(create_eval_run.config, '{}'::jsonb);
begin
  select x.* into v_dataset from "better_supabase"."eval_datasets" x where x."id" = create_eval_run.dataset;
  if not found then
    raise exception 'No eval dataset %', create_eval_run.dataset using errcode = 'P0002', hint = 'AI_EVAL_DATASET_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scorers) <> 'array' or jsonb_typeof(v_config) <> 'object' then
    raise exception 'scorers must be a JSON array and config a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_scorers) e
    where e.value ->> 'kind' = 'llm_judge' and e.value ->> 'judgeModel' = create_eval_run.model
  ) then
    raise exception 'The judge model % is the model under test', create_eval_run.model using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if coalesce(create_eval_run.split, 'main') not in ('main', 'holdout') then
    raise exception 'split must be main or holdout' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if create_eval_run.calibration is not null then
    if jsonb_typeof(create_eval_run.calibration) <> 'object' or jsonb_typeof(create_eval_run.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(v_scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = v_dataset."tenant_id")
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (create_eval_run.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((create_eval_run.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_runs" ("dataset_id", "tenant_id", "prompt_name", "prompt_version", "model", "config", "scorers", "scorer_hash", "split")
  values (create_eval_run.dataset, v_dataset."tenant_id", create_eval_run.prompt_name, create_eval_run.prompt_version, create_eval_run.model, v_config, v_scorers, encode(extensions.digest(v_scorers::text, 'sha256'), 'hex'), coalesce(create_eval_run.split, 'main'))
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.create_post (
  board_id uuid,
  post     jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_me uuid := auth.uid();
  v_board "better_supabase"."post_boards";
  v_row "better_supabase"."posts";
  v_title text := trim(create_post.post ->> 'title');
  v_body text := coalesce(create_post.post ->> 'body', '');
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_board from "better_supabase"."post_boards" x where x."id" = create_post.board_id;
  if not found then
    raise exception 'no such board' using errcode = 'P0002', hint = 'POST_BOARD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_board."tenant_id", 'posts.read'), false)) then
    raise exception 'no such board' using errcode = 'P0002', hint = 'POST_BOARD_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (v_board."tenant_id" is not null and coalesce(better_supabase.can('tenant', v_board."tenant_id", 'posts.write'), false))) or (v_me is null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'))) then
    raise exception 'not allowed to post on this board' using errcode = '42501', hint = 'POST_FORBIDDEN';
  end if;
  if v_board."archived_at" is not null then
    raise exception 'the board is archived' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  if "better_supabase"."moderation_banned"(v_board."tenant_id", v_me) then
    raise exception 'you are banned from posting in this organization' using errcode = '42501', hint = 'POST_FORBIDDEN';
  end if;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'a post needs a title of 1 to 300 characters' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  if length(v_body) > 20000 then
    raise exception 'a post''s body is at most 20000 characters' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  v_ai_origin := create_post.post -> 'aiOrigin';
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
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'POST_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'POST_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  insert into "better_supabase"."posts" ("tenant_id", "board_id", "author_id", "title", "body", "moderation_status", "ai_model", "ai_generated_at", "ai_reviewed_by", "ai_reviewed_at")
  values (v_board."tenant_id", v_board."id", v_me, v_title, v_body, 'visible', v_ai_model, v_ai_generated_at, v_ai_reviewed_by, v_ai_reviewed_at)
  returning * into v_row;
  perform "better_supabase"."moderation_track"(v_row."tenant_id", 'post', v_row."id"::text, v_me, 'visible');
  perform "better_supabase".emit_event('post.created', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id"), 'posts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/posts');
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'mine', coalesce(v_row."author_id" = (select auth.uid()), false), 'title', v_row."title", 'body', v_row."body", 'status', v_row."status", 'moderation', v_row."moderation_status", 'pinnedAt', v_row."pinned_at", 'lockedAt', v_row."locked_at", 'archivedAt', v_row."archived_at", 'mergedIntoId', v_row."merged_into_id", 'replyCount', v_row."reply_count", 'lastActivityAt', v_row."last_activity_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('votes', "better_supabase"."vote_tally"(v_row."tenant_id", 'post', v_row."id"::text));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.data_export_columns (
  id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
declare
  v_row "better_supabase"."data_exports";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service role runs exports' using errcode = '42501', hint = 'DATA_EXPORT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."data_exports" x where x."id" = data_export_columns.id and x."status" = 'running';
  if v_row."id" is null then
    raise exception 'No running export has this id' using errcode = 'P0002', hint = 'DATA_EXPORT_NOT_FOUND';
  end if;
  return (
    with listed as (
      select t.name, coalesce(t.omit, '{}') as omit, to_regclass(t.tbl) as oid
      from "better_supabase"."data_lifecycle_tables"() t
      where t.subject = v_row."subject" and t.exported and to_regclass(t.tbl) is not null
    )
    select coalesce(jsonb_agg(jsonb_build_object(
      'name', l.name,
      'columns', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'name', a.attname,
          'type', pg_catalog.format_type(b.oid, null),
          'nullable', not (a.attnotnull or t.typnotnull),
          'values', (
            select jsonb_agg(v.enumlabel order by v.enumsortorder)
            from pg_catalog.pg_enum v where v.enumtypid in (b.oid, b.typelem)
          )
        ) order by a.attnum), '[]'::jsonb)
        from pg_catalog.pg_attribute a
        join pg_catalog.pg_type t on t.oid = a.atttypid
        join pg_catalog.pg_type b on b.oid = case when t.typtype = 'd' then t.typbasetype else t.oid end
        where a.attrelid = l.oid and a.attnum > 0 and not a.attisdropped and a.attname <> all (l.omit)
      ),
      'keyColumns', (
        select coalesce(jsonb_agg(a.attname order by k.ord), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        cross join lateral unnest(c.conkey) with ordinality as k(attnum, ord)
        join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
        where c.conrelid = l.oid and c.contype = 'p'
      ),
      'references', (
        select coalesce(jsonb_agg(jsonb_build_object(
          'table', o.name,
          'columns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.conkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.attnum
          ),
          'targetColumns', (
            select jsonb_agg(a.attname order by k.ord)
            from unnest(c.confkey) with ordinality as k(attnum, ord)
            join pg_catalog.pg_attribute a on a.attrelid = c.confrelid and a.attnum = k.attnum
          )
        ) order by c.conname), '[]'::jsonb)
        from pg_catalog.pg_constraint c
        join listed o on o.oid = c.confrelid
        where c.conrelid = l.oid and c.contype = 'f' and c.conparentid = 0
      )
    ) order by l.name), '[]'::jsonb)
    from listed l
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.data_lifecycle_tables()
  RETURNS TABLE (
    subject  text,
    name     text,
    tbl      text,
    col      text,
    purge    boolean,
    omit     text[],
    exported boolean
  )
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select t.subject, t.name, t.tbl, t.col, t.purge,
    t.omit || array(
      select a.attname::text
      from pg_catalog.pg_attribute a
      where a.attrelid = to_regclass(t.tbl)
        and a.attnum > 0
        and not a.attisdropped
        and a.attname ~* 'token|secret|_hash|password|api_key|license_key'
        and a.attname <> t.col
        and not a.attname = any(t.omit)
      order by a.attnum
    ) as omit,
    t.exported
  from (
  select * from (values
    ('user', 'better_supabase.audit_events', '"better_supabase"."audit_events"', 'actor_id', false, array['old_record', 'new_record', 'impersonated_by', 'impersonation_reason', 'support_session_id']::text[], true),
    ('user', 'public.memberships', '"public"."memberships"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.platform_roles', '"better_supabase"."platform_roles"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.profiles', '"better_supabase"."profiles"', 'id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_recipients', '"better_supabase"."notification_recipients"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_subscriptions', '"better_supabase"."notification_subscriptions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_preferences', '"better_supabase"."notification_preferences"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_digests', '"better_supabase"."notification_digests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.notification_suppressions', '"better_supabase"."notification_suppressions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.user_settings', '"better_supabase"."user_settings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.usage_history', '"better_supabase"."usage_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.flag_overrides', '"better_supabase"."flag_overrides"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_nodes', '"better_supabase"."drive_nodes"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_drives', '"better_supabase"."drive_drives"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.drive_connections', '"better_supabase"."drive_connections"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.guests', '"better_supabase"."guests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.attachments', '"better_supabase"."attachments"', 'uploaded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.attachment_versions', '"better_supabase"."attachment_versions"', 'uploaded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.scim_users', '"better_supabase"."scim_users"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.enrollment_programs', '"better_supabase"."enrollment_programs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.enrollments', '"better_supabase"."enrollments"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.waitlist_entries', '"better_supabase"."waitlist_entries"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.invite_code_redemptions', '"better_supabase"."invite_code_redemptions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.announcement_dismissals', '"better_supabase"."announcement_dismissals"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.streams', '"better_supabase"."streams"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_runs', '"better_supabase"."workflow_runs"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_schedules', '"better_supabase"."workflow_schedules"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_start_requests', '"better_supabase"."workflow_start_requests"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_definitions', '"better_supabase"."workflow_definitions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_opt_outs', '"better_supabase"."workflow_opt_outs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.workflow_definition_grants', '"better_supabase"."workflow_definition_grants"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_members', '"better_supabase"."inbox_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_team_members', '"better_supabase"."inbox_team_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.scheduled_inbox_messages', '"better_supabase"."scheduled_inbox_messages"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inbox_drafts', '"better_supabase"."inbox_drafts"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_projects', '"better_supabase"."ai_projects"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chats', '"better_supabase"."ai_chats"', 'owner_id', true, array['search_tsv']::text[], true),
    ('user', 'better_supabase.ai_chat_participants', '"better_supabase"."ai_chat_participants"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chat_links', '"better_supabase"."ai_chat_links"', 'created_by', true, array['salt']::text[], true),
    ('user', 'better_supabase.ai_messages', '"better_supabase"."ai_messages"', 'owner_id', true, array['search_tsv']::text[], true),
    ('user', 'better_supabase.ai_runs', '"better_supabase"."ai_runs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_tool_approvals', '"better_supabase"."ai_tool_approvals"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_pending_inputs', '"better_supabase"."ai_pending_inputs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_message_feedback', '"better_supabase"."ai_message_feedback"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_notice_receipts', '"better_supabase"."ai_notice_receipts"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_chat_shares', '"better_supabase"."ai_chat_shares"', 'created_by', true, array['token_hash']::text[], true),
    ('user', 'better_supabase.ai_moderation_events', '"better_supabase"."ai_moderation_events"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_steps', '"better_supabase"."ai_run_steps"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_events', '"better_supabase"."ai_run_events"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_run_handoffs', '"better_supabase"."ai_run_handoffs"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_sandboxes', '"better_supabase"."ai_sandboxes"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_harness_sessions', '"better_supabase"."ai_harness_sessions"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_files', '"better_supabase"."ai_files"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_documents', '"better_supabase"."ai_documents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_suggestions', '"better_supabase"."ai_suggestions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_documents', '"better_supabase"."knowledge_documents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_feedback', '"better_supabase"."knowledge_feedback"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.knowledge_collection_grants', '"better_supabase"."knowledge_collection_grants"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.memories', '"better_supabase"."memories"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.memory_message_embeddings', '"better_supabase"."memory_message_embeddings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agents', '"better_supabase"."agents"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_installs', '"better_supabase"."agent_installs"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_ratings', '"better_supabase"."agent_ratings"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.connector_grants', '"better_supabase"."connector_grants"', 'user_id', true, array['credential_ref']::text[], true),
    ('user', 'better_supabase.connector_sessions', '"better_supabase"."connector_sessions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_scheduled_tasks', '"better_supabase"."ai_scheduled_tasks"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_task_runs', '"better_supabase"."ai_task_runs"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.push_devices', '"better_supabase"."push_devices"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.ai_batches', '"better_supabase"."ai_batches"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.teams', '"better_supabase"."teams"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.team_members', '"better_supabase"."team_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.status_history', '"better_supabase"."status_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.share_links', '"better_supabase"."share_links"', 'created_by', true, array['token_hash', 'password_hash']::text[], true),
    ('user', 'better_supabase.reminders', '"better_supabase"."reminders"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.import_runs', '"better_supabase"."import_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.subject_members', '"better_supabase"."subject_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.saved_view_preferences', '"better_supabase"."saved_view_preferences"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.bulk_runs', '"better_supabase"."bulk_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_events', '"better_supabase"."calendar_events"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_attendees', '"better_supabase"."calendar_attendees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.calendar_working_hours', '"better_supabase"."calendar_working_hours"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.bookings', '"better_supabase"."bookings"', 'customer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_waitlist_entries', '"better_supabase"."booking_waitlist_entries"', 'customer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_pencils', '"better_supabase"."booking_pencils"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.booking_loan_cars', '"better_supabase"."booking_loan_cars"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.versions', '"better_supabase"."versions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.trash_items', '"better_supabase"."trash_items"', 'trashed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.reactions', '"better_supabase"."reactions"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.custom_emoji', '"better_supabase"."custom_emoji"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_requests', '"better_supabase"."approval_requests"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_decisions', '"better_supabase"."approval_decisions"', 'approver', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_items', '"better_supabase"."approval_items"', 'decided_by', true, '{}'::text[], true),
    ('user', 'better_supabase.approval_links', '"better_supabase"."approval_links"', 'approver', true, array['token_hash']::text[], false),
    ('user', 'better_supabase.approval_policies', '"better_supabase"."approval_policies"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.access_requests', '"better_supabase"."access_requests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.documents', '"better_supabase"."documents"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_updates', '"better_supabase"."document_updates"', 'actor', true, '{}'::text[], true),
    ('user', 'better_supabase.document_suggestions', '"better_supabase"."document_suggestions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.ledger_accounts', '"better_supabase"."ledger_accounts"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.carts', '"better_supabase"."carts"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.forms', '"better_supabase"."forms"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.form_versions', '"better_supabase"."form_versions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.form_submissions', '"better_supabase"."form_submissions"', 'respondent_id', true, '{}'::text[], true),
    ('user', 'better_supabase.signature_requests', '"better_supabase"."signature_requests"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.signatures', '"better_supabase"."signatures"', 'signer', true, '{}'::text[], true),
    ('user', 'better_supabase.signature_proofs', '"better_supabase"."signature_proofs"', 'signer', true, '{}'::text[], true),
    ('user', 'better_supabase.time_entries', '"better_supabase"."time_entries"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.timesheets', '"better_supabase"."timesheets"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.identity_links', '"better_supabase"."identity_links"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.identity_link_codes', '"better_supabase"."identity_link_codes"', 'user_id', true, '{}'::text[], false),
    ('user', 'better_supabase.template_schedules', '"better_supabase"."template_schedules"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.deals', '"better_supabase"."deals"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.deal_members', '"better_supabase"."deal_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.application_scorecards', '"better_supabase"."application_scorecards"', 'reviewer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.work_items', '"better_supabase"."work_items"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_item_claims', '"better_supabase"."work_item_claims"', 'holder_id', true, '{}'::text[], false),
    ('user', 'better_supabase.work_item_checklist_items', '"better_supabase"."work_item_checklist_items"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_item_assignees', '"better_supabase"."work_item_assignees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.pipeline_stage_history', '"better_supabase"."pipeline_stage_history"', 'actor_id', true, '{}'::text[], true),
    ('user', 'better_supabase.activities', '"better_supabase"."activities"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.quotes', '"better_supabase"."quotes"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.employees', '"better_supabase"."employees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.employee_private_details', '"better_supabase"."employee_private_details"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.subject_collections', '"better_supabase"."subject_collections"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.collection_favorites', '"better_supabase"."collection_favorites"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.collection_star_folders', '"better_supabase"."collection_star_folders"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.saved_items', '"better_supabase"."saved_items"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_reports', '"better_supabase"."moderation_reports"', 'reporter_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_bans', '"better_supabase"."moderation_bans"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_notices', '"better_supabase"."moderation_notices"', 'notifier_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_flaggers', '"better_supabase"."moderation_flaggers"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.moderation_appeals', '"better_supabase"."moderation_appeals"', 'appellant_id', true, '{}'::text[], true),
    ('user', 'better_supabase.reviews', '"better_supabase"."reviews"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.leave_requests', '"better_supabase"."leave_requests"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.assets', '"better_supabase"."assets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.asset_vehicle_reports', '"better_supabase"."asset_vehicle_reports"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.score_models', '"better_supabase"."score_models"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.score_model_versions', '"better_supabase"."score_model_versions"', 'saved_by', true, '{}'::text[], true),
    ('user', 'better_supabase.passes', '"better_supabase"."passes"', 'holder_id', true, '{}'::text[], true),
    ('user', 'better_supabase.hours_cards', '"better_supabase"."hours_cards"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.hours_approvals', '"better_supabase"."hours_approvals"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.leases', '"better_supabase"."leases"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.expense_reports', '"better_supabase"."expense_reports"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.pledges', '"better_supabase"."pledges"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.donations', '"better_supabase"."donations"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_orders', '"better_supabase"."work_orders"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_routes', '"better_supabase"."dispatch_routes"', 'technician_id', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_bookings', '"better_supabase"."dispatch_bookings"', 'technician_id', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_booking_journals', '"better_supabase"."dispatch_booking_journals"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_order_postings', '"better_supabase"."work_order_postings"', 'posted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dispatch_route_proposals', '"better_supabase"."dispatch_route_proposals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.work_order_parts', '"better_supabase"."work_order_parts"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.shipments', '"better_supabase"."shipments"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.contracts', '"better_supabase"."contracts"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.contract_coverages', '"better_supabase"."contract_coverages"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.control_evidence', '"better_supabase"."control_evidence"', 'collected_by', true, '{}'::text[], true),
    ('user', 'better_supabase.incident_updates', '"better_supabase"."incident_updates"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.incident_regulatory_filings', '"better_supabase"."incident_regulatory_filings"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.courses', '"better_supabase"."courses"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.course_lesson_progress', '"better_supabase"."course_lesson_progress"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.course_certificates', '"better_supabase"."course_certificates"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.conversations', '"better_supabase"."conversations"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.conversation_members', '"better_supabase"."conversation_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.messages', '"better_supabase"."messages"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.message_edits', '"better_supabase"."message_edits"', 'edited_by', true, '{}'::text[], true),
    ('user', 'better_supabase.thread_reads', '"better_supabase"."thread_reads"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.channels', '"better_supabase"."channels"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.mail_accounts', '"better_supabase"."mail_accounts"', 'user_id', true, array['credential_ref']::text[], true),
    ('user', 'better_supabase.assignment_queue_members', '"better_supabase"."assignment_queue_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.sequences', '"better_supabase"."sequences"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.post_boards', '"better_supabase"."post_boards"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.posts', '"better_supabase"."posts"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.content_entries', '"better_supabase"."content_entries"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.risk_assessments', '"better_supabase"."risk_assessments"', 'assessed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_assignments', '"better_supabase"."shift_assignments"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_swaps', '"better_supabase"."shift_swaps"', 'from_id', true, '{}'::text[], true),
    ('user', 'better_supabase.shift_availability', '"better_supabase"."shift_availability"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.acknowledgements', '"better_supabase"."acknowledgements"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.acknowledgement_notices', '"better_supabase"."acknowledgement_notices"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.consent_signals', '"better_supabase"."consent_signals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.observations', '"better_supabase"."observations"', 'performer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.care_plan_evaluations', '"better_supabase"."care_plan_evaluations"', 'author_id', true, '{}'::text[], true),
    ('user', 'better_supabase.inspection_members', '"better_supabase"."inspection_members"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.meeting_attendees', '"better_supabase"."meeting_attendees"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.payroll_lines', '"better_supabase"."payroll_lines"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.maintenance_meter_readings', '"better_supabase"."maintenance_meter_readings"', 'read_by', true, '{}'::text[], true),
    ('user', 'better_supabase.maintenance_calibrations', '"better_supabase"."maintenance_calibrations"', 'performed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claims', '"better_supabase"."warranty_claims"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claim_feedback', '"better_supabase"."warranty_claim_feedback"', 'recorded_by', true, '{}'::text[], true),
    ('user', 'better_supabase.warranty_claim_credits', '"better_supabase"."warranty_claim_credits"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.dam_usage_rights', '"better_supabase"."dam_usage_rights"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lims_samples', '"better_supabase"."lims_samples"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lims_results', '"better_supabase"."lims_results"', 'tested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_cycles', '"better_supabase"."appraisal_cycles"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisals', '"better_supabase"."appraisals"', 'appraisee_id', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_reviews', '"better_supabase"."appraisal_reviews"', 'reviewer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.appraisal_calibrations', '"better_supabase"."appraisal_calibrations"', 'calibrated_by', true, '{}'::text[], true),
    ('user', 'better_supabase.pick_waves', '"better_supabase"."pick_waves"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.pick_lists', '"better_supabase"."pick_lists"', 'assignee_id', true, '{}'::text[], true),
    ('user', 'better_supabase.tyre_sets', '"better_supabase"."tyre_sets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.rfqs', '"better_supabase"."rfqs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.rfq_quotes', '"better_supabase"."rfq_quotes"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_sessions', '"better_supabase"."till_sessions"', 'opened_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_movements', '"better_supabase"."till_movements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_counts', '"better_supabase"."till_counts"', 'counted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.till_deposits', '"better_supabase"."till_deposits"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.care_alerts', '"better_supabase"."care_alerts"', 'decided_by', true, '{}'::text[], true),
    ('user', 'better_supabase.periods', '"better_supabase"."periods"', 'closed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.deadlines', '"better_supabase"."deadlines"', 'satisfied_by', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_payout_assignments', '"better_supabase"."commission_payout_assignments"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_clawbacks', '"better_supabase"."commission_clawbacks"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_assignments', '"better_supabase"."commission_assignments"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commissions', '"better_supabase"."commissions"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.commission_statements', '"better_supabase"."commission_statements"', 'seller_id', true, '{}'::text[], true),
    ('user', 'better_supabase.referral_codes', '"better_supabase"."referral_codes"', 'referrer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.referrals', '"better_supabase"."referrals"', 'referrer_id', true, '{}'::text[], true),
    ('user', 'better_supabase.prescriptions', '"better_supabase"."prescriptions"', 'prescriber_id', true, '{}'::text[], true),
    ('user', 'better_supabase.checkout_sessions', '"better_supabase"."checkout_sessions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.agent_mandates', '"better_supabase"."agent_mandates"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.advisory_products', '"better_supabase"."advisory_products"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.vex_statements', '"better_supabase"."vex_statements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.advisories', '"better_supabase"."advisories"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.record_shares', '"better_supabase"."record_shares"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.rentals', '"better_supabase"."rentals"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.financing_agreements', '"better_supabase"."financing_agreements"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.subscriptions', '"better_supabase"."subscriptions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.value_wallets', '"better_supabase"."value_wallets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.lifecycle_documents', '"better_supabase"."lifecycle_documents"', 'submitted_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_links', '"better_supabase"."document_links"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.document_closures', '"better_supabase"."document_closures"', 'closed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.letterheads', '"better_supabase"."letterheads"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.print_formats', '"better_supabase"."print_formats"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.printed_documents', '"better_supabase"."printed_documents"', 'printed_by', true, '{}'::text[], true),
    ('user', 'better_supabase.reports', '"better_supabase"."reports"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.report_dashboards', '"better_supabase"."report_dashboards"', 'owner_id', true, '{}'::text[], true),
    ('user', 'better_supabase.report_exports', '"better_supabase"."report_exports"', 'requested_by', true, '{}'::text[], true),
    ('user', 'better_supabase.campaigns', '"better_supabase"."campaigns"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.campaign_suppressions', '"better_supabase"."campaign_suppressions"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.calls', '"better_supabase"."calls"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.row_scopes', '"better_supabase"."row_scopes"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.attendance_records', '"better_supabase"."attendance_records"', 'user_id', true, '{}'::text[], true),
    ('user', 'better_supabase.sick_leave_cases', '"better_supabase"."sick_leave_cases"', 'reported_by', true, '{}'::text[], true),
    ('user', 'better_supabase.time_rule_profiles', '"better_supabase"."time_rule_profiles"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.time_rule_runs', '"better_supabase"."time_rule_runs"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.project_budgets', '"better_supabase"."project_budgets"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.project_change_orders', '"better_supabase"."project_change_orders"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.connections', '"better_supabase"."connections"', 'user_id', true, array['refresh_claim', 'credential_ref']::text[], true),
    ('user', 'better_supabase.payments', '"better_supabase"."payments"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_refunds', '"better_supabase"."payment_refunds"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_methods', '"better_supabase"."payment_methods"', 'created_by', true, '{}'::text[], true),
    ('user', 'better_supabase.payment_mandates', '"better_supabase"."payment_mandates"', 'created_by', true, '{}'::text[], true),
    ('organization', 'better_supabase.audit_events', '"better_supabase"."audit_events"', 'tenant_id', false, array['old_record', 'new_record', 'impersonated_by', 'impersonation_reason', 'support_session_id']::text[], true),
    ('organization', 'public.memberships', '"public"."memberships"', 'organization_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invitations', '"better_supabase"."invitations"', 'tenant_id', true, array['token_hash']::text[], true),
    ('organization', 'better_supabase.sign_in_policies', '"better_supabase"."sign_in_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.permission_overrides', '"better_supabase"."permission_overrides"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.support_sessions', '"better_supabase"."support_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.support_requests', '"better_supabase"."support_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.outbox_events', '"better_supabase"."outbox_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_events', '"better_supabase"."notification_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_recipients', '"better_supabase"."notification_recipients"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_deliveries', '"better_supabase"."notification_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_delivery_events', '"better_supabase"."notification_delivery_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_subscriptions', '"better_supabase"."notification_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_preferences', '"better_supabase"."notification_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.notification_digests', '"better_supabase"."notification_digests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.webhook_endpoints', '"better_supabase"."webhook_endpoints"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.webhook_endpoint_secrets', '"better_supabase"."webhook_endpoint_secrets"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.webhook_deliveries', '"better_supabase"."webhook_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incoming_webhooks', '"better_supabase"."incoming_webhooks"', 'tenant', true, array['token_hash', 'secret', 'secret_id', 'previous_secret', 'previous_secret_id']::text[], true),
    ('organization', 'better_supabase.api_keys', '"better_supabase"."api_keys"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.organization_settings', '"better_supabase"."organization_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_counters', '"better_supabase"."usage_counters"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_events', '"better_supabase"."usage_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_history', '"better_supabase"."usage_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_distinct', '"better_supabase"."usage_distinct"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_billed_periods', '"better_supabase"."usage_billed_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.usage_quotas', '"better_supabase"."usage_quotas"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_native_subscriptions', '"better_supabase"."billing_native_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_customers', '"better_supabase"."billing_customers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_subscriptions', '"better_supabase"."billing_subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.flag_overrides', '"better_supabase"."flag_overrides"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_nodes', '"better_supabase"."drive_nodes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_grants', '"better_supabase"."drive_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_drives', '"better_supabase"."drive_drives"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_drive_grants', '"better_supabase"."drive_drive_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_connections', '"better_supabase"."drive_connections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.drive_node_texts', '"better_supabase"."drive_node_texts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guests', '"better_supabase"."guests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guest_grants', '"better_supabase"."guest_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.comment_tasks', '"better_supabase"."comment_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachments', '"better_supabase"."attachments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachment_document_types', '"better_supabase"."attachment_document_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attachment_versions', '"better_supabase"."attachment_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.retention_policies', '"better_supabase"."retention_policies"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.retention_log', '"better_supabase"."retention_log"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.data_subject_requests', '"better_supabase"."data_subject_requests"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_retention_settings', '"better_supabase"."fiscal_retention_settings"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_retained', '"better_supabase"."fiscal_retained"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.fiscal_archive', '"better_supabase"."fiscal_archive"', 'tenant_id', false, '{}'::text[], false),
    ('organization', 'better_supabase.sso_domains', '"better_supabase"."sso_domains"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sso_providers', '"better_supabase"."sso_providers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_users', '"better_supabase"."scim_users"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_groups', '"better_supabase"."scim_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scim_group_roles', '"better_supabase"."scim_group_roles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollment_programs', '"better_supabase"."enrollment_programs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollments', '"better_supabase"."enrollments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrollment_steps', '"better_supabase"."enrollment_steps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invite_codes', '"better_supabase"."invite_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.streams', '"better_supabase"."streams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_runs', '"better_supabase"."workflow_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_schedules', '"better_supabase"."workflow_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_start_requests', '"better_supabase"."workflow_start_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_definitions', '"better_supabase"."workflow_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_opt_outs', '"better_supabase"."workflow_opt_outs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.workflow_credentials', '"better_supabase"."workflow_credentials"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.chat_installations', '"better_supabase"."chat_installations"', 'tenant_id', false, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.inboxes', '"better_supabase"."inboxes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_teams', '"better_supabase"."inbox_teams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_conversations', '"better_supabase"."inbox_conversations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_conversation_events', '"better_supabase"."inbox_conversation_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_message_details', '"better_supabase"."inbox_message_details"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_message_deliveries', '"better_supabase"."inbox_message_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_inbound_events', '"better_supabase"."inbox_inbound_events"', 'tenant_id', true, array['headers']::text[], true),
    ('organization', 'better_supabase.inbox_message_templates', '"better_supabase"."inbox_message_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scheduled_inbox_messages', '"better_supabase"."scheduled_inbox_messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inbox_drafts', '"better_supabase"."inbox_drafts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_projects', '"better_supabase"."ai_projects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_chats', '"better_supabase"."ai_chats"', 'tenant_id', true, array['search_tsv']::text[], true),
    ('organization', 'better_supabase.ai_runs', '"better_supabase"."ai_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_tool_approvals', '"better_supabase"."ai_tool_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_tool_policies', '"better_supabase"."ai_tool_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_moderation_events', '"better_supabase"."ai_moderation_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_run_events', '"better_supabase"."ai_run_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_run_handoffs', '"better_supabase"."ai_run_handoffs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_sandboxes', '"better_supabase"."ai_sandboxes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_files', '"better_supabase"."ai_files"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_documents', '"better_supabase"."ai_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_documents', '"better_supabase"."knowledge_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_document_reviews', '"better_supabase"."knowledge_document_reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_feedback', '"better_supabase"."knowledge_feedback"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_collections', '"better_supabase"."knowledge_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.knowledge_collection_grants', '"better_supabase"."knowledge_collection_grants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.memories', '"better_supabase"."memories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.memory_message_embeddings', '"better_supabase"."memory_message_embeddings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agents', '"better_supabase"."agents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_installs', '"better_supabase"."agent_installs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_versions', '"better_supabase"."agent_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.connector_servers', '"better_supabase"."connector_servers"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.connector_grants', '"better_supabase"."connector_grants"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.ai_scheduled_tasks', '"better_supabase"."ai_scheduled_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_task_runs', '"better_supabase"."ai_task_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_cache_entries', '"better_supabase"."ai_cache_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_provider_keys', '"better_supabase"."ai_provider_keys"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.ai_batches', '"better_supabase"."ai_batches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ai_batch_items', '"better_supabase"."ai_batch_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.number_sequences', '"better_supabase"."number_sequences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.number_rules', '"better_supabase"."number_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.teams', '"better_supabase"."teams"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.team_members', '"better_supabase"."team_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tags', '"better_supabase"."tags"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.taggings', '"better_supabase"."taggings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.status_history', '"better_supabase"."status_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.status_stages', '"better_supabase"."status_stages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_lifecycles', '"better_supabase"."subject_lifecycles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_definitions', '"better_supabase"."field_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_values', '"better_supabase"."field_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.share_links', '"better_supabase"."share_links"', 'tenant_id', true, array['token_hash', 'password_hash']::text[], true),
    ('organization', 'better_supabase.recurrence_rules', '"better_supabase"."recurrence_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reminders', '"better_supabase"."reminders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_runs', '"better_supabase"."import_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_records', '"better_supabase"."import_records"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_chunks', '"better_supabase"."import_chunks"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.import_pulls', '"better_supabase"."import_pulls"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.import_mappings', '"better_supabase"."import_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.import_dry_run_keys', '"better_supabase"."import_dry_run_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_members', '"better_supabase"."subject_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shared_views', '"better_supabase"."shared_views"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.saved_view_preferences', '"better_supabase"."saved_view_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.relations', '"better_supabase"."relations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bulk_runs', '"better_supabase"."bulk_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.products', '"better_supabase"."products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_options', '"better_supabase"."product_options"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_option_values', '"better_supabase"."product_option_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variants', '"better_supabase"."product_variants"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variant_values', '"better_supabase"."product_variant_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_price_lists', '"better_supabase"."catalog_price_lists"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_prices', '"better_supabase"."product_prices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_categories', '"better_supabase"."catalog_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_categories', '"better_supabase"."product_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_collections', '"better_supabase"."product_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_products', '"better_supabase"."collection_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_storefronts', '"better_supabase"."catalog_storefronts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_channels', '"better_supabase"."catalog_channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.catalog_channel_products', '"better_supabase"."catalog_channel_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_translations', '"better_supabase"."product_translations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_variant_translations', '"better_supabase"."product_variant_translations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_media', '"better_supabase"."product_media"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_identifiers', '"better_supabase"."product_identifiers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.product_relations', '"better_supabase"."product_relations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.supplier_items', '"better_supabase"."supplier_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.supplier_item_mappings', '"better_supabase"."supplier_item_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_groups', '"better_supabase"."discount_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_group_parties', '"better_supabase"."discount_group_parties"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.discount_rules', '"better_supabase"."discount_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.search_documents', '"better_supabase"."search_documents"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.metric_points', '"better_supabase"."metric_points"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.calendars', '"better_supabase"."calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_events', '"better_supabase"."calendar_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_attendees', '"better_supabase"."calendar_attendees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_event_alarms', '"better_supabase"."calendar_event_alarms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calendar_working_hours', '"better_supabase"."calendar_working_hours"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_resources', '"better_supabase"."booking_resources"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_availability', '"better_supabase"."booking_availability"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_exceptions', '"better_supabase"."booking_exceptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_services', '"better_supabase"."booking_services"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bookings', '"better_supabase"."bookings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_seats', '"better_supabase"."booking_seats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_resource_links', '"better_supabase"."booking_resource_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_policies', '"better_supabase"."booking_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_charges', '"better_supabase"."booking_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_waitlist_entries', '"better_supabase"."booking_waitlist_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_pencils', '"better_supabase"."booking_pencils"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.booking_loan_cars', '"better_supabase"."booking_loan_cars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.versions', '"better_supabase"."versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.trash_items', '"better_supabase"."trash_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reactions', '"better_supabase"."reactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reaction_scores', '"better_supabase"."reaction_scores"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.custom_emoji', '"better_supabase"."custom_emoji"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_requests', '"better_supabase"."approval_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_decisions', '"better_supabase"."approval_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_items', '"better_supabase"."approval_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.approval_links', '"better_supabase"."approval_links"', 'tenant_id', true, array['token_hash']::text[], false),
    ('organization', 'better_supabase.approval_policies', '"better_supabase"."approval_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.access_requests', '"better_supabase"."access_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.documents', '"better_supabase"."documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_updates', '"better_supabase"."document_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_snapshots', '"better_supabase"."document_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_suggestions', '"better_supabase"."document_suggestions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_accounts', '"better_supabase"."ledger_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_transactions', '"better_supabase"."ledger_transactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_entries', '"better_supabase"."ledger_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_balances', '"better_supabase"."ledger_balances"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.ledger_holds', '"better_supabase"."ledger_holds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_locations', '"better_supabase"."inventory_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_levels', '"better_supabase"."stock_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_reservations', '"better_supabase"."stock_reservations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_transfers', '"better_supabase"."stock_transfers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_transfer_lines', '"better_supabase"."stock_transfer_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_orders', '"better_supabase"."purchase_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_order_lines', '"better_supabase"."purchase_order_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_order_tax_lines', '"better_supabase"."purchase_order_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_requisitions', '"better_supabase"."purchase_requisitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.purchase_requisition_lines', '"better_supabase"."purchase_requisition_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_receipts', '"better_supabase"."inventory_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inventory_receipt_lines', '"better_supabase"."inventory_receipt_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_items', '"better_supabase"."stock_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_bins', '"better_supabase"."stock_bins"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_lots', '"better_supabase"."stock_lots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_serials', '"better_supabase"."stock_serials"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_buckets', '"better_supabase"."stock_buckets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_allocations', '"better_supabase"."stock_allocations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_counts', '"better_supabase"."stock_counts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_count_lines', '"better_supabase"."stock_count_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.carts', '"better_supabase"."carts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cart_lines', '"better_supabase"."cart_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_shipping_rates', '"better_supabase"."order_shipping_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.orders', '"better_supabase"."orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_lines', '"better_supabase"."order_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_payments', '"better_supabase"."order_payments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_fulfillments', '"better_supabase"."order_fulfillments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_fulfillment_lines', '"better_supabase"."order_fulfillment_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_returns', '"better_supabase"."order_returns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_return_lines', '"better_supabase"."order_return_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.order_refunds', '"better_supabase"."order_refunds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotions', '"better_supabase"."promotions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotion_codes', '"better_supabase"."promotion_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cart_promotion_codes', '"better_supabase"."cart_promotion_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.promotion_redemptions', '"better_supabase"."promotion_redemptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_discounts', '"better_supabase"."document_discounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forms', '"better_supabase"."forms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_versions', '"better_supabase"."form_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_submissions', '"better_supabase"."form_submissions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.form_answer_keys', '"better_supabase"."form_answer_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signature_requests', '"better_supabase"."signature_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signatures', '"better_supabase"."signatures"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.signature_proofs', '"better_supabase"."signature_proofs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_entries', '"better_supabase"."time_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.timesheets', '"better_supabase"."timesheets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.service_principals', '"better_supabase"."service_principals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.templates', '"better_supabase"."templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_applications', '"better_supabase"."template_applications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_schedules', '"better_supabase"."template_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.template_schedule_runs', '"better_supabase"."template_schedule_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.case_kinds', '"better_supabase"."case_kinds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.cases', '"better_supabase"."cases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.case_actions', '"better_supabase"."case_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deals', '"better_supabase"."deals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_contacts', '"better_supabase"."deal_contacts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_members', '"better_supabase"."deal_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deal_lines', '"better_supabase"."deal_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.job_openings', '"better_supabase"."job_openings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.applications', '"better_supabase"."applications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_scorecards', '"better_supabase"."application_scorecards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.interviews', '"better_supabase"."interviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.job_knockout_questions', '"better_supabase"."job_knockout_questions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_knockout_answers', '"better_supabase"."application_knockout_answers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.application_retention', '"better_supabase"."application_retention"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_items', '"better_supabase"."work_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_claims', '"better_supabase"."work_item_claims"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.work_item_specification_lines', '"better_supabase"."work_item_specification_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_material_lines', '"better_supabase"."work_item_material_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_checklist_items', '"better_supabase"."work_item_checklist_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_item_assignees', '"better_supabase"."work_item_assignees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_projects', '"better_supabase"."work_projects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iterations', '"better_supabase"."iterations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.milestones', '"better_supabase"."milestones"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iteration_cadences', '"better_supabase"."iteration_cadences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.iteration_snapshots', '"better_supabase"."iteration_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipelines', '"better_supabase"."pipelines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_stages', '"better_supabase"."pipeline_stages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_transitions', '"better_supabase"."pipeline_transitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pipeline_stage_history', '"better_supabase"."pipeline_stage_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.companies', '"better_supabase"."companies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.people', '"better_supabase"."people"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.company_people', '"better_supabase"."company_people"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_terms', '"better_supabase"."payment_terms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_delivery_preferences', '"better_supabase"."document_delivery_preferences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.person_identities', '"better_supabase"."person_identities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_locations', '"better_supabase"."party_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_bank_accounts', '"better_supabase"."party_bank_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.party_channels', '"better_supabase"."party_channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.activities', '"better_supabase"."activities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.activity_subjects', '"better_supabase"."activity_subjects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_alternative_sets', '"better_supabase"."quote_alternative_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_alternatives', '"better_supabase"."quote_alternatives"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_line_groups', '"better_supabase"."quote_line_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_line_terms', '"better_supabase"."quote_line_terms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quotes', '"better_supabase"."quotes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_lines', '"better_supabase"."quote_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_versions', '"better_supabase"."quote_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_version_lines', '"better_supabase"."quote_version_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.quote_tax_lines', '"better_supabase"."quote_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoices', '"better_supabase"."invoices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_lines', '"better_supabase"."invoice_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_charges', '"better_supabase"."invoice_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_levels', '"better_supabase"."invoice_dunning_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_runs', '"better_supabase"."invoice_dunning_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_run_items', '"better_supabase"."invoice_dunning_run_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_dunning_history', '"better_supabase"."invoice_dunning_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_allocations', '"better_supabase"."invoice_allocations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_open_items', '"better_supabase"."invoice_open_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_line_sources', '"better_supabase"."invoice_line_sources"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_approval_levels', '"better_supabase"."invoice_approval_levels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_approvals', '"better_supabase"."invoice_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.e_invoice_endpoints', '"better_supabase"."e_invoice_endpoints"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.e_invoice_deliveries', '"better_supabase"."e_invoice_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_policies', '"better_supabase"."sla_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_calendars', '"better_supabase"."sla_calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_escalations', '"better_supabase"."sla_escalations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sla_clocks', '"better_supabase"."sla_clocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.goals', '"better_supabase"."goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employees', '"better_supabase"."employees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employee_private_details', '"better_supabase"."employee_private_details"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.employee_contracts', '"better_supabase"."employee_contracts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_collections', '"better_supabase"."subject_collections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subject_collection_entries', '"better_supabase"."subject_collection_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_favorites', '"better_supabase"."collection_favorites"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.collection_star_folders', '"better_supabase"."collection_star_folders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.saved_items', '"better_supabase"."saved_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hostnames', '"better_supabase"."hostnames"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_items', '"better_supabase"."moderation_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_reports', '"better_supabase"."moderation_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_actions', '"better_supabase"."moderation_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_bans', '"better_supabase"."moderation_bans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_statements', '"better_supabase"."moderation_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_notices', '"better_supabase"."moderation_notices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_flaggers', '"better_supabase"."moderation_flaggers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.moderation_appeals', '"better_supabase"."moderation_appeals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reviews', '"better_supabase"."reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.review_stats', '"better_supabase"."review_stats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leave_types', '"better_supabase"."leave_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leave_requests', '"better_supabase"."leave_requests"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automations', '"better_supabase"."automations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_versions', '"better_supabase"."automation_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_evaluations', '"better_supabase"."automation_evaluations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.automation_occurrences', '"better_supabase"."automation_occurrences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_locations', '"better_supabase"."asset_locations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assets', '"better_supabase"."assets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_assignments', '"better_supabase"."asset_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_vehicles', '"better_supabase"."asset_vehicles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_vehicle_reports', '"better_supabase"."asset_vehicle_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.asset_depreciations', '"better_supabase"."asset_depreciations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.score_models', '"better_supabase"."score_models"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.score_model_versions', '"better_supabase"."score_model_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.scores', '"better_supabase"."scores"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.passes', '"better_supabase"."passes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pass_check_ins', '"better_supabase"."pass_check_ins"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rates', '"better_supabase"."time_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_invoice_entries', '"better_supabase"."time_invoice_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_cards', '"better_supabase"."hours_cards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_card_debits', '"better_supabase"."hours_card_debits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_approvals', '"better_supabase"."hours_approvals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.hours_approval_entries', '"better_supabase"."hours_approval_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_charge_rules', '"better_supabase"."billing_charge_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.billing_charges', '"better_supabase"."billing_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.leases', '"better_supabase"."leases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lease_charges', '"better_supabase"."lease_charges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_categories', '"better_supabase"."expense_categories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_reports', '"better_supabase"."expense_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.expense_lines', '"better_supabase"."expense_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donation_funds', '"better_supabase"."donation_funds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pledges', '"better_supabase"."pledges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donation_receipts', '"better_supabase"."donation_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.donations', '"better_supabase"."donations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_orders', '"better_supabase"."work_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_routes', '"better_supabase"."dispatch_routes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_route_stops', '"better_supabase"."dispatch_route_stops"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_bookings', '"better_supabase"."dispatch_bookings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_booking_journals', '"better_supabase"."dispatch_booking_journals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_postings', '"better_supabase"."work_order_postings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dispatch_route_proposals', '"better_supabase"."dispatch_route_proposals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_phases', '"better_supabase"."work_order_phases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_dependencies', '"better_supabase"."work_order_dependencies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_order_parts', '"better_supabase"."work_order_parts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipments', '"better_supabase"."shipments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_packages', '"better_supabase"."shipment_packages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_tracking_events', '"better_supabase"."shipment_tracking_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shipment_lines', '"better_supabase"."shipment_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.intrastat_lines', '"better_supabase"."intrastat_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contracts', '"better_supabase"."contracts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contract_obligations', '"better_supabase"."contract_obligations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.contract_coverages', '"better_supabase"."contract_coverages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.control_frameworks', '"better_supabase"."control_frameworks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.controls', '"better_supabase"."controls"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.control_evidence', '"better_supabase"."control_evidence"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.evidence_tasks', '"better_supabase"."evidence_tasks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.compliance_policies', '"better_supabase"."compliance_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_components', '"better_supabase"."incident_status_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_component_history', '"better_supabase"."incident_status_component_history"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incidents', '"better_supabase"."incidents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_updates', '"better_supabase"."incident_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_impacts', '"better_supabase"."incident_impacts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_postmortems', '"better_supabase"."incident_postmortems"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_postmortem_actions', '"better_supabase"."incident_postmortem_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_regulatory_profiles', '"better_supabase"."incident_regulatory_profiles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_regulatory_filings', '"better_supabase"."incident_regulatory_filings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.incident_status_pages', '"better_supabase"."incident_status_pages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.courses', '"better_supabase"."courses"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_modules', '"better_supabase"."course_modules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_lessons', '"better_supabase"."course_lessons"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_lesson_progress', '"better_supabase"."course_lesson_progress"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.course_certificates', '"better_supabase"."course_certificates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.conversations', '"better_supabase"."conversations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.conversation_members', '"better_supabase"."conversation_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.messages', '"better_supabase"."messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.message_edits', '"better_supabase"."message_edits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.thread_reads', '"better_supabase"."thread_reads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.message_record_mentions', '"better_supabase"."message_record_mentions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.thread_summaries', '"better_supabase"."thread_summaries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.channels', '"better_supabase"."channels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.timeline_entries', '"better_supabase"."timeline_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_accounts', '"better_supabase"."mail_accounts"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.mail_threads', '"better_supabase"."mail_threads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_messages', '"better_supabase"."mail_messages"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_tracked_links', '"better_supabase"."mail_tracked_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_tracking_events', '"better_supabase"."mail_tracking_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.mail_thread_subjects', '"better_supabase"."mail_thread_subjects"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.segments', '"better_supabase"."segments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.segment_members', '"better_supabase"."segment_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignment_queues', '"better_supabase"."assignment_queues"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignment_queue_members', '"better_supabase"."assignment_queue_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.assignments', '"better_supabase"."assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.enrichments', '"better_supabase"."enrichments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forecast_snapshots', '"better_supabase"."forecast_snapshots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.forecast_snapshot_deals', '"better_supabase"."forecast_snapshot_deals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.field_changes', '"better_supabase"."field_changes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sequences', '"better_supabase"."sequences"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lead_score_checks', '"better_supabase"."lead_score_checks"', 'tenant_id', true, '{}'::text[], false),
    ('organization', 'better_supabase.post_boards', '"better_supabase"."post_boards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.posts', '"better_supabase"."posts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.content_entries', '"better_supabase"."content_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualification_types', '"better_supabase"."qualification_types"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualification_requirements', '"better_supabase"."qualification_requirements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.qualifications', '"better_supabase"."qualifications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risk_matrices', '"better_supabase"."risk_matrices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risks', '"better_supabase"."risks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.risk_assessments', '"better_supabase"."risk_assessments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_templates', '"better_supabase"."shift_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shifts', '"better_supabase"."shifts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_assignments', '"better_supabase"."shift_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_swaps', '"better_supabase"."shift_swaps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.shift_availability', '"better_supabase"."shift_availability"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_codes', '"better_supabase"."tax_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_rates', '"better_supabase"."tax_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.invoice_tax_lines', '"better_supabase"."invoice_tax_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_returns', '"better_supabase"."tax_returns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eu_sales_list_lines', '"better_supabase"."eu_sales_list_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tax_vat_filings', '"better_supabase"."tax_vat_filings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_recognition_schedules', '"better_supabase"."accounting_recognition_schedules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_recognition_rows', '"better_supabase"."accounting_recognition_rows"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_settings', '"better_supabase"."accounting_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_accounts', '"better_supabase"."accounting_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_account_roles', '"better_supabase"."accounting_account_roles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_posting_setup', '"better_supabase"."accounting_posting_setup"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_posting_gaps', '"better_supabase"."accounting_posting_gaps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_rgs_mappings', '"better_supabase"."accounting_rgs_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_import_reports', '"better_supabase"."accounting_import_reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_journals', '"better_supabase"."accounting_journals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_periods', '"better_supabase"."accounting_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entries', '"better_supabase"."accounting_entries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entry_lines', '"better_supabase"."accounting_entry_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimensions', '"better_supabase"."accounting_dimensions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_values', '"better_supabase"."accounting_dimension_values"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_defaults', '"better_supabase"."accounting_dimension_defaults"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_rules', '"better_supabase"."accounting_dimension_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_dimension_blocks', '"better_supabase"."accounting_dimension_blocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_rules', '"better_supabase"."accounting_allocation_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_targets', '"better_supabase"."accounting_allocation_targets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_allocation_runs', '"better_supabase"."accounting_allocation_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_settings', '"better_supabase"."accounting_consolidation_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_entities', '"better_supabase"."accounting_entities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_interentity_accounts', '"better_supabase"."accounting_interentity_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_interentity_links', '"better_supabase"."accounting_interentity_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_rates', '"better_supabase"."accounting_consolidation_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_groups', '"better_supabase"."accounting_consolidation_groups"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_consolidation_members', '"better_supabase"."accounting_consolidation_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_fx_rates', '"better_supabase"."accounting_fx_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_opening_balances', '"better_supabase"."accounting_opening_balances"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_budgets', '"better_supabase"."accounting_budgets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.accounting_budget_lines', '"better_supabase"."accounting_budget_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgement_assignments', '"better_supabase"."acknowledgement_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgements', '"better_supabase"."acknowledgements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.acknowledgement_notices', '"better_supabase"."acknowledgement_notices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_purposes', '"better_supabase"."consent_purposes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consents', '"better_supabase"."consents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_signals', '"better_supabase"."consent_signals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.consent_receipts', '"better_supabase"."consent_receipts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.observation_definitions', '"better_supabase"."observation_definitions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.observations', '"better_supabase"."observations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medications', '"better_supabase"."medications"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medication_orders', '"better_supabase"."medication_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.medication_administrations', '"better_supabase"."medication_administrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plans', '"better_supabase"."care_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_problems', '"better_supabase"."care_plan_problems"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_goals', '"better_supabase"."care_plan_goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_actions', '"better_supabase"."care_plan_actions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_plan_evaluations', '"better_supabase"."care_plan_evaluations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_programs', '"better_supabase"."inspection_programs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspections', '"better_supabase"."inspections"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_members', '"better_supabase"."inspection_members"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.inspection_findings', '"better_supabase"."inspection_findings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.boms', '"better_supabase"."boms"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.work_centers', '"better_supabase"."work_centers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bom_operations', '"better_supabase"."bom_operations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bom_components', '"better_supabase"."bom_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_orders', '"better_supabase"."production_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_order_operations', '"better_supabase"."production_order_operations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.production_consumptions', '"better_supabase"."production_consumptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.stock_lot_links', '"better_supabase"."stock_lot_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_accounts', '"better_supabase"."bank_accounts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_rules', '"better_supabase"."bank_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_statements', '"better_supabase"."bank_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_transactions', '"better_supabase"."bank_transactions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_matches', '"better_supabase"."bank_matches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bank_connections', '"better_supabase"."bank_connections"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.payment_batches', '"better_supabase"."payment_batches"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_batch_items', '"better_supabase"."payment_batch_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meetings', '"better_supabase"."meetings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_attendees', '"better_supabase"."meeting_attendees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_agenda_items', '"better_supabase"."meeting_agenda_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_decisions', '"better_supabase"."meeting_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.meeting_action_items', '"better_supabase"."meeting_action_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.legal_entities', '"better_supabase"."legal_entities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.legal_entity_settings', '"better_supabase"."legal_entity_settings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_products', '"better_supabase"."funding_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_awards', '"better_supabase"."funding_awards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_deliveries', '"better_supabase"."funding_deliveries"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_claims', '"better_supabase"."funding_claims"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.funding_claim_lines', '"better_supabase"."funding_claim_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payroll_runs', '"better_supabase"."payroll_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payroll_lines', '"better_supabase"."payroll_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_plans', '"better_supabase"."maintenance_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_plan_parts', '"better_supabase"."maintenance_plan_parts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_meters', '"better_supabase"."maintenance_meters"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_meter_readings', '"better_supabase"."maintenance_meter_readings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.maintenance_calibrations', '"better_supabase"."maintenance_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claims', '"better_supabase"."warranty_claims"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_lines', '"better_supabase"."warranty_claim_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_feedback', '"better_supabase"."warranty_claim_feedback"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.warranty_claim_credits', '"better_supabase"."warranty_claim_credits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dam_usage_rights', '"better_supabase"."dam_usage_rights"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.dam_renditions', '"better_supabase"."dam_renditions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_templates', '"better_supabase"."document_templates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_text_blocks', '"better_supabase"."document_text_blocks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rendered_documents', '"better_supabase"."rendered_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_methods', '"better_supabase"."lims_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_samples', '"better_supabase"."lims_samples"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lims_results', '"better_supabase"."lims_results"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_cycles', '"better_supabase"."appraisal_cycles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisals', '"better_supabase"."appraisals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_reviews', '"better_supabase"."appraisal_reviews"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_calibrations', '"better_supabase"."appraisal_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_competencies', '"better_supabase"."appraisal_competencies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_review_ratings', '"better_supabase"."appraisal_review_ratings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.appraisal_goals', '"better_supabase"."appraisal_goals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_waves', '"better_supabase"."pick_waves"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_lists', '"better_supabase"."pick_lists"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.pick_lines', '"better_supabase"."pick_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.count_plans', '"better_supabase"."count_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.putaway_rules', '"better_supabase"."putaway_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.bin_slots', '"better_supabase"."bin_slots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tyre_sets', '"better_supabase"."tyre_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.variant_sizes', '"better_supabase"."variant_sizes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfqs', '"better_supabase"."rfqs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_lines', '"better_supabase"."rfq_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_suppliers', '"better_supabase"."rfq_suppliers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_quotes', '"better_supabase"."rfq_quotes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rfq_quote_lines', '"better_supabase"."rfq_quote_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.tills', '"better_supabase"."tills"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_sessions', '"better_supabase"."till_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_movements', '"better_supabase"."till_movements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_counts', '"better_supabase"."till_counts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.till_deposits', '"better_supabase"."till_deposits"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_rules', '"better_supabase"."care_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.care_alerts', '"better_supabase"."care_alerts"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.periods', '"better_supabase"."periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.deadlines', '"better_supabase"."deadlines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_plans', '"better_supabase"."commission_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_plan_versions', '"better_supabase"."commission_plan_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_payout_plans', '"better_supabase"."commission_payout_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_payout_assignments', '"better_supabase"."commission_payout_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_clawbacks', '"better_supabase"."commission_clawbacks"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_assignments', '"better_supabase"."commission_assignments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commissions', '"better_supabase"."commissions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.commission_statements', '"better_supabase"."commission_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.referral_codes', '"better_supabase"."referral_codes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.referrals', '"better_supabase"."referrals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prescriptions', '"better_supabase"."prescriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.checkout_sessions', '"better_supabase"."checkout_sessions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.agent_mandates', '"better_supabase"."agent_mandates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_products', '"better_supabase"."advisory_products"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_product_versions', '"better_supabase"."advisory_product_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sbom_components', '"better_supabase"."sbom_components"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.vulnerabilities', '"better_supabase"."vulnerabilities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.vex_statements', '"better_supabase"."vex_statements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisories', '"better_supabase"."advisories"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_vulnerabilities', '"better_supabase"."advisory_vulnerabilities"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.advisory_revisions', '"better_supabase"."advisory_revisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prompt_versions', '"better_supabase"."prompt_versions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.prompt_labels', '"better_supabase"."prompt_labels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_datasets', '"better_supabase"."eval_datasets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_runs', '"better_supabase"."eval_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_calibrations', '"better_supabase"."eval_calibrations"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.eval_monitors', '"better_supabase"."eval_monitors"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guardrail_policies', '"better_supabase"."guardrail_policies"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.guardrail_decisions', '"better_supabase"."guardrail_decisions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.option_sets', '"better_supabase"."option_sets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.option_set_items', '"better_supabase"."option_set_items"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.record_shares', '"better_supabase"."record_shares"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rental_rates', '"better_supabase"."rental_rates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rentals', '"better_supabase"."rentals"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.rental_lines', '"better_supabase"."rental_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.financing_agreements', '"better_supabase"."financing_agreements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.financing_installments', '"better_supabase"."financing_installments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_plans', '"better_supabase"."subscription_plans"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_plan_prices', '"better_supabase"."subscription_plan_prices"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscriptions', '"better_supabase"."subscriptions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_lines', '"better_supabase"."subscription_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_periods', '"better_supabase"."subscription_periods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_events', '"better_supabase"."subscription_events"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.subscription_changes', '"better_supabase"."subscription_changes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_wallets', '"better_supabase"."value_wallets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_lots', '"better_supabase"."value_lots"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.value_movements', '"better_supabase"."value_movements"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.lifecycle_documents', '"better_supabase"."lifecycle_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_links', '"better_supabase"."document_links"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.document_closures', '"better_supabase"."document_closures"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.letterheads', '"better_supabase"."letterheads"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.print_formats', '"better_supabase"."print_formats"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.printed_documents', '"better_supabase"."printed_documents"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.reports', '"better_supabase"."reports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_dashboards', '"better_supabase"."report_dashboards"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_panels', '"better_supabase"."report_panels"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.report_exports', '"better_supabase"."report_exports"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_connections', '"better_supabase"."sync_connections"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.sync_id_maps', '"better_supabase"."sync_id_maps"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_states', '"better_supabase"."sync_states"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.sync_connection_cursors', '"better_supabase"."sync_connection_cursors"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sync_connection_webhook_keys', '"better_supabase"."sync_connection_webhook_keys"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaigns', '"better_supabase"."campaigns"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_recipients', '"better_supabase"."campaign_recipients"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_suppressions', '"better_supabase"."campaign_suppressions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.campaign_conversions', '"better_supabase"."campaign_conversions"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.calls', '"better_supabase"."calls"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.phone_numbers', '"better_supabase"."phone_numbers"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.row_scopes', '"better_supabase"."row_scopes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.holiday_calendars', '"better_supabase"."holiday_calendars"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.public_holidays', '"better_supabase"."public_holidays"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.attendance_records', '"better_supabase"."attendance_records"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sick_leave_cases', '"better_supabase"."sick_leave_cases"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.sick_leave_updates', '"better_supabase"."sick_leave_updates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_profiles', '"better_supabase"."time_rule_profiles"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rules', '"better_supabase"."time_rules"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_runs', '"better_supabase"."time_rule_runs"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.time_rule_lines', '"better_supabase"."time_rule_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_budgets', '"better_supabase"."project_budgets"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_billing_methods', '"better_supabase"."project_billing_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_phase_fees', '"better_supabase"."project_phase_fees"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_change_orders', '"better_supabase"."project_change_orders"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.project_budget_lines', '"better_supabase"."project_budget_lines"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.duplicate_candidates', '"better_supabase"."duplicate_candidates"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.duplicate_merges', '"better_supabase"."duplicate_merges"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.connections', '"better_supabase"."connections"', 'tenant_id', true, array['refresh_claim', 'credential_ref']::text[], true),
    ('organization', 'better_supabase.connection_syncs', '"better_supabase"."connection_syncs"', 'tenant_id', true, array['claim']::text[], true),
    ('organization', 'better_supabase.connection_mappings', '"better_supabase"."connection_mappings"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_accounts', '"better_supabase"."payment_accounts"', 'tenant_id', true, array['credential_ref']::text[], true),
    ('organization', 'better_supabase.payments', '"better_supabase"."payments"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_refunds', '"better_supabase"."payment_refunds"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_disputes', '"better_supabase"."payment_disputes"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_methods', '"better_supabase"."payment_methods"', 'tenant_id', true, '{}'::text[], true),
    ('organization', 'better_supabase.payment_mandates', '"better_supabase"."payment_mandates"', 'tenant_id', true, '{}'::text[], true)
  ) as t(subject, name, tbl, col, purge, omit, exported)
  ) as t(subject, name, tbl, col, purge, omit, exported)
$function$;

CREATE OR REPLACE FUNCTION better_supabase.find_e_invoice_delivery (
  channel    text,
  message_id text,
  tenant     uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not ((auth.role() = 'service_role') or (find_e_invoice_delivery.tenant is not null and coalesce(better_supabase.can('tenant', find_e_invoice_delivery.tenant, 'invoices.read'), false))) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return (
    select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'invoiceId', x."invoice_id", 'direction', x."direction", 'format', x."format", 'channel', x."channel", 'messageId', x."message_id", 'state', x."state", 'reason', x."reason", 'responseCode', x."response_code", 'documentHash', x."document_hash", 'retentionRequired', x."retention_required", 'createdAt', x."created_at", 'updatedAt', x."updated_at")
    from "better_supabase"."e_invoice_deliveries" x
    where x."channel" = find_e_invoice_delivery.channel
      and x."message_id" = find_e_invoice_delivery.message_id
      and (find_e_invoice_delivery.tenant is null or x."tenant_id" = find_e_invoice_delivery.tenant)
    order by x."created_at"
    limit 1
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.finish_eval_run (
  run    uuid,
  status text DEFAULT 'completed'::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  if finish_eval_run.status not in ('completed', 'failed', 'cancelled') then
    raise exception 'status must be completed, failed or cancelled' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  update "better_supabase"."eval_runs" x set "status" = finish_eval_run.status, "summary" = "better_supabase"."eval_run_summary"(finish_eval_run.run), "finished_at" = now()
  where x."id" = finish_eval_run.run and x."status" = 'running'
  returning * into v_row;
  if not found then
    select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = finish_eval_run.run;
    if not found then
      raise exception 'No eval run %', finish_eval_run.run using errcode = 'P0002', hint = 'AI_EVAL_RUN_NOT_FOUND';
    end if;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_content_entry (
  entry_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_eval_calibration (
  scorer jsonb,
  tenant uuid  DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_calibrations" x
  where x."scorer_hash" = encode(extensions.digest(get_eval_calibration.scorer::text, 'sha256'), 'hex')
    and (x."tenant_id" is null or x."tenant_id" = get_eval_calibration.tenant)
  order by x."created_at" desc limit 1;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_eval_monitor (
  monitor uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor.monitor;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_eval_monitor_health (
  monitor uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_monitor "better_supabase"."eval_monitors"%rowtype;
  v_scored integer;
  v_passed integer;
  v_errored integer;
  v_rate integer;
begin
  select x.* into v_monitor from "better_supabase"."eval_monitors" x where x."id" = get_eval_monitor_health.monitor;
  if not found then
    raise exception 'No eval monitor %', get_eval_monitor_health.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  select count(*) filter (where w."error" is null), count(*) filter (where w."passed"), count(*) filter (where w."error" is not null)
  into v_scored, v_passed, v_errored
  from (
    select x.* from "better_supabase"."eval_monitor_scores" x where x."monitor_id" = v_monitor."id"
    order by x."created_at" desc limit v_monitor."window_size"
  ) w;
  v_rate := case when v_scored > 0 then floor(v_passed * 10000.0 / v_scored)::integer end;
  return jsonb_build_object(
    'scored', v_scored,
    'passed', v_passed,
    'errored', v_errored,
    'pass_rate_bps', v_rate,
    'status', case
      when v_scored < 20 then 'pending'
      when v_monitor."alert_below_bps" is not null and v_rate < v_monitor."alert_below_bps" then 'failing'
      else 'ok' end,
    'notified_status', v_monitor."notified_status"
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_eval_run (
  run uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_runs"%rowtype;
begin
  select x.* into v_row from "better_supabase"."eval_runs" x where x."id" = get_eval_run.run;
  if not found then
    return null;
  end if;
  return jsonb_build_object('id', v_row."id", 'dataset_id', v_row."dataset_id", 'tenant_id', v_row."tenant_id", 'prompt_name', v_row."prompt_name", 'prompt_version', v_row."prompt_version", 'model', v_row."model", 'config', v_row."config", 'scorers', v_row."scorers", 'scorer_hash', v_row."scorer_hash", 'split', v_row."split", 'status', v_row."status", 'summary', v_row."summary", 'created_at', v_row."created_at", 'finished_at', v_row."finished_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.get_post (
  post_id uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SET search_path TO ''
  AS $function$
  select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'boardId', x."board_id", 'authorId', x."author_id", 'mine', coalesce(x."author_id" = (select auth.uid()), false), 'title', x."title", 'body', x."body", 'status', x."status", 'moderation', x."moderation_status", 'pinnedAt', x."pinned_at", 'lockedAt', x."locked_at", 'archivedAt', x."archived_at", 'mergedIntoId', x."merged_into_id", 'replyCount', x."reply_count", 'lastActivityAt', x."last_activity_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) || jsonb_build_object('votes', jsonb_build_object('score', coalesce(s."score", 0), 'up', coalesce(s."up", 0), 'down', coalesce(s."down", 0), 'vote', coalesce((
      select r."value" from "better_supabase"."reactions" r
      where r."tenant_id" = x."tenant_id" and r."subject_type" = 'post'
        and r."subject_id" = x."id"::text and r."kind" = 'vote'
        and r."user_id" = (select auth.uid())
    ), 0)))
  from "better_supabase"."posts" x
  left join "better_supabase"."reaction_scores" s on s."tenant_id" = x."tenant_id" and s."subject_type" = 'post' and s."subject_id" = x."id"::text
  where x."id" = get_post.post_id
$function$;

CREATE OR REPLACE FUNCTION better_supabase.knowledge_search (
  tenant          uuid,
  query_embedding extensions.vector DEFAULT NULL::extensions.vector,
  query_text      text              DEFAULT NULL::text,
  scopes          jsonb             DEFAULT NULL::jsonb,
  k               integer           DEFAULT 8,
  filter          jsonb             DEFAULT NULL::jsonb,
  collections     uuid[]            DEFAULT NULL::uuid[],
  priority_order  boolean           DEFAULT true,
  model           text              DEFAULT NULL::text,
  ef_search       integer           DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  SET plan_cache_mode TO 'force_custom_plan'
  AS $function$
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_candidates integer := least(greatest(knowledge_search.k, 1) * 4, 400);
  v_scopes jsonb := case when jsonb_typeof(knowledge_search.scopes) = 'object' then knowledge_search.scopes -> 'items' else knowledge_search.scopes end;
  v_rows jsonb;
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if knowledge_search.query_embedding is not null and knowledge_search.model is null then
    raise exception 'a query embedding needs the model that made it' using errcode = '22023', hint = 'KNOWLEDGE_MODEL_REQUIRED';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(knowledge_search.ef_search, 1), 1000)::text, true);
  end if;
  with docs as materialized (
    select x."id" as id, x."tenant_id" as doc_tenant, x."title" as title, x."embedding_model" as model, coalesce((select kc."priority" from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id"), 0) as priority from "better_supabase"."knowledge_documents" x
    where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and (x."collection_id" is null or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled'))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter)
  ),
  vector_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, t."embedding" operator(extensions.<=>) knowledge_search.query_embedding as distance
    from "better_supabase"."knowledge_chunks" t
    where knowledge_search.query_embedding is not null and t."embedding" is not null
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = knowledge_search.tenant or x."tenant_id" is null)
      and (x."collection_id" is null or exists (select 1 from "better_supabase"."knowledge_collections" kc where kc."id" = x."collection_id" and kc."visibility" <> 'disabled'))
      and (knowledge_search.collections is null or x."collection_id" = any(knowledge_search.collections))
      and (v_scopes is null or exists (
        select 1 from jsonb_array_elements(v_scopes) s
        where s.value ->> 'scope' = x."scope"
          and (s.value ->> 'scope' = 'subject' or s.value ->> 'id' is null or (s.value ->> 'id')::uuid = x."scope_id")
          and (s.value ->> 'scope' <> 'subject' or ((s.value ->> 'type' is null or s.value ->> 'type' = x."subject_type") and (s.value ->> 'id' is null or s.value ->> 'id' = x."subject_id")))
      ))
      and (knowledge_search.filter is null or x."metadata" @> knowledge_search.filter) and x."embedding_model" = knowledge_search.model)
    order by t."embedding" operator(extensions.<=>) knowledge_search.query_embedding
    limit v_candidates
  ),
  vector_ranked as (
    select h.document_id, h.idx, row_number() over (order by h.distance) as rank from vector_hits h
  ),
  text_hits as materialized (
    select t."document_id" as document_id, t."idx" as idx, ts_rank_cd(t."tsv", q) as text_score
    from "better_supabase"."knowledge_chunks" t, websearch_to_tsquery('simple'::regconfig, knowledge_search.query_text) q
    where knowledge_search.query_text is not null and t."tsv" @@ q
      and t."document_id" in (select docs.id from docs)
    order by text_score desc
    limit v_candidates
  ),
  text_ranked as (
    select x.document_id, x.idx, row_number() over (order by x.text_score desc) as rank from text_hits x
  ),
  fused as (
    select coalesce(v.document_id, x.document_id) as document_id, coalesce(v.idx, x.idx) as idx,
      coalesce(1.0 / (60 + v.rank), 0) + coalesce(1.0 / (60 + x.rank), 0) as score
    from vector_ranked v full join text_ranked x on x.document_id = v.document_id and x.idx = v.idx
  )
  select coalesce(jsonb_agg(jsonb_build_object('document_id', r.document_id, 'idx', r.idx, 'chunk_id', r.document_id::text || '#' || r.idx::text, 'organization_id', r.doc_tenant, 'content', r.content, 'metadata', r.metadata, 'title', r.title, 'score', r.score) order by r.rank_priority desc, r.score desc, r.document_id, r.idx), '[]')
  into v_rows
  from (
    select f.document_id, f.idx, t."content" as content, t."metadata" as metadata, docs.title, docs.doc_tenant,
      case when knowledge_search.priority_order then docs.priority else 0 end as rank_priority, f.score
    from fused f
    join "better_supabase"."knowledge_chunks" t on t."document_id" = f.document_id and t."idx" = f.idx
    join docs on docs.id = f.document_id
    order by rank_priority desc, f.score desc, f.document_id, f.idx
    limit least(greatest(knowledge_search.k, 1), 100)
  ) r;
  if knowledge_search.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
  return v_rows;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_ai_notices (
  chat uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
  select coalesce(jsonb_agg(jsonb_build_object('chat_id', x."chat_id", 'user_id', x."user_id", 'version', x."notice_version", 'locale', x."locale", 'shown_at', x."shown_at") order by x."shown_at", x."user_id", x."notice_version"), '[]'::jsonb)
  from "better_supabase"."ai_notice_receipts" x
  where x."chat_id" = list_ai_notices.chat and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or x."user_id" = auth.uid());
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_content_entries (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at" <= (v_after ->> 0)::timestamptz and ((x."updated_at" < (v_after ->> 0)::timestamptz) or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."updated_at" <= (v_after ->> 0)::timestamptz and ((x."updated_at" < (v_after ->> 0)::timestamptz) or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."title" <= (v_after ->> 0)::text and ((x."title" < (v_after ->> 0)::text) or (x."title" = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
        and (v_after is null or (coalesce(x."published_at", '-infinity'::timestamptz) <= (v_after ->> 0)::timestamptz and ((coalesce(x."published_at", '-infinity'::timestamptz) < (v_after ->> 0)::timestamptz) or (coalesce(x."published_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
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
        and (not (v_filters -> 'type' is not null and jsonb_typeof(v_filters -> 'type') <> 'null' and not (jsonb_typeof(v_filters -> 'type') = 'array' and jsonb_array_length(v_filters -> 'type') = 0)) or x."type"::text = any((case when jsonb_typeof(v_filters -> 'type') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'type')) else array[v_filters ->> 'type'] end)::text[]))
        and (not (v_filters -> 'locale' is not null and jsonb_typeof(v_filters -> 'locale') <> 'null' and not (jsonb_typeof(v_filters -> 'locale') = 'array' and jsonb_array_length(v_filters -> 'locale') = 0)) or x."locale"::text = any((case when jsonb_typeof(v_filters -> 'locale') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'locale')) else array[v_filters ->> 'locale'] end)::text[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or x."status"::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'translationGroupId' is not null and jsonb_typeof(v_filters -> 'translationGroupId') <> 'null' and not (jsonb_typeof(v_filters -> 'translationGroupId') = 'array' and jsonb_array_length(v_filters -> 'translationGroupId') = 0)) or x."translation_group_id" = any((case when jsonb_typeof(v_filters -> 'translationGroupId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'translationGroupId')) else array[v_filters ->> 'translationGroupId'] end)::uuid[]))
        and (v_search is null or x."title" ilike v_search or x."slug" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_e_invoice_deliveries (
  tenant    uuid,
  direction text DEFAULT NULL::text,
  state     text DEFAULT NULL::text,
  invoice   uuid DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
begin
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', list_e_invoice_deliveries.tenant, 'invoices.read'), false)) then
    raise exception 'not allowed to read this organization''s invoices' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'invoiceId', x."invoice_id", 'direction', x."direction", 'format', x."format", 'channel', x."channel", 'messageId', x."message_id", 'state', x."state", 'reason', x."reason", 'responseCode', x."response_code", 'documentHash', x."document_hash", 'retentionRequired', x."retention_required", 'createdAt', x."created_at", 'updatedAt', x."updated_at") order by x."created_at" desc)
    from (
      select * from "better_supabase"."e_invoice_deliveries" y
      where y."tenant_id" = list_e_invoice_deliveries.tenant
        and (list_e_invoice_deliveries.direction is null or y."direction" = list_e_invoice_deliveries.direction)
        and (list_e_invoice_deliveries.state is null or y."state" = list_e_invoice_deliveries.state)
        and (list_e_invoice_deliveries.invoice is null or y."invoice_id" = list_e_invoice_deliveries.invoice)
      order by y."created_at" desc
      limit 500
    ) x
  ), '[]'::jsonb);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_eval_items (
  dataset     uuid,
  pending_run uuid    DEFAULT NULL::uuid,
  after       uuid    DEFAULT NULL::uuid,
  max_rows    integer DEFAULT 100
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'input', p."input", 'expected', p."expected", 'metadata', p."metadata", 'source_chat_id', p."source_chat_id", 'source_message_id', p."source_message_id", 'split', p."split", 'created_at', p."created_at") order by p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_items" x
      where x."dataset_id" = list_eval_items.dataset
        and (list_eval_items.after is null or x."id" > list_eval_items.after)
        and (list_eval_items.pending_run is null or (
          x."split" = (select y."split" from "better_supabase"."eval_runs" y where y."id" = list_eval_items.pending_run)
          and not exists (
            select 1 from "better_supabase"."eval_results" y where y."run_id" = list_eval_items.pending_run and y."item_id" = x."id"
          )
        ))
      order by x."id"
      limit least(greatest(coalesce(list_eval_items.max_rows, 100), 1), 1000)
    ) p
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_eval_monitor_samples (
  monitor  uuid,
  max_rows integer DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_monitor "better_supabase"."eval_monitors"%rowtype;
begin
  select x.* into v_monitor from "better_supabase"."eval_monitors" x where x."id" = list_eval_monitor_samples.monitor;
  if not found then
    raise exception 'No eval monitor %', list_eval_monitor_samples.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  if not v_monitor."enabled" then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'run_id', p.id, 'model', p.model, 'response_id', p.response_id, 'ended_at', p.ended_at, 'input', p.input, 'output', p.output
    ) order by p.ended_at, p.id), '[]'::jsonb)
    from (
      select x."id" as id, x."model" as model, x."provider_generation_id" as response_id, x."ended_at" as ended_at,
        (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(q."parts") = 'array' then q."parts" else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') as input, (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(a."parts") = 'array' then a."parts" else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') as output
      from "better_supabase"."ai_runs" x
      join "better_supabase"."ai_messages" a on a."chat_id" = x."chat_id" and a."id" = x."assistant_message_id"
      join "better_supabase"."ai_messages" q on q."chat_id" = a."chat_id" and q."id" = a."parent_id"
      where x."status" = 'completed'
        and x."started_at" >= v_monitor."created_at" and x."ended_at" >= now() - interval '7 days'
        and (v_monitor."tenant_id" is null or x."tenant_id" = v_monitor."tenant_id")
        and (v_monitor."agent_id" is null or x."agent_id"::text = v_monitor."agent_id")
        and ('x' || substr(md5(v_monitor."id"::text || ':' || x."id"::text), 1, 7))::bit(28)::integer % 10000 < v_monitor."sample_bps"
        and (select string_agg(p.value ->> 'text', '' order by p.ordinality) from jsonb_array_elements(case when jsonb_typeof(a."parts") = 'array' then a."parts" else '[]'::jsonb end) with ordinality as p(value, ordinality) where p.value ->> 'type' = 'text') is not null
        and not exists (select 1 from "better_supabase"."eval_monitor_scores" y where y."monitor_id" = v_monitor."id" and y."run_id" = x."id")
      order by x."ended_at", x."id"
      limit least(greatest(coalesce(list_eval_monitor_samples.max_rows, 50), 1), 500)
    ) p
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_eval_monitors (
  tenant   uuid    DEFAULT NULL::uuid,
  max_rows integer DEFAULT 200
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'tenant_id', p."tenant_id", 'name', p."name", 'agent_id', p."agent_id", 'sample_bps', p."sample_bps", 'scorers', p."scorers", 'alert_below_bps', p."alert_below_bps", 'window_size', p."window_size", 'enabled', p."enabled", 'notified_status', p."notified_status", 'created_at', p."created_at") order by p."name", p."id"), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_monitors" x
      where coalesce(x."tenant_id"::text, '') = coalesce(list_eval_monitors.tenant::text, '')
      order by x."name", x."id"
      limit least(greatest(coalesce(list_eval_monitors.max_rows, 200), 1), 1000)
    ) p
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_eval_runs (
  dataset  uuid,
  max_rows integer DEFAULT 50
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
begin
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'dataset_id', p."dataset_id", 'tenant_id', p."tenant_id", 'prompt_name', p."prompt_name", 'prompt_version', p."prompt_version", 'model', p."model", 'config', p."config", 'scorers', p."scorers", 'scorer_hash', p."scorer_hash", 'split', p."split", 'status', p."status", 'summary', p."summary", 'created_at', p."created_at", 'finished_at', p."finished_at") order by p."created_at" desc), '[]'::jsonb)
    from (
      select x.* from "better_supabase"."eval_runs" x where x."dataset_id" = list_eval_runs.dataset
      order by x."created_at" desc limit least(greatest(coalesce(list_eval_runs.max_rows, 100), 1), 1000)
    ) p
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.list_posts (
  tenant uuid,
  filter jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filter jsonb := coalesce(list_posts.filter, '{}'::jsonb);
  v_sort text := coalesce(v_filter ->> 'sort', 'active');
  v_cursor jsonb;
begin
  if v_sort not in ('active', 'new', 'top') then
    raise exception 'sort is active, new or top' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  if v_filter ? 'offset' then
    raise exception 'offset paging was removed; pass after, the id of the last post of the previous page' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  if v_filter ->> 'after' is not null then
    if v_filter ->> 'after' !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
      raise exception 'after is the id of the last post of the previous page' using errcode = '22023', hint = 'POST_INVALID';
    end if;
    select case v_sort when 'active' then jsonb_build_array((coalesce(x."pinned_at", '-infinity'::timestamptz))::text, (x."last_activity_at")::text, (x."created_at")::text, (x."id")::text) when 'new' then jsonb_build_array((x."created_at")::text, (x."id")::text) when 'top' then jsonb_build_array((coalesce(s."score", 0))::text, (x."created_at")::text, (x."id")::text) end
    into v_cursor
    from "better_supabase"."posts" x
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = x."tenant_id" and s."subject_type" = 'post' and s."subject_id" = x."id"::text
    where x."tenant_id" = list_posts.tenant and x."id" = (v_filter ->> 'after')::uuid;
    if not found then
      raise exception 'after is the id of a post of the organization' using errcode = '22023', hint = 'POST_INVALID';
    end if;
  end if;
  return (
    select coalesce(jsonb_agg(e.row order by e.n), '[]'::jsonb)
    from (
      select jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'boardId', x."board_id", 'authorId', x."author_id", 'mine', coalesce(x."author_id" = (select auth.uid()), false), 'title', x."title", 'body', x."body", 'status', x."status", 'moderation', x."moderation_status", 'pinnedAt', x."pinned_at", 'lockedAt', x."locked_at", 'archivedAt', x."archived_at", 'mergedIntoId', x."merged_into_id", 'replyCount', x."reply_count", 'lastActivityAt', x."last_activity_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) || jsonb_build_object('votes', jsonb_build_object('score', coalesce(s."score", 0), 'up', coalesce(s."up", 0), 'down', coalesce(s."down", 0), 'vote', coalesce((
      select r."value" from "better_supabase"."reactions" r
      where r."tenant_id" = x."tenant_id" and r."subject_type" = 'post'
        and r."subject_id" = x."id"::text and r."kind" = 'vote'
        and r."user_id" = (select auth.uid())
    ), 0))) as row,
        row_number() over (order by
          case when v_sort = 'active' then x."pinned_at" end desc nulls last,
          case when v_sort = 'top' then coalesce(s."score", 0) end desc,
          case when v_sort = 'active' then x."last_activity_at" end desc,
          x."created_at" desc, x."id") as n
      from "better_supabase"."posts" x
      left join "better_supabase"."reaction_scores" s on s."tenant_id" = x."tenant_id" and s."subject_type" = 'post' and s."subject_id" = x."id"::text
      where x."tenant_id" = list_posts.tenant
        and (v_filter ->> 'boardId' is null or x."board_id" = (v_filter ->> 'boardId')::uuid)
        and (v_filter ->> 'status' is null or x."status" = v_filter ->> 'status')
        and (v_filter ->> 'authorId' is null or x."author_id" = (v_filter ->> 'authorId')::uuid)
        and (coalesce((v_filter ->> 'merged')::boolean, false) or x."merged_into_id" is null)
        and (case when v_filter ? 'archived' then (x."archived_at" is not null) = (v_filter ->> 'archived')::boolean else x."archived_at" is null end)
        and (v_sort <> 'active' or (v_cursor is null or (coalesce(x."pinned_at", '-infinity'::timestamptz) <= (v_cursor ->> 0)::timestamptz and ((coalesce(x."pinned_at", '-infinity'::timestamptz) < (v_cursor ->> 0)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_cursor ->> 0)::timestamptz and x."last_activity_at" < (v_cursor ->> 1)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_cursor ->> 0)::timestamptz and x."last_activity_at" = (v_cursor ->> 1)::timestamptz and x."created_at" < (v_cursor ->> 2)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_cursor ->> 0)::timestamptz and x."last_activity_at" = (v_cursor ->> 1)::timestamptz and x."created_at" = (v_cursor ->> 2)::timestamptz and x."id" > (v_cursor ->> 3)::uuid)))))
        and (v_sort <> 'new' or (v_cursor is null or (x."created_at" <= (v_cursor ->> 0)::timestamptz and ((x."created_at" < (v_cursor ->> 0)::timestamptz) or (x."created_at" = (v_cursor ->> 0)::timestamptz and x."id" > (v_cursor ->> 1)::uuid)))))
        and (v_sort <> 'top' or (v_cursor is null or (coalesce(s."score", 0) <= (v_cursor ->> 0)::integer and ((coalesce(s."score", 0) < (v_cursor ->> 0)::integer) or (coalesce(s."score", 0) = (v_cursor ->> 0)::integer and x."created_at" < (v_cursor ->> 1)::timestamptz) or (coalesce(s."score", 0) = (v_cursor ->> 0)::integer and x."created_at" = (v_cursor ->> 1)::timestamptz and x."id" > (v_cursor ->> 2)::uuid)))))
      order by n
      limit least(greatest(coalesce((v_filter ->> 'limit')::integer, 50), 1), 200)
    ) e
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.merge_posts (
  source_id uuid,
  target_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."posts";
  v_target "better_supabase"."posts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."posts" x where x."id" = merge_posts.source_id for update;
  if not found then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.read'), false) and (v_row."moderation_status" = 'visible' or coalesce(v_row."author_id" = (select auth.uid()), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)))) then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  select * into v_target from "better_supabase"."posts" x where x."id" = merge_posts.target_id for update;
  if not found or v_target."board_id" is distinct from v_row."board_id" then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_target."tenant_id", 'posts.read'), false) and (v_target."moderation_status" = 'visible' or coalesce(v_target."author_id" = (select auth.uid()), false) or coalesce(better_supabase.can('tenant', v_target."tenant_id", 'posts.moderate'), false)))) then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)) then
    raise exception 'not allowed to moderate posts' using errcode = '42501', hint = 'POST_FORBIDDEN';
  end if;
  if v_target."id" = v_row."id" or v_target."merged_into_id" is not null or v_target."archived_at" is not null then
    raise exception 'merge into another post that wasn''t merged itself' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  insert into "better_supabase"."reactions" ("tenant_id", "subject_type", "subject_id", "actor", "user_id", "kind", "emoji", "value")
  select r."tenant_id", r."subject_type", v_target."id"::text, r."actor", r."user_id", r."kind", r."emoji", r."value"
  from "better_supabase"."reactions" r
  where r."tenant_id" = v_row."tenant_id" and r."subject_type" = 'post'
    and r."subject_id" = v_row."id"::text and r."kind" = 'vote'
    and not exists (
      select 1 from "better_supabase"."reactions" t
      where t."tenant_id" = r."tenant_id" and t."subject_type" = 'post'
        and t."subject_id" = v_target."id"::text and t."kind" = 'vote' and t."actor" = r."actor"
    );
  delete from "better_supabase"."reactions" r
  where r."tenant_id" = v_row."tenant_id" and r."subject_type" = 'post'
    and r."subject_id" = v_row."id"::text and r."kind" = 'vote';
  update "better_supabase"."posts" x set "merged_into_id" = v_target."id", "status" = 'closed', "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  update "better_supabase"."posts" x set "merged_into_id" = v_target."id", "updated_at" = now()
  where x."merged_into_id" = v_row."id";
  perform "better_supabase".emit_event('post.merged', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id"), 'posts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/posts');
  perform better_supabase.audit_event(
    event_type => 'post.merged',
    category => 'data',
    target_type => 'post',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'merged a post',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id")
  );
  return jsonb_build_object('id', v_target."id", 'organizationId', v_target."tenant_id", 'boardId', v_target."board_id", 'authorId', v_target."author_id", 'mine', coalesce(v_target."author_id" = (select auth.uid()), false), 'title', v_target."title", 'body', v_target."body", 'status', v_target."status", 'moderation', v_target."moderation_status", 'pinnedAt', v_target."pinned_at", 'lockedAt', v_target."locked_at", 'archivedAt', v_target."archived_at", 'mergedIntoId', v_target."merged_into_id", 'replyCount', v_target."reply_count", 'lastActivityAt', v_target."last_activity_at", 'createdAt', v_target."created_at", 'updatedAt', v_target."updated_at", 'aiOrigin', case when v_target."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_target."ai_model", 'generatedAt', v_target."ai_generated_at", 'reviewedBy', v_target."ai_reviewed_by", 'reviewedAt', v_target."ai_reviewed_at")) end) || jsonb_build_object('votes', "better_supabase"."vote_tally"(v_target."tenant_id", 'post', v_target."id"::text));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.page_eval_runs (
  tenant  uuid  DEFAULT NULL::uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_eval_runs.filters, '{}'::jsonb);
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
  if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'datasetId') = 'array' then v_filters -> 'datasetId' when jsonb_typeof(v_filters -> 'datasetId') in ('string', 'number') then jsonb_build_array(v_filters -> 'datasetId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') then
    raise exception 'datasetId is a uuid' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'model', 'promptName') then
      raise exception 'facet is one of status, model, promptName' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'model' then (x."model")::text when 'promptName' then (x."prompt_name")::text end) as v
      from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (not (v_filters -> 'datasetId' is not null and jsonb_typeof(v_filters -> 'datasetId') <> 'null' and not (jsonb_typeof(v_filters -> 'datasetId') = 'array' and jsonb_array_length(v_filters -> 'datasetId') = 0)) or x."dataset_id" = any((case when jsonb_typeof(v_filters -> 'datasetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'datasetId')) else array[v_filters ->> 'datasetId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'model' is not null and jsonb_typeof(v_filters -> 'model') <> 'null' and not (jsonb_typeof(v_filters -> 'model') = 'array' and jsonb_array_length(v_filters -> 'model') = 0)) or (x."model")::text = any((case when jsonb_typeof(v_filters -> 'model') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'model')) else array[v_filters ->> 'model'] end)::text[]))
        and (not (v_filters -> 'promptName' is not null and jsonb_typeof(v_filters -> 'promptName') <> 'null' and not (jsonb_typeof(v_filters -> 'promptName') = 'array' and jsonb_array_length(v_filters -> 'promptName') = 0)) or (x."prompt_name")::text = any((case when jsonb_typeof(v_filters -> 'promptName') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'promptName')) else array[v_filters ->> 'promptName'] end)::text[]))
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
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
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (not (v_filters -> 'datasetId' is not null and jsonb_typeof(v_filters -> 'datasetId') <> 'null' and not (jsonb_typeof(v_filters -> 'datasetId') = 'array' and jsonb_array_length(v_filters -> 'datasetId') = 0)) or x."dataset_id" = any((case when jsonb_typeof(v_filters -> 'datasetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'datasetId')) else array[v_filters ->> 'datasetId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'model' is not null and jsonb_typeof(v_filters -> 'model') <> 'null' and not (jsonb_typeof(v_filters -> 'model') = 'array' and jsonb_array_length(v_filters -> 'model') = 0)) or (x."model")::text = any((case when jsonb_typeof(v_filters -> 'model') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'model')) else array[v_filters ->> 'model'] end)::text[]))
        and (not (v_filters -> 'promptName' is not null and jsonb_typeof(v_filters -> 'promptName') <> 'null' and not (jsonb_typeof(v_filters -> 'promptName') = 'array' and jsonb_array_length(v_filters -> 'promptName') = 0)) or (x."prompt_name")::text = any((case when jsonb_typeof(v_filters -> 'promptName') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'promptName')) else array[v_filters ->> 'promptName'] end)::text[]))
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('createdAt', 'finishedAt') then
    raise exception 'sort is one of createdAt, finishedAt' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (not (v_filters -> 'datasetId' is not null and jsonb_typeof(v_filters -> 'datasetId') <> 'null' and not (jsonb_typeof(v_filters -> 'datasetId') = 'array' and jsonb_array_length(v_filters -> 'datasetId') = 0)) or x."dataset_id" = any((case when jsonb_typeof(v_filters -> 'datasetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'datasetId')) else array[v_filters ->> 'datasetId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'model' is not null and jsonb_typeof(v_filters -> 'model') <> 'null' and not (jsonb_typeof(v_filters -> 'model') = 'array' and jsonb_array_length(v_filters -> 'model') = 0)) or (x."model")::text = any((case when jsonb_typeof(v_filters -> 'model') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'model')) else array[v_filters ->> 'model'] end)::text[]))
        and (not (v_filters -> 'promptName' is not null and jsonb_typeof(v_filters -> 'promptName') <> 'null' and not (jsonb_typeof(v_filters -> 'promptName') = 'array' and jsonb_array_length(v_filters -> 'promptName') = 0)) or (x."prompt_name")::text = any((case when jsonb_typeof(v_filters -> 'promptName') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'promptName')) else array[v_filters ->> 'promptName'] end)::text[]))
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (not (v_filters -> 'datasetId' is not null and jsonb_typeof(v_filters -> 'datasetId') <> 'null' and not (jsonb_typeof(v_filters -> 'datasetId') = 'array' and jsonb_array_length(v_filters -> 'datasetId') = 0)) or x."dataset_id" = any((case when jsonb_typeof(v_filters -> 'datasetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'datasetId')) else array[v_filters ->> 'datasetId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'model' is not null and jsonb_typeof(v_filters -> 'model') <> 'null' and not (jsonb_typeof(v_filters -> 'model') = 'array' and jsonb_array_length(v_filters -> 'model') = 0)) or (x."model")::text = any((case when jsonb_typeof(v_filters -> 'model') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'model')) else array[v_filters ->> 'model'] end)::text[]))
        and (not (v_filters -> 'promptName' is not null and jsonb_typeof(v_filters -> 'promptName') <> 'null' and not (jsonb_typeof(v_filters -> 'promptName') = 'array' and jsonb_array_length(v_filters -> 'promptName') = 0)) or (x."prompt_name")::text = any((case when jsonb_typeof(v_filters -> 'promptName') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'promptName')) else array[v_filters ->> 'promptName'] end)::text[]))
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (not (v_filters -> 'datasetId' is not null and jsonb_typeof(v_filters -> 'datasetId') <> 'null' and not (jsonb_typeof(v_filters -> 'datasetId') = 'array' and jsonb_array_length(v_filters -> 'datasetId') = 0)) or x."dataset_id" = any((case when jsonb_typeof(v_filters -> 'datasetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'datasetId')) else array[v_filters ->> 'datasetId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'model' is not null and jsonb_typeof(v_filters -> 'model') <> 'null' and not (jsonb_typeof(v_filters -> 'model') = 'array' and jsonb_array_length(v_filters -> 'model') = 0)) or (x."model")::text = any((case when jsonb_typeof(v_filters -> 'model') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'model')) else array[v_filters ->> 'model'] end)::text[]))
        and (not (v_filters -> 'promptName' is not null and jsonb_typeof(v_filters -> 'promptName') <> 'null' and not (jsonb_typeof(v_filters -> 'promptName') = 'array' and jsonb_array_length(v_filters -> 'promptName') = 0)) or (x."prompt_name")::text = any((case when jsonb_typeof(v_filters -> 'promptName') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'promptName')) else array[v_filters ->> 'promptName'] end)::text[]))
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (not (v_filters -> 'datasetId' is not null and jsonb_typeof(v_filters -> 'datasetId') <> 'null' and not (jsonb_typeof(v_filters -> 'datasetId') = 'array' and jsonb_array_length(v_filters -> 'datasetId') = 0)) or x."dataset_id" = any((case when jsonb_typeof(v_filters -> 'datasetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'datasetId')) else array[v_filters ->> 'datasetId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'model' is not null and jsonb_typeof(v_filters -> 'model') <> 'null' and not (jsonb_typeof(v_filters -> 'model') = 'array' and jsonb_array_length(v_filters -> 'model') = 0)) or (x."model")::text = any((case when jsonb_typeof(v_filters -> 'model') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'model')) else array[v_filters ->> 'model'] end)::text[]))
        and (not (v_filters -> 'promptName' is not null and jsonb_typeof(v_filters -> 'promptName') <> 'null' and not (jsonb_typeof(v_filters -> 'promptName') = 'array' and jsonb_array_length(v_filters -> 'promptName') = 0)) or (x."prompt_name")::text = any((case when jsonb_typeof(v_filters -> 'promptName') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'promptName')) else array[v_filters ->> 'promptName'] end)::text[]))
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (not (v_filters -> 'datasetId' is not null and jsonb_typeof(v_filters -> 'datasetId') <> 'null' and not (jsonb_typeof(v_filters -> 'datasetId') = 'array' and jsonb_array_length(v_filters -> 'datasetId') = 0)) or x."dataset_id" = any((case when jsonb_typeof(v_filters -> 'datasetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'datasetId')) else array[v_filters ->> 'datasetId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'model' is not null and jsonb_typeof(v_filters -> 'model') <> 'null' and not (jsonb_typeof(v_filters -> 'model') = 'array' and jsonb_array_length(v_filters -> 'model') = 0)) or (x."model")::text = any((case when jsonb_typeof(v_filters -> 'model') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'model')) else array[v_filters ->> 'model'] end)::text[]))
        and (not (v_filters -> 'promptName' is not null and jsonb_typeof(v_filters -> 'promptName') <> 'null' and not (jsonb_typeof(v_filters -> 'promptName') = 'array' and jsonb_array_length(v_filters -> 'promptName') = 0)) or (x."prompt_name")::text = any((case when jsonb_typeof(v_filters -> 'promptName') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'promptName')) else array[v_filters ->> 'promptName'] end)::text[]))
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (coalesce(x."finished_at", 'epoch'::timestamptz) >= (v_after ->> 0)::timestamptz and ((coalesce(x."finished_at", 'epoch'::timestamptz) > (v_after ->> 0)::timestamptz) or (coalesce(x."finished_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'finishedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'dataset_id', x."dataset_id", 'tenant_id', x."tenant_id", 'prompt_name', x."prompt_name", 'prompt_version', x."prompt_version", 'model', x."model", 'config', x."config", 'scorers', x."scorers", 'scorer_hash', x."scorer_hash", 'split', x."split", 'status', x."status", 'summary', x."summary", 'created_at', x."created_at", 'finished_at', x."finished_at") as j, jsonb_build_array((coalesce(x."finished_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (not (v_filters -> 'datasetId' is not null and jsonb_typeof(v_filters -> 'datasetId') <> 'null' and not (jsonb_typeof(v_filters -> 'datasetId') = 'array' and jsonb_array_length(v_filters -> 'datasetId') = 0)) or x."dataset_id" = any((case when jsonb_typeof(v_filters -> 'datasetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'datasetId')) else array[v_filters ->> 'datasetId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'model' is not null and jsonb_typeof(v_filters -> 'model') <> 'null' and not (jsonb_typeof(v_filters -> 'model') = 'array' and jsonb_array_length(v_filters -> 'model') = 0)) or (x."model")::text = any((case when jsonb_typeof(v_filters -> 'model') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'model')) else array[v_filters ->> 'model'] end)::text[]))
        and (not (v_filters -> 'promptName' is not null and jsonb_typeof(v_filters -> 'promptName') <> 'null' and not (jsonb_typeof(v_filters -> 'promptName') = 'array' and jsonb_array_length(v_filters -> 'promptName') = 0)) or (x."prompt_name")::text = any((case when jsonb_typeof(v_filters -> 'promptName') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'promptName')) else array[v_filters ->> 'promptName'] end)::text[]))
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
        and (v_after is null or (coalesce(x."finished_at", 'epoch'::timestamptz), x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."finished_at", 'epoch'::timestamptz) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."eval_runs" x
      where coalesce(x."tenant_id"::text, '') = coalesce(page_eval_runs.tenant::text, '')
        and (not (v_filters -> 'datasetId' is not null and jsonb_typeof(v_filters -> 'datasetId') <> 'null' and not (jsonb_typeof(v_filters -> 'datasetId') = 'array' and jsonb_array_length(v_filters -> 'datasetId') = 0)) or x."dataset_id" = any((case when jsonb_typeof(v_filters -> 'datasetId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'datasetId')) else array[v_filters ->> 'datasetId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'model' is not null and jsonb_typeof(v_filters -> 'model') <> 'null' and not (jsonb_typeof(v_filters -> 'model') = 'array' and jsonb_array_length(v_filters -> 'model') = 0)) or (x."model")::text = any((case when jsonb_typeof(v_filters -> 'model') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'model')) else array[v_filters ->> 'model'] end)::text[]))
        and (not (v_filters -> 'promptName' is not null and jsonb_typeof(v_filters -> 'promptName') <> 'null' and not (jsonb_typeof(v_filters -> 'promptName') = 'array' and jsonb_array_length(v_filters -> 'promptName') = 0)) or (x."prompt_name")::text = any((case when jsonb_typeof(v_filters -> 'promptName') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'promptName')) else array[v_filters ->> 'promptName'] end)::text[]))
        and (v_search is null or x."prompt_name" ilike v_search or x."model" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.page_posts (
  tenant  uuid,
  filters jsonb DEFAULT '{}'::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_posts.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_archived boolean := coalesce(nullif(case when jsonb_typeof(v_filters -> 'archived') = 'array' then v_filters #>> '{archived,0}' else v_filters ->> 'archived' end, '') = 'true', false);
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
  if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'boardId') = 'array' then v_filters -> 'boardId' when jsonb_typeof(v_filters -> 'boardId') in ('string', 'number') then jsonb_build_array(v_filters -> 'boardId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') or exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'authorId') = 'array' then v_filters -> 'authorId' when jsonb_typeof(v_filters -> 'authorId') in ('string', 'number') then jsonb_build_array(v_filters -> 'authorId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') then
    raise exception 'boardId and authorId are uuids' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'boardId') then
      raise exception 'facet is one of status, boardId' using errcode = '22023', hint = 'POST_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'boardId' then (x."board_id")::text end) as v
      from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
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
      select 1 from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('active', 'new', 'top') then
    raise exception 'sort is one of active, new, top' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'boardId', x."board_id", 'authorId', x."author_id", 'mine', coalesce(x."author_id" = (select auth.uid()), false), 'title', x."title", 'body', x."body", 'status', x."status", 'moderation', x."moderation_status", 'pinnedAt', x."pinned_at", 'lockedAt', x."locked_at", 'archivedAt', x."archived_at", 'mergedIntoId', x."merged_into_id", 'replyCount', x."reply_count", 'lastActivityAt', x."last_activity_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) || jsonb_build_object('votes', jsonb_build_object('score', x.vote_score, 'up', x.vote_up, 'down', x.vote_down, 'vote', coalesce((
      select r."value" from "better_supabase"."reactions" r
      where r."tenant_id" = x."tenant_id" and r."subject_type" = 'post'
        and r."subject_id" = x."id"::text and r."kind" = 'vote'
        and r."user_id" = (select auth.uid())
    ), 0))) as j, jsonb_build_array((coalesce(x."pinned_at", '-infinity'::timestamptz))::text, (coalesce(x."last_activity_at", x."created_at"))::text, (x."id")::text) as k
    from (
      select * from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
        and (v_after is null or (coalesce(x."pinned_at", '-infinity'::timestamptz) >= (v_after ->> 0)::timestamptz and ((coalesce(x."pinned_at", '-infinity'::timestamptz) > (v_after ->> 0)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and coalesce(x."last_activity_at", x."created_at") < (v_after ->> 1)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and coalesce(x."last_activity_at", x."created_at") = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by coalesce(x."pinned_at", '-infinity'::timestamptz) asc, coalesce(x."last_activity_at", x."created_at") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'boardId', x."board_id", 'authorId', x."author_id", 'mine', coalesce(x."author_id" = (select auth.uid()), false), 'title', x."title", 'body', x."body", 'status', x."status", 'moderation', x."moderation_status", 'pinnedAt', x."pinned_at", 'lockedAt', x."locked_at", 'archivedAt', x."archived_at", 'mergedIntoId', x."merged_into_id", 'replyCount', x."reply_count", 'lastActivityAt', x."last_activity_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) || jsonb_build_object('votes', jsonb_build_object('score', x.vote_score, 'up', x.vote_up, 'down', x.vote_down, 'vote', coalesce((
      select r."value" from "better_supabase"."reactions" r
      where r."tenant_id" = x."tenant_id" and r."subject_type" = 'post'
        and r."subject_id" = x."id"::text and r."kind" = 'vote'
        and r."user_id" = (select auth.uid())
    ), 0))) as j, jsonb_build_array((coalesce(x."pinned_at", '-infinity'::timestamptz))::text, (coalesce(x."last_activity_at", x."created_at"))::text, (x."id")::text) as k
    from (
      select * from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
        and (v_after is null or (coalesce(x."pinned_at", '-infinity'::timestamptz) <= (v_after ->> 0)::timestamptz and ((coalesce(x."pinned_at", '-infinity'::timestamptz) < (v_after ->> 0)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and coalesce(x."last_activity_at", x."created_at") < (v_after ->> 1)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and coalesce(x."last_activity_at", x."created_at") = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by coalesce(x."pinned_at", '-infinity'::timestamptz) desc, coalesce(x."last_activity_at", x."created_at") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'active' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'boardId', x."board_id", 'authorId', x."author_id", 'mine', coalesce(x."author_id" = (select auth.uid()), false), 'title', x."title", 'body', x."body", 'status', x."status", 'moderation', x."moderation_status", 'pinnedAt', x."pinned_at", 'lockedAt', x."locked_at", 'archivedAt', x."archived_at", 'mergedIntoId', x."merged_into_id", 'replyCount', x."reply_count", 'lastActivityAt', x."last_activity_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) || jsonb_build_object('votes', jsonb_build_object('score', x.vote_score, 'up', x.vote_up, 'down', x.vote_down, 'vote', coalesce((
      select r."value" from "better_supabase"."reactions" r
      where r."tenant_id" = x."tenant_id" and r."subject_type" = 'post'
        and r."subject_id" = x."id"::text and r."kind" = 'vote'
        and r."user_id" = (select auth.uid())
    ), 0))) as j, jsonb_build_array((coalesce(x."pinned_at", '-infinity'::timestamptz))::text, (coalesce(x."last_activity_at", x."created_at"))::text, (x."id")::text) as k
    from (
      select * from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
        and (v_after is null or (coalesce(x."pinned_at", '-infinity'::timestamptz) >= (v_after ->> 0)::timestamptz and ((coalesce(x."pinned_at", '-infinity'::timestamptz) > (v_after ->> 0)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and coalesce(x."last_activity_at", x."created_at") < (v_after ->> 1)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and coalesce(x."last_activity_at", x."created_at") = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by coalesce(x."pinned_at", '-infinity'::timestamptz) asc, coalesce(x."last_activity_at", x."created_at") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'active' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'boardId', x."board_id", 'authorId', x."author_id", 'mine', coalesce(x."author_id" = (select auth.uid()), false), 'title', x."title", 'body', x."body", 'status', x."status", 'moderation', x."moderation_status", 'pinnedAt', x."pinned_at", 'lockedAt', x."locked_at", 'archivedAt', x."archived_at", 'mergedIntoId', x."merged_into_id", 'replyCount', x."reply_count", 'lastActivityAt', x."last_activity_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) || jsonb_build_object('votes', jsonb_build_object('score', x.vote_score, 'up', x.vote_up, 'down', x.vote_down, 'vote', coalesce((
      select r."value" from "better_supabase"."reactions" r
      where r."tenant_id" = x."tenant_id" and r."subject_type" = 'post'
        and r."subject_id" = x."id"::text and r."kind" = 'vote'
        and r."user_id" = (select auth.uid())
    ), 0))) as j, jsonb_build_array((coalesce(x."pinned_at", '-infinity'::timestamptz))::text, (coalesce(x."last_activity_at", x."created_at"))::text, (x."id")::text) as k
    from (
      select * from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
        and (v_after is null or (coalesce(x."pinned_at", '-infinity'::timestamptz) <= (v_after ->> 0)::timestamptz and ((coalesce(x."pinned_at", '-infinity'::timestamptz) < (v_after ->> 0)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and coalesce(x."last_activity_at", x."created_at") < (v_after ->> 1)::timestamptz) or (coalesce(x."pinned_at", '-infinity'::timestamptz) = (v_after ->> 0)::timestamptz and coalesce(x."last_activity_at", x."created_at") = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by coalesce(x."pinned_at", '-infinity'::timestamptz) desc, coalesce(x."last_activity_at", x."created_at") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'new' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'boardId', x."board_id", 'authorId', x."author_id", 'mine', coalesce(x."author_id" = (select auth.uid()), false), 'title', x."title", 'body', x."body", 'status', x."status", 'moderation', x."moderation_status", 'pinnedAt', x."pinned_at", 'lockedAt', x."locked_at", 'archivedAt', x."archived_at", 'mergedIntoId', x."merged_into_id", 'replyCount', x."reply_count", 'lastActivityAt', x."last_activity_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) || jsonb_build_object('votes', jsonb_build_object('score', x.vote_score, 'up', x.vote_up, 'down', x.vote_down, 'vote', coalesce((
      select r."value" from "better_supabase"."reactions" r
      where r."tenant_id" = x."tenant_id" and r."subject_type" = 'post'
        and r."subject_id" = x."id"::text and r."kind" = 'vote'
        and r."user_id" = (select auth.uid())
    ), 0))) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'new' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'boardId', x."board_id", 'authorId', x."author_id", 'mine', coalesce(x."author_id" = (select auth.uid()), false), 'title', x."title", 'body', x."body", 'status', x."status", 'moderation', x."moderation_status", 'pinnedAt', x."pinned_at", 'lockedAt', x."locked_at", 'archivedAt', x."archived_at", 'mergedIntoId', x."merged_into_id", 'replyCount', x."reply_count", 'lastActivityAt', x."last_activity_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) || jsonb_build_object('votes', jsonb_build_object('score', x.vote_score, 'up', x.vote_up, 'down', x.vote_down, 'vote', coalesce((
      select r."value" from "better_supabase"."reactions" r
      where r."tenant_id" = x."tenant_id" and r."subject_type" = 'post'
        and r."subject_id" = x."id"::text and r."kind" = 'vote'
        and r."user_id" = (select auth.uid())
    ), 0))) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
        and (v_after is null or (x."created_at" <= (v_after ->> 0)::timestamptz and ((x."created_at" < (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'top' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'boardId', x."board_id", 'authorId', x."author_id", 'mine', coalesce(x."author_id" = (select auth.uid()), false), 'title', x."title", 'body', x."body", 'status', x."status", 'moderation', x."moderation_status", 'pinnedAt', x."pinned_at", 'lockedAt', x."locked_at", 'archivedAt', x."archived_at", 'mergedIntoId', x."merged_into_id", 'replyCount', x."reply_count", 'lastActivityAt', x."last_activity_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) || jsonb_build_object('votes', jsonb_build_object('score', x.vote_score, 'up', x.vote_up, 'down', x.vote_down, 'vote', coalesce((
      select r."value" from "better_supabase"."reactions" r
      where r."tenant_id" = x."tenant_id" and r."subject_type" = 'post'
        and r."subject_id" = x."id"::text and r."kind" = 'vote'
        and r."user_id" = (select auth.uid())
    ), 0))) as j, jsonb_build_array((x.vote_score)::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
        and (v_after is null or (x.vote_score >= (v_after ->> 0)::integer and ((x.vote_score > (v_after ->> 0)::integer) or (x.vote_score = (v_after ->> 0)::integer and x."created_at" < (v_after ->> 1)::timestamptz) or (x.vote_score = (v_after ->> 0)::integer and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x.vote_score asc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'top' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organizationId', x."tenant_id", 'boardId', x."board_id", 'authorId', x."author_id", 'mine', coalesce(x."author_id" = (select auth.uid()), false), 'title', x."title", 'body', x."body", 'status', x."status", 'moderation', x."moderation_status", 'pinnedAt', x."pinned_at", 'lockedAt', x."locked_at", 'archivedAt', x."archived_at", 'mergedIntoId', x."merged_into_id", 'replyCount', x."reply_count", 'lastActivityAt', x."last_activity_at", 'createdAt', x."created_at", 'updatedAt', x."updated_at", 'aiOrigin', case when x."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', x."ai_model", 'generatedAt', x."ai_generated_at", 'reviewedBy', x."ai_reviewed_by", 'reviewedAt', x."ai_reviewed_at")) end) || jsonb_build_object('votes', jsonb_build_object('score', x.vote_score, 'up', x.vote_up, 'down', x.vote_down, 'vote', coalesce((
      select r."value" from "better_supabase"."reactions" r
      where r."tenant_id" = x."tenant_id" and r."subject_type" = 'post'
        and r."subject_id" = x."id"::text and r."kind" = 'vote'
        and r."user_id" = (select auth.uid())
    ), 0))) as j, jsonb_build_array((x.vote_score)::text, (x."created_at")::text, (x."id")::text) as k
    from (
      select * from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
        and (v_after is null or (x.vote_score <= (v_after ->> 0)::integer and ((x.vote_score < (v_after ->> 0)::integer) or (x.vote_score = (v_after ->> 0)::integer and x."created_at" < (v_after ->> 1)::timestamptz) or (x.vote_score = (v_after ->> 0)::integer and x."created_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x.vote_score desc, x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from (select t.*, coalesce(s."score", 0) as vote_score, coalesce(s."up", 0) as vote_up, coalesce(s."down", 0) as vote_down
    from "better_supabase"."posts" t
    left join "better_supabase"."reaction_scores" s on s."tenant_id" = t."tenant_id" and s."subject_type" = 'post' and s."subject_id" = t."id"::text) x
      where x."tenant_id" = page_posts.tenant
        and (not (v_filters -> 'boardId' is not null and jsonb_typeof(v_filters -> 'boardId') <> 'null' and not (jsonb_typeof(v_filters -> 'boardId') = 'array' and jsonb_array_length(v_filters -> 'boardId') = 0)) or x."board_id" = any((case when jsonb_typeof(v_filters -> 'boardId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'boardId')) else array[v_filters ->> 'boardId'] end)::uuid[]))
        and (not (v_filters -> 'status' is not null and jsonb_typeof(v_filters -> 'status') <> 'null' and not (jsonb_typeof(v_filters -> 'status') = 'array' and jsonb_array_length(v_filters -> 'status') = 0)) or (x."status")::text = any((case when jsonb_typeof(v_filters -> 'status') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'status')) else array[v_filters ->> 'status'] end)::text[]))
        and (not (v_filters -> 'authorId' is not null and jsonb_typeof(v_filters -> 'authorId') <> 'null' and not (jsonb_typeof(v_filters -> 'authorId') = 'array' and jsonb_array_length(v_filters -> 'authorId') = 0)) or x."author_id" = any((case when jsonb_typeof(v_filters -> 'authorId') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'authorId')) else array[v_filters ->> 'authorId'] end)::uuid[]))
        and (coalesce(nullif(case when jsonb_typeof(v_filters -> 'merged') = 'array' then v_filters #>> '{merged,0}' else v_filters ->> 'merged' end, '') = 'true', false) or x."merged_into_id" is null)
        and (case when v_archived then x."archived_at" is not null else x."archived_at" is null end)
        and (v_search is null or x."title" ilike v_search or x."body" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.probe_knowledge_recall (
  tenant    uuid    DEFAULT NULL::uuid,
  sample    integer DEFAULT 50,
  k         integer DEFAULT 8,
  ef_search integer DEFAULT NULL::integer
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_k integer := least(greatest(coalesce(probe_knowledge_recall.k, 8), 1), 100);
  v_row record;
  v_found double precision[];
  v_exact double precision[];
  v_share numeric;
  v_sampled integer := 0;
  v_total numeric := 0;
  v_worst numeric := 1;
  v_started timestamptz;
  v_index_ms numeric := 0;
  v_exact_ms numeric := 0;
  v_plan json;
  v_index_used boolean;
  v_scan text := current_setting('hnsw.iterative_scan', true);
  v_indexscan text := current_setting('enable_indexscan');
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  if probe_knowledge_recall.sample not between 1 and 1000 then
    raise exception 'sample must be from 1 to 1000' using errcode = '22023', hint = 'KNOWLEDGE_INVALID';
  end if;
  perform set_config('hnsw.iterative_scan', 'relaxed_order', true);
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(probe_knowledge_recall.ef_search, 1), 1000)::text, true);
  end if;
  for v_row in
    select t."document_id" as document_id, t."idx" as idx, t."embedding" as embedding, x."embedding_model" as model
    from "better_supabase"."knowledge_chunks" t join "better_supabase"."knowledge_documents" x on x."id" = t."document_id"
    where t."embedding" is not null and x."embedding_model" is not null
      and (x."tenant_id" = probe_knowledge_recall.tenant or x."tenant_id" is null)
    order by random()
    limit coalesce(probe_knowledge_recall.sample, 50)
  loop
    if v_plan is null then
      execute 'explain (format json) ' || $query$select n.distance from (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ) n order by n.distance limit $6$query$
        into v_plan using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
      v_index_used := position('embedding_idx' in v_plan::text) > 0;
    end if;
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$select n.distance from (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
    order by t."embedding" operator(extensions.<=>) $1
    limit least($6 * 4, 400)
  ) n order by n.distance limit $6$query$ || ') r'
      into v_found using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_index_ms := v_index_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', 'off', true);
    v_started := clock_timestamp();
    execute 'select array_agg(r.distance) from (' || $query$select n.distance from (
    select t."embedding" operator(extensions.<=>) $1 as distance
    from "better_supabase"."knowledge_chunks" t
    where t."embedding" is not null and (t."document_id", t."idx") <> ($2, $3)
      and t."document_id" in (select x."id" from "better_supabase"."knowledge_documents" x where (x."tenant_id" = $4 or x."tenant_id" is null) and x."embedding_model" = $5)
    order by t."embedding" operator(extensions.<=>) $1
    limit $6
  ) n order by n.distance limit $6$query$ || ') r'
      into v_exact using v_row.embedding, v_row.document_id, v_row.idx, probe_knowledge_recall.tenant, v_row.model, v_k;
    v_exact_ms := v_exact_ms + extract(epoch from clock_timestamp() - v_started) * 1000;
    perform set_config('enable_indexscan', v_indexscan, true);
    continue when v_exact is null;
    select count(*)::numeric / cardinality(v_exact) into v_share
    from unnest(v_found) f(distance)
    where f.distance <= (select max(e.distance) from unnest(v_exact) e(distance));
    v_sampled := v_sampled + 1;
    v_total := v_total + v_share;
    v_worst := least(v_worst, v_share);
  end loop;
  if probe_knowledge_recall.ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(nullif(v_scan, ''), 'off'), true);
  return jsonb_build_object(
    'sampled', v_sampled,
    'k', v_k,
    'recall_bps', case when v_sampled > 0 then floor(v_total * 10000 / v_sampled)::integer end,
    'worst_bps', case when v_sampled > 0 then floor(v_worst * 10000)::integer end,
    'index_used', coalesce(v_index_used, false),
    'index_ms', case when v_sampled > 0 then round(v_index_ms / v_sampled, 2) end,
    'exact_ms', case when v_sampled > 0 then round(v_exact_ms / v_sampled, 2) end
  );
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.public_content_entries (
  tenant    uuid,
  type      text                     DEFAULT NULL::text,
  locale    text                     DEFAULT NULL::text,
  page_size integer                  DEFAULT 20,
  before    timestamp with time zone DEFAULT NULL::timestamp WITH time zone,
  before_id uuid                     DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE sql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.public_content_entry (
  tenant uuid,
  type   text,
  slug   text,
  locale text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  STABLE
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.publish_content_entry (
  entry_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.purge_post (
  post_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."posts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."posts" x where x."id" = purge_post.post_id for update;
  if not found then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.read'), false) and (v_row."moderation_status" = 'visible' or coalesce(v_row."author_id" = (select auth.uid()), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)))) then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)) or coalesce(v_row."author_id" = auth.uid(), false)) then
    raise exception 'not allowed to purge this post' using errcode = '42501', hint = 'POST_FORBIDDEN';
  end if;
  delete from "better_supabase"."posts" x where x."id" = v_row."id";
  perform "better_supabase".emit_event('post.purged', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id"), 'posts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/posts');
  perform better_supabase.audit_event(
    event_type => 'post.purged',
    category => 'data',
    target_type => 'post',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'post purged',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'mine', coalesce(v_row."author_id" = (select auth.uid()), false), 'title', v_row."title", 'body', v_row."body", 'status', v_row."status", 'moderation', v_row."moderation_status", 'pinnedAt', v_row."pinned_at", 'lockedAt', v_row."locked_at", 'archivedAt', v_row."archived_at", 'mergedIntoId', v_row."merged_into_id", 'replyCount', v_row."reply_count", 'lastActivityAt', v_row."last_activity_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('votes', "better_supabase"."vote_tally"(v_row."tenant_id", 'post', v_row."id"::text));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_ai_notice (
  chat    uuid,
  version text,
  locale  text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."ai_notice_receipts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null or not "better_supabase"."ai_chat_can_read"(record_ai_notice.chat) then
    raise exception 'No chat %', record_ai_notice.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if coalesce(length(trim(record_ai_notice.version)), 0) not between 1 and 100 then
    raise exception 'a notice version has 1 to 100 characters' using errcode = '22023', hint = 'AI_NOTICE_INVALID';
  end if;
  if length(nullif(trim(record_ai_notice.locale), '')) not between 2 and 35 then
    raise exception 'a notice locale is a language tag of 2 to 35 characters' using errcode = '22023', hint = 'AI_NOTICE_INVALID';
  end if;
  insert into "better_supabase"."ai_notice_receipts" ("chat_id", "user_id", "notice_version", "locale")
  values (record_ai_notice.chat, auth.uid(), trim(record_ai_notice.version), nullif(trim(record_ai_notice.locale), ''))
  on conflict ("chat_id", "user_id", "notice_version") do nothing;
  select * into v_row from "better_supabase"."ai_notice_receipts" x
  where x."chat_id" = record_ai_notice.chat and x."user_id" = auth.uid() and x."notice_version" = trim(record_ai_notice.version);
  return jsonb_build_object('chat_id', v_row."chat_id", 'user_id', v_row."user_id", 'version', v_row."notice_version", 'locale', v_row."locale", 'shown_at', v_row."shown_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_e_invoice_delivery (
  tenant        uuid,
  direction     text,
  channel       text,
  message_id    text DEFAULT NULL::text,
  format        text DEFAULT NULL::text,
  state         text DEFAULT NULL::text,
  invoice       uuid DEFAULT NULL::uuid,
  reason        text DEFAULT NULL::text,
  document_hash text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."invoices";
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_state text;
  v_created boolean := true;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', record_e_invoice_delivery.tenant, 'invoices.send'), false)) then
    raise exception 'not allowed to send invoices in this organization' using errcode = '42501', hint = 'INVOICE_FORBIDDEN';
  end if;
  if record_e_invoice_delivery.direction not in ('outbound', 'inbound') then
    raise exception 'direction is outbound or inbound' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_state := coalesce(record_e_invoice_delivery.state, case
    when record_e_invoice_delivery.direction = 'outbound' and record_e_invoice_delivery.message_id is null then 'ready'
    when record_e_invoice_delivery.direction = 'outbound' then 'queued'
    when record_e_invoice_delivery.invoice is null then 'unmatched'
    else 'received' end);
  if v_state not in ('ready', 'queued', 'pending', 'delivered', 'approved', 'rejected', 'received', 'unmatched')
    or (record_e_invoice_delivery.direction = 'outbound' and v_state in ('received', 'unmatched'))
    or (record_e_invoice_delivery.direction = 'inbound' and v_state not in ('received', 'unmatched'))
    or (record_e_invoice_delivery.direction = 'outbound' and record_e_invoice_delivery.invoice is null)
    or nullif(trim(record_e_invoice_delivery.channel), '') is null
    or (nullif(trim(record_e_invoice_delivery.message_id), '') is null and v_state <> 'ready') then
    raise exception 'a delivery needs a channel, a message id unless it is ready, and a state that fits its direction (an outbound one an invoice)' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  if record_e_invoice_delivery.invoice is not null then
    select * into v_row from "better_supabase"."invoices" x
    where x."id" = record_e_invoice_delivery.invoice and x."tenant_id" = record_e_invoice_delivery.tenant;
    if v_row."id" is null then
      raise exception 'no such invoice in this organization' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
    end if;
  end if;
  insert into "better_supabase"."e_invoice_deliveries" ("tenant_id", "invoice_id", "direction", "format", "channel", "message_id", "state", "reason", "document_hash", "retention_required")
  values (record_e_invoice_delivery.tenant, record_e_invoice_delivery.invoice, record_e_invoice_delivery.direction, nullif(trim(record_e_invoice_delivery.format), ''), record_e_invoice_delivery.channel, nullif(trim(record_e_invoice_delivery.message_id), ''), v_state, nullif(trim(record_e_invoice_delivery.reason), ''), record_e_invoice_delivery.document_hash, nullif(trim(record_e_invoice_delivery.message_id), '') is not null)
  on conflict ("tenant_id", "channel", "message_id") do nothing
  returning * into v_delivery;
  if v_delivery."id" is null then
    v_created := false;
    select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
    where x."tenant_id" = record_e_invoice_delivery.tenant and x."channel" = record_e_invoice_delivery.channel and x."message_id" = record_e_invoice_delivery.message_id;
  elsif v_row."id" is not null then
    if v_state = 'received' then
      perform "better_supabase".emit_event('invoice.e_invoice_received', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_received',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_received',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_state <> 'ready' then
      perform "better_supabase".emit_event('invoice.e_invoice_sent', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_sent',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_sent',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    end if;
  end if;
  return jsonb_build_object('created', v_created, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_e_invoice_response (
  delivery      uuid,
  response_code text,
  reason        text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_row "better_supabase"."invoices";
  v_from text;
  v_code text := upper(trim(record_e_invoice_response.response_code));
  v_to text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_code is null or v_code not in ('AB', 'IP', 'UQ', 'CA', 'AP', 'RE', 'PD') then
    raise exception 'a response code is AB, IP, UQ, CA, RE, AP or PD' using errcode = '22023', hint = 'E_INVOICE_RESPONSE_INVALID';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = record_e_invoice_response.delivery and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."id" is null then
    raise exception 'no such delivery you can update' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  v_from := v_delivery."state";
  if v_from in ('ready', 'unmatched') then
    raise exception 'only a document that was sent or received has a response' using errcode = '55000', hint = 'E_INVOICE_DELIVERY_STATE';
  end if;
  if v_delivery."direction" = 'inbound' and v_code in ('CA', 'RE', 'AP', 'PD') then
    -- To accept or reject a supplier's invoice is a decision.
    if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  end if;
  v_to := case
    when v_code = 'RE' then 'rejected'
    when v_code in ('CA', 'AP', 'PD') then 'approved'
    when v_from in ('queued', 'pending') then 'delivered'
    else v_from end;
  if v_code = v_delivery."response_code"
    or (case v_code when 'AB' then 1 when 'IP' then 2 when 'UQ' then 2 when 'CA' then 3 when 'AP' then 4 when 'RE' then 4 when 'PD' then 5 else 0 end) < (case v_delivery."response_code" when 'AB' then 1 when 'IP' then 2 when 'UQ' then 2 when 'CA' then 3 when 'AP' then 4 when 'RE' then 4 when 'PD' then 5 else 0 end)
    or (v_from in ('approved', 'rejected') and (v_code in ('AB', 'IP', 'UQ') or v_to <> v_from)) then
    return jsonb_build_object('changed', false, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
  end if;
  update "better_supabase"."e_invoice_deliveries" x set
    "state" = v_to,
    "response_code" = v_code,
    "reason" = left(nullif(trim(record_e_invoice_response.reason), ''), 2000),
    "updated_at" = now()
  where x."id" = v_delivery."id"
  returning * into v_delivery;
  select * into v_row from "better_supabase"."invoices" x
  where x."id" = v_delivery."invoice_id" and x."tenant_id" = v_delivery."tenant_id";
  if v_row."id" is not null then
    perform "better_supabase".emit_event('invoice.e_invoice_responded', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_code, 'direction', v_delivery."direction"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_responded',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_responded',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_code, 'direction', v_delivery."direction")
  );
    if v_from is distinct from v_to and v_to = 'delivered' then
      perform "better_supabase".emit_event('invoice.e_invoice_delivered', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_delivered',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_delivered',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_from is distinct from v_to and v_to = 'rejected' then
      perform "better_supabase".emit_event('invoice.e_invoice_rejected', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_rejected',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_rejected',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_from is distinct from v_to then
      perform "better_supabase".emit_event('invoice.e_invoice_approved', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_approved',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_approved',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    end if;
  end if;
  return jsonb_build_object('changed', true, 'delivery', jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at"));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_eval_calibration (
  scorer jsonb,
  labels jsonb,
  tenant uuid  DEFAULT NULL::uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_calibrations"%rowtype;
  v_items integer;
  v_false_passes integer;
  v_false_fails integer;
begin
  if jsonb_typeof(record_eval_calibration.scorer) is distinct from 'object' or jsonb_typeof(record_eval_calibration.labels) is distinct from 'array' then
    raise exception 'scorer must be a JSON object and labels a JSON array' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(record_eval_calibration.labels) e
    where jsonb_typeof(e.value -> 'expected') is distinct from 'boolean' or jsonb_typeof(e.value -> 'actual') is distinct from 'boolean'
  ) or jsonb_array_length(record_eval_calibration.labels) = 0 then
    raise exception 'every label needs an expected and an actual verdict' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  select count(*),
    count(*) filter (where e.value -> 'actual' = 'true'::jsonb and e.value -> 'expected' = 'false'::jsonb),
    count(*) filter (where e.value -> 'actual' = 'false'::jsonb and e.value -> 'expected' = 'true'::jsonb)
  into v_items, v_false_passes, v_false_fails
  from jsonb_array_elements(record_eval_calibration.labels) e;
  insert into "better_supabase"."eval_calibrations" ("tenant_id", "scorer", "scorer_hash", "items", "agreed", "false_passes", "false_fails", "agreement_bps")
  values (record_eval_calibration.tenant, record_eval_calibration.scorer, encode(extensions.digest(record_eval_calibration.scorer::text, 'sha256'), 'hex'),
    v_items, v_items - v_false_passes - v_false_fails, v_false_passes, v_false_fails,
    floor((v_items - v_false_passes - v_false_fails) * 10000.0 / v_items)::integer)
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'scorer', v_row."scorer", 'scorer_hash', v_row."scorer_hash", 'items', v_row."items", 'agreed', v_row."agreed", 'false_passes', v_row."false_passes", 'false_fails', v_row."false_fails", 'agreement_bps', v_row."agreement_bps", 'created_at', v_row."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.record_eval_monitor_score (
  monitor uuid,
  run     uuid,
  scores  jsonb DEFAULT '{}'::jsonb,
  error   text  DEFAULT NULL::text
)
  RETURNS void
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_scores jsonb := coalesce(record_eval_monitor_score.scores, '{}'::jsonb);
begin
  if not exists (select 1 from "better_supabase"."eval_monitors" x where x."id" = record_eval_monitor_score.monitor) then
    raise exception 'No eval monitor %', record_eval_monitor_score.monitor using errcode = 'P0002', hint = 'AI_EVAL_MONITOR_NOT_FOUND';
  end if;
  if jsonb_typeof(v_scores) <> 'object' then
    raise exception 'scores must be a JSON object' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  insert into "better_supabase"."eval_monitor_scores" ("monitor_id", "run_id", "scores", "passed", "error")
  values (record_eval_monitor_score.monitor, record_eval_monitor_score.run, v_scores,
    record_eval_monitor_score.error is null and not exists (select 1 from jsonb_each(v_scores) e where (e.value ->> 'passed') is distinct from 'true'),
    record_eval_monitor_score.error)
  on conflict ("monitor_id", "run_id") do update set
    "scores" = excluded."scores", "passed" = excluded."passed", "error" = excluded."error";
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.restore_content_entry (
  entry_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
  perform "better_supabase".emit_event('content_entry.restored', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"), 'content-entries/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/content');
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.restore_post (
  post_id uuid
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."posts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."posts" x where x."id" = restore_post.post_id for update;
  if not found then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.read'), false) and (v_row."moderation_status" = 'visible' or coalesce(v_row."author_id" = (select auth.uid()), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)))) then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)) or coalesce(v_row."author_id" = auth.uid(), false)) then
    raise exception 'not allowed to change this post' using errcode = '42501', hint = 'POST_FORBIDDEN';
  end if;
  if v_row."archived_at" is null then
    return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'mine', coalesce(v_row."author_id" = (select auth.uid()), false), 'title', v_row."title", 'body', v_row."body", 'status', v_row."status", 'moderation', v_row."moderation_status", 'pinnedAt', v_row."pinned_at", 'lockedAt', v_row."locked_at", 'archivedAt', v_row."archived_at", 'mergedIntoId', v_row."merged_into_id", 'replyCount', v_row."reply_count", 'lastActivityAt', v_row."last_activity_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('votes', "better_supabase"."vote_tally"(v_row."tenant_id", 'post', v_row."id"::text));
  end if;
  update "better_supabase"."posts" x set
    "archived_at" = null,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('post.restored', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id"), 'posts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/posts');
  perform better_supabase.audit_event(
    event_type => 'post.restored',
    category => 'data',
    target_type => 'post',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'post restored',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id")
  );
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'mine', coalesce(v_row."author_id" = (select auth.uid()), false), 'title', v_row."title", 'body', v_row."body", 'status', v_row."status", 'moderation', v_row."moderation_status", 'pinnedAt', v_row."pinned_at", 'lockedAt', v_row."locked_at", 'archivedAt', v_row."archived_at", 'mergedIntoId', v_row."merged_into_id", 'replyCount', v_row."reply_count", 'lastActivityAt', v_row."last_activity_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('votes', "better_supabase"."vote_tally"(v_row."tenant_id", 'post', v_row."id"::text));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.schedule_content_entry (
  entry_id uuid,
  at       timestamp with time zone
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
    perform "better_supabase".emit_event('content_entry.unscheduled', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"), 'content-entries/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/content');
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
  perform "better_supabase".emit_event('content_entry.scheduled', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"), 'content-entries/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/content');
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
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_e_invoice_delivery_state (
  delivery   uuid,
  state      text,
  reason     text DEFAULT NULL::text,
  invoice    uuid DEFAULT NULL::uuid,
  message_id text DEFAULT NULL::text
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_delivery "better_supabase"."e_invoice_deliveries";
  v_row "better_supabase"."invoices";
  v_target uuid;
  v_from text;
  v_to text := set_e_invoice_delivery_state.state;
  v_message text := nullif(trim(set_e_invoice_delivery_state.message_id), '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_delivery from "better_supabase"."e_invoice_deliveries" x
  where x."id" = set_e_invoice_delivery_state.delivery and ((auth.role() = 'service_role') or coalesce(better_supabase.can('tenant', x."tenant_id", 'invoices.send'), false)) for update;
  if v_delivery."id" is null then
    raise exception 'no such delivery you can update' using errcode = 'P0002', hint = 'E_INVOICE_DELIVERY_NOT_FOUND';
  end if;
  v_from := v_delivery."state";
  if not (
    (v_from = 'ready' and v_to in ('queued', 'rejected'))
    or (v_from = 'queued' and v_to in ('pending', 'delivered', 'rejected'))
    or (v_from = 'pending' and v_to in ('delivered', 'rejected'))
    or (v_from = 'delivered' and v_to in ('approved', 'rejected'))
    or (v_from = 'received' and v_to in ('approved', 'rejected'))
    or (v_from = 'unmatched' and v_to in ('received', 'unmatched'))
  ) then
    raise exception 'the delivery can''t move from its state to that one; see the e-invoicing delivery states' using errcode = '55000', hint = 'E_INVOICE_DELIVERY_STATE';
  end if;
  if v_message is not null and v_delivery."message_id" is not null and v_message <> v_delivery."message_id" then
    raise exception 'the delivery already has another message id' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_message := coalesce(v_delivery."message_id", v_message);
  if v_message is null and v_to <> 'rejected' then
    raise exception 'a ready delivery is queued with the message id the channel gave it' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  v_target := coalesce(set_e_invoice_delivery_state.invoice, v_delivery."invoice_id");
  if v_to = 'received' and v_target is null then
    raise exception 'a received delivery names the invoice it became' using errcode = '22023', hint = 'E_INVOICE_DELIVERY_INVALID';
  end if;
  if v_target is not null then
    select * into v_row from "better_supabase"."invoices" x
    where x."id" = v_target and x."tenant_id" = v_delivery."tenant_id";
    if v_row."id" is null then
      raise exception 'no such invoice in this organization' using errcode = 'P0002', hint = 'INVOICE_NOT_FOUND';
    end if;
  end if;
  update "better_supabase"."e_invoice_deliveries" x set
    "state" = v_to,
    "reason" = nullif(trim(set_e_invoice_delivery_state.reason), ''),
    "invoice_id" = v_target,
    "message_id" = v_message,
    "retention_required" = x."retention_required" or v_message is not null,
    "updated_at" = now()
  where x."id" = v_delivery."id"
  returning * into v_delivery;
  if v_row."id" is not null then
    if v_to = 'queued' then
      perform "better_supabase".emit_event('invoice.e_invoice_sent', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_sent',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_sent',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'delivered' then
      perform "better_supabase".emit_event('invoice.e_invoice_delivered', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_delivered',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_delivered',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'rejected' then
      perform "better_supabase".emit_event('invoice.e_invoice_rejected', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_rejected',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_rejected',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'approved' then
      perform "better_supabase".emit_event('invoice.e_invoice_approved', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_approved',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_approved',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    elsif v_to = 'received' then
      perform "better_supabase".emit_event('invoice.e_invoice_received', jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason"), 'invoices/' || v_row."id"::text, (v_row."tenant_id"::text)::text, null, 'better-supabase/invoices');
  perform better_supabase.audit_event(
    event_type => 'invoice.e_invoice_received',
    category => 'billing',
    target_type => 'invoice',
    record_id => v_row."id"::text,
    target_label => v_row."identifier",
    summary => 'invoice e_invoice_received',
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'invoiceId', v_row."id", 'subjectType', 'invoice', 'subjectId', v_row."id"::text, 'identifier', v_row."identifier", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'status', v_delivery."state", 'reason', v_delivery."reason")
  );
    end if;
  end if;
  return jsonb_build_object('id', v_delivery."id", 'organizationId', v_delivery."tenant_id", 'invoiceId', v_delivery."invoice_id", 'direction', v_delivery."direction", 'format', v_delivery."format", 'channel', v_delivery."channel", 'messageId', v_delivery."message_id", 'state', v_delivery."state", 'reason', v_delivery."reason", 'responseCode', v_delivery."response_code", 'documentHash', v_delivery."document_hash", 'retentionRequired', v_delivery."retention_required", 'createdAt', v_delivery."created_at", 'updatedAt', v_delivery."updated_at");
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.set_post_state (
  post_id uuid,
  attrs   jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."posts";
  v_old "better_supabase"."posts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."posts" x where x."id" = set_post_state.post_id for update;
  if not found then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.read'), false) and (v_row."moderation_status" = 'visible' or coalesce(v_row."author_id" = (select auth.uid()), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)))) then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)) then
    raise exception 'not allowed to moderate posts' using errcode = '42501', hint = 'POST_FORBIDDEN';
  end if;
  if jsonb_typeof(set_post_state.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  v_old := v_row;
  update "better_supabase"."posts" x set
    "status" = coalesce(set_post_state.attrs ->> 'status', x."status"),
    "pinned_at" = case when set_post_state.attrs ? 'pinned' then case when (set_post_state.attrs ->> 'pinned')::boolean then coalesce(x."pinned_at", now()) end else x."pinned_at" end,
    "locked_at" = case when set_post_state.attrs ? 'locked' then case when (set_post_state.attrs ->> 'locked')::boolean then coalesce(x."locked_at", now()) end else x."locked_at" end,
    "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  if v_row."status" is distinct from v_old."status" then
    perform "better_supabase".emit_event('post.status_changed', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id"), 'posts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/posts');
  perform better_supabase.audit_event(
    event_type => 'post.status_changed',
    category => 'data',
    target_type => 'post',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'changed a post''s status',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id")
  );
  elsif v_row."pinned_at" is distinct from v_old."pinned_at" or v_row."locked_at" is distinct from v_old."locked_at" then
    perform "better_supabase".emit_event('post.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id"), 'posts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/posts');
  perform better_supabase.audit_event(
    event_type => 'post.updated',
    category => 'data',
    target_type => 'post',
    record_id => v_row."id"::text,
    target_label => v_row."title",
    summary => 'pinned or locked a post',
    tenant => (v_row."tenant_id")::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id")
  );
  end if;
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'mine', coalesce(v_row."author_id" = (select auth.uid()), false), 'title', v_row."title", 'body', v_row."body", 'status', v_row."status", 'moderation', v_row."moderation_status", 'pinnedAt', v_row."pinned_at", 'lockedAt', v_row."locked_at", 'archivedAt', v_row."archived_at", 'mergedIntoId', v_row."merged_into_id", 'replyCount', v_row."reply_count", 'lastActivityAt', v_row."last_activity_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('votes', "better_supabase"."vote_tally"(v_row."tenant_id", 'post', v_row."id"::text));
exception when check_violation then
  raise exception 'unknown post status' using errcode = '22023', hint = 'POST_INVALID';
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.update_content_entry (
  entry_id uuid,
  attrs    jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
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
  perform "better_supabase".emit_event('content_entry.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'status', v_row."status", 'translationGroupId', v_row."translation_group_id"), 'content-entries/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/content');
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'type', v_row."type", 'locale', v_row."locale", 'slug', v_row."slug", 'title', v_row."title", 'summary', v_row."summary", 'body', v_row."body", 'status', v_row."status", 'publishAt', v_row."publish_at", 'publishedAt', v_row."published_at", 'authorId', v_row."author_id", 'translationGroupId', v_row."translation_group_id", 'coverAttachmentId', v_row."cover_attachment_id", 'approvalId', v_row."approval_id", 'approvalStatus', (select r."status" from "better_supabase"."approval_requests" r where r."id" = v_row."approval_id"), 'createdBy', v_row."created_by", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end);
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.update_post (
  post_id uuid,
  attrs   jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
#variable_conflict use_variable
declare
  v_row "better_supabase"."posts";
  v_moderator boolean;
  v_title text;
  v_body text;
  v_ai_origin jsonb;
  v_ai_model text;
  v_ai_generated_at timestamptz;
  v_ai_reviewed_by uuid;
  v_ai_reviewed_at timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."posts" x where x."id" = update_post.post_id for update;
  if not found then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.read'), false) and (v_row."moderation_status" = 'visible' or coalesce(v_row."author_id" = (select auth.uid()), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false)))) then
    raise exception 'no such post' using errcode = 'P0002', hint = 'POST_NOT_FOUND';
  end if;
  v_moderator := (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'posts.moderate'), false));
  if not v_moderator and (v_row."author_id" is distinct from auth.uid() or v_row."locked_at" is not null) then
    raise exception 'not allowed to change this post' using errcode = '42501', hint = 'POST_FORBIDDEN';
  end if;
  if jsonb_typeof(update_post.attrs) is distinct from 'object' then
    raise exception 'attrs must be an object' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  if v_row."archived_at" is not null then
    raise exception 'the post is archived; restore it first' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  v_title := case when update_post.attrs ? 'title' then trim(update_post.attrs ->> 'title') else v_row."title" end;
  v_body := case when update_post.attrs ? 'body' then coalesce(update_post.attrs ->> 'body', '') else v_row."body" end;
  if coalesce(length(v_title), 0) not between 1 and 300 then
    raise exception 'a post needs a title of 1 to 300 characters' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  if length(v_body) > 20000 then
    raise exception 'a post''s body is at most 20000 characters' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  v_ai_origin := update_post.attrs -> 'aiOrigin';
  if v_ai_origin is null or jsonb_typeof(v_ai_origin) = 'object' then
    v_ai_model := coalesce(nullif(trim(v_ai_origin ->> 'model'), ''), v_row."ai_model");
    v_ai_generated_at := coalesce(nullif(v_ai_origin ->> 'generatedAt', '')::timestamptz, v_row."ai_generated_at");
    -- A review holds for the text it read: new text or a new model drops it.
    if (v_ai_origin ->> 'reviewed') is null and not (v_title is distinct from v_row."title" or v_body is distinct from v_row."body")
      and v_ai_model is not distinct from v_row."ai_model"
      and v_ai_generated_at is not distinct from v_row."ai_generated_at" then
      v_ai_reviewed_by := v_row."ai_reviewed_by";
      v_ai_reviewed_at := v_row."ai_reviewed_at";
    elsif (v_ai_origin ->> 'reviewed')::boolean then
      if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or auth.uid() is null then
        raise exception 'only a signed-in person records a review of generated text' using errcode = '22023', hint = 'POST_INVALID';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
      v_ai_reviewed_by := auth.uid();
      v_ai_reviewed_at := now();
    end if;
    if v_ai_origin is not null and (v_ai_model is null or v_ai_generated_at is null or length(v_ai_model) > 200) then
      raise exception 'aiOrigin needs a model of 1 to 200 characters and a generatedAt' using errcode = '22023', hint = 'POST_INVALID';
    end if;
  elsif jsonb_typeof(v_ai_origin) <> 'null' then
    raise exception 'aiOrigin is an object or null' using errcode = '22023', hint = 'POST_INVALID';
  end if;
  update "better_supabase"."posts" x set "title" = v_title, "body" = v_body, "ai_model" = v_ai_model, "ai_generated_at" = v_ai_generated_at, "ai_reviewed_by" = v_ai_reviewed_by, "ai_reviewed_at" = v_ai_reviewed_at, "updated_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase".emit_event('post.updated', jsonb_build_object('organizationId', v_row."tenant_id", 'id', v_row."id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'status', v_row."status", 'moderation', v_row."moderation_status", 'mergedIntoId', v_row."merged_into_id"), 'posts/' || v_row."id"::text, (v_row."tenant_id")::text, null, 'better-supabase/posts');
  return jsonb_build_object('id', v_row."id", 'organizationId', v_row."tenant_id", 'boardId', v_row."board_id", 'authorId', v_row."author_id", 'mine', coalesce(v_row."author_id" = (select auth.uid()), false), 'title', v_row."title", 'body', v_row."body", 'status', v_row."status", 'moderation', v_row."moderation_status", 'pinnedAt', v_row."pinned_at", 'lockedAt', v_row."locked_at", 'archivedAt', v_row."archived_at", 'mergedIntoId', v_row."merged_into_id", 'replyCount', v_row."reply_count", 'lastActivityAt', v_row."last_activity_at", 'createdAt', v_row."created_at", 'updatedAt', v_row."updated_at", 'aiOrigin', case when v_row."ai_model" is not null then jsonb_strip_nulls(jsonb_build_object('model', v_row."ai_model", 'generatedAt', v_row."ai_generated_at", 'reviewedBy', v_row."ai_reviewed_by", 'reviewedAt', v_row."ai_reviewed_at")) end) || jsonb_build_object('votes', "better_supabase"."vote_tally"(v_row."tenant_id", 'post', v_row."id"::text));
end;
$function$;

CREATE OR REPLACE FUNCTION better_supabase.upsert_eval_monitor (
  name            text,
  sample_bps      integer,
  scorers         jsonb,
  tenant          uuid    DEFAULT NULL::uuid,
  agent           text    DEFAULT NULL::text,
  alert_below_bps integer DEFAULT NULL::integer,
  window_size     integer DEFAULT 100,
  enabled         boolean DEFAULT true,
  calibration     jsonb   DEFAULT NULL::jsonb
)
  RETURNS jsonb
  LANGUAGE plpgsql
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  v_row "better_supabase"."eval_monitors"%rowtype;
begin
  if jsonb_typeof(upsert_eval_monitor.scorers) is distinct from 'array' or jsonb_array_length(upsert_eval_monitor.scorers) = 0 then
    raise exception 'scorers must be a JSON array with a scorer' using errcode = '22023', hint = 'AI_EVAL_INVALID';
  end if;
  if exists (
    select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
    where e.value ->> 'kind' = 'llm_judge' and coalesce(e.value ->> 'judgeModel', '') = ''
  ) then
    raise exception 'An llm_judge scorer needs a judgeModel' using errcode = '22023', hint = 'AI_EVAL_JUDGE_INVALID';
  end if;
  if upsert_eval_monitor.calibration is not null then
    if jsonb_typeof(upsert_eval_monitor.calibration) <> 'object' or jsonb_typeof(upsert_eval_monitor.calibration -> 'minAgreementBps') is distinct from 'number' then
      raise exception 'calibration needs a minAgreementBps' using errcode = '22023', hint = 'AI_EVAL_INVALID';
    end if;
    if exists (
      select 1 from jsonb_array_elements(upsert_eval_monitor.scorers) e
      where e.value ->> 'kind' = 'llm_judge' and not exists (
        select 1 from (
          select k."agreement_bps" as agreement, k."items" as labelled
          from "better_supabase"."eval_calibrations" k
          where k."scorer_hash" = encode(extensions.digest(e.value::text, 'sha256'), 'hex')
            and (k."tenant_id" is null or k."tenant_id" = upsert_eval_monitor.tenant)
          order by k."created_at" desc limit 1
        ) latest
        where latest.agreement >= (upsert_eval_monitor.calibration ->> 'minAgreementBps')::numeric
          and latest.labelled >= coalesce((upsert_eval_monitor.calibration ->> 'minItems')::numeric, 20)
      )
    ) then
      raise exception 'An llm_judge scorer has no calibration that meets the requirement' using errcode = '22023', hint = 'AI_EVAL_JUDGE_UNCALIBRATED';
    end if;
  end if;
  insert into "better_supabase"."eval_monitors" ("tenant_id", "name", "agent_id", "sample_bps", "scorers", "alert_below_bps", "window_size", "enabled")
  values (upsert_eval_monitor.tenant, upsert_eval_monitor.name, upsert_eval_monitor.agent, upsert_eval_monitor.sample_bps, upsert_eval_monitor.scorers, upsert_eval_monitor.alert_below_bps, coalesce(upsert_eval_monitor.window_size, 100), coalesce(upsert_eval_monitor.enabled, true))
  on conflict ((coalesce("tenant_id"::text, '')), "name") do update set
    "agent_id" = excluded."agent_id", "sample_bps" = excluded."sample_bps", "scorers" = excluded."scorers",
    "alert_below_bps" = excluded."alert_below_bps", "window_size" = excluded."window_size", "enabled" = excluded."enabled"
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'name', v_row."name", 'agent_id', v_row."agent_id", 'sample_bps', v_row."sample_bps", 'scorers', v_row."scorers", 'alert_below_bps', v_row."alert_below_bps", 'window_size', v_row."window_size", 'enabled', v_row."enabled", 'notified_status', v_row."notified_status", 'created_at', v_row."created_at");
end;
$function$;

CREATE OR REPLACE FUNCTION public.search_notes (
  query     extensions.vector,
  k         integer           DEFAULT 10,
  ef_search integer           DEFAULT NULL::integer
)
  RETURNS SETOF public.notes
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  perform set_config('hnsw.iterative_scan', 'strict_order', true);
  if ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(ef_search, 1), 1000)::text, true);
  end if;
  return query select t.* from "public"."notes" t
  where t."embedding" is not null
  order by t."embedding" operator(extensions.<=>) query
  limit least(greatest(k, 1), 1000);
  if ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
end;
$function$;

REVOKE ALL ON FUNCTION "public"."search_notes"(extensions.vector, integer, integer) FROM PUBLIC, "anon";

CREATE OR REPLACE FUNCTION public.search_notes_scores (
  query     extensions.vector,
  k         integer           DEFAULT 10,
  ef_search integer           DEFAULT NULL::integer
)
  RETURNS TABLE (
    id    jsonb,
    score double precision,
    rank  bigint
  )
  LANGUAGE plpgsql
  STABLE
  SET search_path TO ''
  AS $function$
#variable_conflict use_column
declare
  previous_scan text := current_setting('hnsw.iterative_scan', true);
  v_ef_search text := current_setting('hnsw.ef_search', true);
begin
  perform set_config('hnsw.iterative_scan', 'strict_order', true);
  if ef_search is not null then
    perform set_config('hnsw.ef_search', least(greatest(ef_search, 1), 1000)::text, true);
  end if;
  return query select to_jsonb(r.id), case when coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then r.score else 1.0::double precision / r.ord end, r.ord from (
  with vector_hits as materialized (
    select t."id" as id, t."embedding" operator(extensions.<=>) query as distance
    from "public"."notes" t
    where t."embedding" is not null
    order by t."embedding" operator(extensions.<=>) query
    limit least(greatest(k, 1), 1000)
  ),
  vector_ranked as (
    select h.id, h.distance, row_number() over (order by h.distance) as rank from vector_hits h
  ),
  fused as (
    select v.id, 1 - v.distance as score from vector_ranked v
  )
  select f.id, f.score::double precision as score, row_number() over (order by f.score::double precision desc) as ord from fused f
  order by ord
  limit least(greatest(k, 1), 1000)
  ) r
  order by r.ord;
  if ef_search is not null then
    perform set_config('hnsw.ef_search', coalesce(nullif(v_ef_search, ''), '40'), true);
  end if;
  perform set_config('hnsw.iterative_scan', coalesce(previous_scan, 'off'), true);
end;
$function$;

REVOKE ALL ON FUNCTION "public"."search_notes_scores"(extensions.vector, integer, integer) FROM PUBLIC, "anon";

ALTER TABLE "better_supabase"."ai_notice_receipts"
  ADD CONSTRAINT "ai_notice_receipts_chat_id_fkey" FOREIGN KEY (chat_id) REFERENCES better_supabase.ai_chats(id) ON DELETE CASCADE;

ALTER TABLE "better_supabase"."ai_notice_receipts"
  ADD CONSTRAINT "ai_notice_receipts_user_id_fkey" FOREIGN KEY (user_id) REFERENCES auth.users(id) ON DELETE CASCADE;

ALTER TABLE "better_supabase"."content_entries"
  ADD CONSTRAINT "bsb_content_entries_ai_model_check" CHECK (((length(ai_model) >= 1) AND (length(ai_model) <= 200)));

ALTER TABLE "better_supabase"."content_entries"
  ADD CONSTRAINT "bsb_content_entries_ai_origin_check" CHECK ((((ai_model IS NULL) = (ai_generated_at IS NULL)) AND ((ai_reviewed_at IS NULL) OR (ai_model IS
    NOT NULL)) AND ((ai_reviewed_by IS NULL) OR (ai_reviewed_at IS NOT NULL))));

ALTER TABLE "better_supabase"."content_entries"
  ADD CONSTRAINT "content_entries_ai_reviewed_by_fkey" FOREIGN KEY (ai_reviewed_by) REFERENCES auth.users(id) ON DELETE SET NULL;

ALTER TABLE "better_supabase"."e_invoice_deliveries"
  ADD CONSTRAINT "bsb_e_invoice_deliveries_response_code_check"
    CHECK (((response_code IS NULL) OR (response_code = ANY (ARRAY['AB'::text, 'IP'::text, 'UQ'::text, 'CA'::text, 'AP'::text, 'RE'::text, 'PD'::text]))));

ALTER TABLE "better_supabase"."eval_items"
  ADD CONSTRAINT "bsb_eval_items_split_check" CHECK ((split = ANY (ARRAY['main'::text, 'holdout'::text])));

ALTER TABLE "better_supabase"."eval_monitor_scores"
  ADD CONSTRAINT "eval_monitor_scores_monitor_id_fkey" FOREIGN KEY (monitor_id) REFERENCES better_supabase.eval_monitors(id) ON DELETE CASCADE;

ALTER TABLE "better_supabase"."eval_runs"
  ADD CONSTRAINT "bsb_eval_runs_split_check" CHECK ((split = ANY (ARRAY['main'::text, 'holdout'::text])));

ALTER TABLE "better_supabase"."posts"
  ADD CONSTRAINT "bsb_posts_ai_model_check" CHECK (((length(ai_model) >= 1) AND (length(ai_model) <= 200)));

ALTER TABLE "better_supabase"."posts"
  ADD CONSTRAINT "bsb_posts_ai_origin_check" CHECK ((((ai_model IS NULL) = (ai_generated_at IS NULL)) AND ((ai_reviewed_at IS NULL) OR (ai_model IS
    NOT NULL)) AND ((ai_reviewed_by IS NULL) OR (ai_reviewed_at IS NOT NULL))));

ALTER TABLE "better_supabase"."posts"
  ADD CONSTRAINT "posts_ai_reviewed_by_fkey" FOREIGN KEY (ai_reviewed_by) REFERENCES auth.users(id) ON DELETE SET NULL;

CREATE INDEX ai_notice_receipts_user_idx ON better_supabase.ai_notice_receipts USING btree (user_id);

CREATE UNIQUE INDEX bsb_eval_monitors_key ON better_supabase.eval_monitors USING btree (COALESCE((tenant_id)::text, ''::text), name);

CREATE INDEX content_entries_ai_reviewed_by_idx ON better_supabase.content_entries USING btree (ai_reviewed_by)
  WHERE (ai_reviewed_by IS NOT NULL);

CREATE INDEX eval_calibrations_scorer_idx ON better_supabase.eval_calibrations USING btree (tenant_id, scorer_hash, created_at DESC);

CREATE INDEX eval_monitor_scores_recent_idx ON better_supabase.eval_monitor_scores USING btree (monitor_id, created_at DESC);

CREATE INDEX eval_monitors_tenant_idx ON better_supabase.eval_monitors USING btree (tenant_id);

CREATE INDEX posts_ai_reviewed_by_idx ON better_supabase.posts USING btree (ai_reviewed_by)
  WHERE (ai_reviewed_by IS NOT NULL);

CREATE POLICY "bsb_ai_notice_receipts_own_read" ON "better_supabase"."ai_notice_receipts"
  FOR SELECT
  TO "authenticated"
  USING ((user_id = ( SELECT auth.uid() AS uid)));

REVOKE ALL ON FUNCTION "api"."acknowledge_eval_monitor_status"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."acknowledge_eval_monitor_status"(uuid, text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) TO "service_role";

REVOKE ALL ON FUNCTION "api"."data_export_columns"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."data_export_columns"(uuid) TO "service_role";

REVOKE ALL ON FUNCTION "api"."get_eval_calibration"(jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."get_eval_calibration"(jsonb, uuid) TO "service_role";

REVOKE ALL ON FUNCTION "api"."get_eval_monitor"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."get_eval_monitor"(uuid) TO "service_role";

REVOKE ALL ON FUNCTION "api"."get_eval_monitor_health"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."get_eval_monitor_health"(uuid) TO "service_role";

REVOKE ALL ON FUNCTION "api"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."list_ai_notices"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_ai_notices"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."list_eval_monitor_samples"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_eval_monitor_samples"(uuid, integer) TO "service_role";

REVOKE ALL ON FUNCTION "api"."list_eval_monitors"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."list_eval_monitors"(uuid, integer) TO "service_role";

REVOKE ALL ON FUNCTION "api"."probe_knowledge_recall"(uuid, integer, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."probe_knowledge_recall"(uuid, integer, integer, integer) TO "service_role";

REVOKE ALL ON FUNCTION "api"."record_ai_notice"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."record_ai_notice"(uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."record_e_invoice_response"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."record_e_invoice_response"(uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "api"."record_eval_calibration"(jsonb, jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."record_eval_calibration"(jsonb, jsonb, uuid) TO "service_role";

REVOKE ALL ON FUNCTION "api"."record_eval_monitor_score"(uuid, uuid, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."record_eval_monitor_score"(uuid, uuid, jsonb, text) TO "service_role";

REVOKE ALL ON FUNCTION "api"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "api"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."acknowledge_eval_monitor_status"(uuid, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."create_eval_run"(uuid, text, integer, text, jsonb, jsonb, text, jsonb) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."data_export_columns"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."data_export_columns"(uuid) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."get_eval_calibration"(jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."get_eval_calibration"(jsonb, uuid) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."get_eval_monitor"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."get_eval_monitor"(uuid) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."get_eval_monitor_health"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."get_eval_monitor_health"(uuid) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer) FROM PUBLIC;

GRANT EXECUTE
  ON FUNCTION "better_supabase"."knowledge_search"(uuid, extensions.vector, text, jsonb, integer, jsonb, uuid[], boolean, text, integer)
  TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_ai_notices"(uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_ai_notices"(uuid) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_eval_monitor_samples"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_eval_monitor_samples"(uuid, integer) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."list_eval_monitors"(uuid, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."list_eval_monitors"(uuid, integer) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."probe_knowledge_recall"(uuid, integer, integer, integer) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."record_ai_notice"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."record_ai_notice"(uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."record_e_invoice_response"(uuid, text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."record_e_invoice_response"(uuid, text, text) TO "authenticated", "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."record_eval_calibration"(jsonb, jsonb, uuid) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."record_eval_monitor_score"(uuid, uuid, jsonb, text) TO "service_role";

REVOKE ALL ON FUNCTION "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION "better_supabase"."upsert_eval_monitor"(text, integer, jsonb, uuid, text, integer, integer, boolean, jsonb) TO "service_role";

GRANT EXECUTE ON FUNCTION "public"."search_notes"(extensions.vector, integer, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."search_notes"(extensions.vector, integer, integer) FROM "postgres";

GRANT EXECUTE ON FUNCTION "public"."search_notes"(extensions.vector, integer, integer) TO "postgres";

GRANT EXECUTE ON FUNCTION "public"."search_notes"(extensions.vector, integer, integer) TO "service_role";

GRANT EXECUTE ON FUNCTION "public"."search_notes_scores"(extensions.vector, integer, integer) TO "authenticated";

REVOKE ALL ON FUNCTION "public"."search_notes_scores"(extensions.vector, integer, integer) FROM "postgres";

GRANT EXECUTE ON FUNCTION "public"."search_notes_scores"(extensions.vector, integer, integer) TO "postgres";

GRANT EXECUTE ON FUNCTION "public"."search_notes_scores"(extensions.vector, integer, integer) TO "service_role";

GRANT SELECT ON TABLE "better_supabase"."ai_notice_receipts" TO "authenticated";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."ai_notice_receipts" TO "service_role";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."eval_calibrations" TO "service_role";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."eval_monitor_scores" TO "service_role";

GRANT DELETE, INSERT, MAINTAIN, REFERENCES, SELECT, TRIGGER, TRUNCATE, UPDATE ON TABLE "better_supabase"."eval_monitors" TO "service_role";
