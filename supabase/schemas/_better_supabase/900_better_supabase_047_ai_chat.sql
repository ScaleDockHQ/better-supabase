-- better-supabase module: ai-chat
-- @bsb-block ai-chat@12 managed
-- @bsb-hash sha256:bc9022f7314f57cb0b328d2b0c9bc10e811efb8e1985f213afbaa4be5d1971ab
-- Chats, projects, participants and a message tree (or one linear list) in the canonical AI message format or the SDK's own parts, with runs (and the id of a durable engine's run), run steps for progress, a compare-and-set stream claim, harness sessions, tool approvals and policies, pending inputs, cited sources, feedback, receipts of the AI notice a person was shown, hashed share links, a model catalog per plan, moderation events and private Realtime topics per chat and per user.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Projects group chats and carry instructions and a default model.
create table "better_supabase"."ai_projects" (
  "id"            uuid        primary key default gen_random_uuid(),
  "tenant_id"     uuid        not null,
  "owner_id"      uuid        not null references auth.users (id) on delete cascade,
  "name"          text        not null constraint bsb_ai_projects_name_check
    check (length("name") >= 1 and length("name") <= 200),
  "instructions"  text        not null default '' constraint bsb_ai_projects_instructions_check
    check (length("instructions") <= 20000),
  "default_model" text        constraint bsb_ai_projects_default_model_check
    check (length("default_model") <= 200),
  "pinned"        boolean     not null default false,
  "archived_at"   timestamptz,
  "created_at"    timestamptz not null default now(),
  "updated_at"    timestamptz not null default now()
);

create index ai_projects_owner_idx on "better_supabase"."ai_projects" ("owner_id", "tenant_id");

alter table "better_supabase"."ai_projects"
  enable row level security;

revoke all on "better_supabase"."ai_projects" from public, anon, authenticated;

grant all on "better_supabase"."ai_projects" to service_role;

grant select on "better_supabase"."ai_projects" to authenticated;

create policy bsb_ai_projects_owner_read on "better_supabase"."ai_projects"
  for select
  to authenticated
  using ("owner_id" = (select auth.uid()));

-- One row per conversation. current_leaf_id is the message the chat shows;
-- active_stream_id is the reply being written, claimed compare-and-set.
create table "better_supabase"."ai_chats" (
  "id"                 uuid        primary key default gen_random_uuid(),
  "tenant_id"          uuid        not null,
  "owner_id"           uuid        not null references auth.users (id) on delete cascade,
  "project_id"         uuid        references "better_supabase"."ai_projects" ("id") on delete
    set null,
  "agent_id"           text        constraint bsb_ai_chats_agent_id_check
    check (length("agent_id") <= 200),
  "title"              text        not null default '' constraint bsb_ai_chats_title_check
    check (length("title") <= 300),
  "model"              text        constraint bsb_ai_chats_model_check
    check (length("model") <= 200),
  "visibility"         text        not null default 'private'
    constraint bsb_ai_chats_visibility_check
    check ("visibility" in ('private', 'organization', 'shared')),
  "mode"               text        constraint bsb_ai_chats_mode_check check (length("mode") <= 100),
  "subject_type"       text        constraint bsb_ai_chats_subject_type_check
    check (length("subject_type") <= 100),
  "subject_id"         text        constraint bsb_ai_chats_subject_id_check
    check (length("subject_id") <= 200),
  "pinned"             boolean     not null default false,
  "archived_at"        timestamptz,
  "is_temporary"       boolean     not null default false,
  "expires_at"         timestamptz,
  "current_leaf_id"    text,
  "active_stream_id"   text,
  "active_run_id"      uuid,
  "last_message_at"    timestamptz not null default clock_timestamp(),
  "summary"            text        constraint bsb_ai_chats_summary_check
    check (length("summary") <= 100000),
  "summary_through_id" text,
  "created_at"         timestamptz not null default now(),
  "updated_at"         timestamptz not null default now(),
  "search_tsv"         tsvector    generated always as (to_tsvector('simple'::regconfig, "title"))
    stored,
  constraint bsb_ai_chats_check check (not "is_temporary" or "expires_at" is not null),
  constraint bsb_ai_chats_subject_check check (("subject_type" is null) = ("subject_id" is null))
);

create index ai_chats_owner_idx
  on "better_supabase"."ai_chats" ("owner_id", "last_message_at" desc, "id" desc);

create index ai_chats_tenant_idx on "better_supabase"."ai_chats" ("tenant_id");

create index ai_chats_project_idx on "better_supabase"."ai_chats" ("project_id");

create index ai_chats_expires_idx on "better_supabase"."ai_chats" ("expires_at")
  where "is_temporary";

create index ai_chats_search_idx on "better_supabase"."ai_chats" using gin ("search_tsv");

create index ai_chats_subject_idx
  on "better_supabase"."ai_chats" ("tenant_id", "subject_type", "subject_id")
  where "subject_type" is not null;

alter table "better_supabase"."ai_chats"
  enable row level security;

revoke all on "better_supabase"."ai_chats" from public, anon, authenticated;

grant all on "better_supabase"."ai_chats" to service_role;

grant select on "better_supabase"."ai_chats" to authenticated;

-- People besides the owner who may read a shared chat (viewer) or also write
-- to it (editor): a user, every member of a team, a customer with guest
-- access, or an external email that reads only through the live link. Each
-- user sees only their own rows.
create table "better_supabase"."ai_chat_participants" (
  "id"          uuid        primary key default gen_random_uuid(),
  "chat_id"     uuid        not null references "better_supabase"."ai_chats" ("id")
    on delete cascade,
  "user_id"     uuid        references auth.users (id) on delete cascade,
  "kind"        text        not null default 'user' constraint bsb_ai_chat_participants_kind_check
    check ("kind" in ('user', 'team', 'customer', 'external', 'contact')),
  "team_id"     uuid,
  "contact_id"  uuid,
  "customer_id" uuid        references auth.users (id) on delete cascade,
  "email"       text        constraint bsb_ai_chat_participants_email_check
    check (length("email") <= 320),
  "role"        text        not null default 'viewer' constraint bsb_ai_chat_participants_role_check
    check ("role" in ('viewer', 'editor')),
  "added_by"    uuid        references auth.users (id) on delete set null,
  "created_at"  timestamptz not null default now(),
  constraint bsb_ai_chat_participants_check check (
    ("kind" = 'user' and "user_id" is not null)
    or ("kind" = 'team' and "team_id" is not null)
    or ("kind" = 'customer' and "customer_id" is not null)
    or ("kind" = 'external' and "email" is not null)
    or ("kind" = 'contact' and "contact_id" is not null)
  )
);

create unique index ai_chat_participants_user_key
  on "better_supabase"."ai_chat_participants" ("chat_id", "user_id")
  where "kind" = 'user';

create unique index ai_chat_participants_team_key
  on "better_supabase"."ai_chat_participants" ("chat_id", "team_id")
  where "kind" = 'team';

create unique index ai_chat_participants_customer_key
  on "better_supabase"."ai_chat_participants" ("chat_id", "customer_id")
  where "kind" = 'customer';

create unique index ai_chat_participants_email_key
  on "better_supabase"."ai_chat_participants" ("chat_id", lower("email"))
  where "kind" = 'external';

create unique index ai_chat_participants_contact_key
  on "better_supabase"."ai_chat_participants" ("chat_id", "contact_id")
  where "kind" = 'contact';

create index ai_chat_participants_chat_idx on "better_supabase"."ai_chat_participants" ("chat_id");

create index ai_chat_participants_user_idx on "better_supabase"."ai_chat_participants" ("user_id");

create index ai_chat_participants_customer_user_idx
  on "better_supabase"."ai_chat_participants" ("customer_id");

create index ai_chat_participants_added_by_idx
  on "better_supabase"."ai_chat_participants" ("added_by");

alter table "better_supabase"."ai_chat_participants"
  enable row level security;

revoke all on "better_supabase"."ai_chat_participants" from public, anon, authenticated;

grant all on "better_supabase"."ai_chat_participants" to service_role;

grant select on "better_supabase"."ai_chat_participants" to authenticated;

create policy bsb_ai_chat_participants_own_read on "better_supabase"."ai_chat_participants"
  for select
  to authenticated
  using ("user_id" = (select auth.uid()));

create policy bsb_ai_chats_read on "better_supabase"."ai_chats"
  for select
  to authenticated
  using ("owner_id" = (select auth.uid())
    or
      ("visibility" = 'organization' and "tenant_id" = any(array(select
      better_supabase.tenant_ids_with('ai_chat.read'))))
    or
      ("better_supabase"."ai_chats"."visibility" <> 'private' and exists (select 1 from
      "better_supabase"."ai_chat_participants" pa
      where pa."chat_id" = "better_supabase"."ai_chats"."id" and
      (((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text =
      'team' and exists (select 1 from "better_supabase"."team_members" tm
      where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) or
      (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and
      (("better_supabase"."ai_chats"."tenant_id")::text, ('ai-chat')::text,
      ("better_supabase"."ai_chats"."id"::text)::text) in
      (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read')
      g))))));

-- The message tree: (chat_id, id) is the key, parent_id the previous turn.
-- Editing a prompt or regenerating a reply adds a sibling, never an update.
-- parts holds the canonical AI message parts; native the SDK's own shape.
-- native is json, not jsonb: it keeps the key order of what the model wrote,
-- so the next turn sends the same bytes and reads the prompt cache.
create table "better_supabase"."ai_messages" (
  "chat_id"    uuid        not null references "better_supabase"."ai_chats" ("id")
    on delete cascade,
  "id"         text        not null constraint bsb_ai_messages_id_check
    check (length("id") >= 1 and length("id") <= 200),
  "parent_id"  text,
  "owner_id"   uuid        not null,
  "author_id"  uuid        references auth.users (id) on delete set null,
  "role"       text        not null constraint bsb_ai_messages_role_check
    check ("role" in ('system', 'user', 'assistant', 'tool')),
  "parts"      jsonb       not null default '[]' constraint bsb_ai_messages_parts_check check (
    jsonb_typeof("parts") = 'array'
    and
      not
      jsonb_path_exists("parts",
      '$[*] ? (!(@.type == "text" || @.type == "reasoning" || @.type == "file" || @.type == "tool-call" || @.type == "tool-result" || @.type == "tool-approval" || @.type == "source" || @.type == "data" || @.type == "step"))')
  ),
  "format"     text        not null default 'canonical' constraint bsb_ai_messages_format_check
    check (length("format") >= 1 and length("format") <= 50),
  "native"     json,
  "metadata"   jsonb       not null default '{}' constraint bsb_ai_messages_metadata_check
    check (jsonb_typeof("metadata") = 'object'),
  "model"      text,
  "status"     text        not null default 'complete' constraint bsb_ai_messages_status_check
    check ("status" in ('complete', 'aborted', 'error')),
  "seq"        bigint      generated always as identity,
  "created_at" timestamptz not null default now(),
  "search_tsv" tsvector    generated always as
    (to_tsvector('simple'::regconfig, jsonb_path_query_array("parts",
    '$[*] ? (@.type == "text").text'))) stored,
  primary key ("chat_id", "id"),
  foreign key ("chat_id", "parent_id") references "better_supabase"."ai_messages" ("chat_id", "id")
    on delete cascade
);

create index ai_messages_parent_idx on "better_supabase"."ai_messages" ("chat_id", "parent_id");

create index ai_messages_owner_idx on "better_supabase"."ai_messages" ("owner_id");

create index ai_messages_search_idx on "better_supabase"."ai_messages" using gin ("search_tsv");

create index ai_messages_author_idx on "better_supabase"."ai_messages" ("author_id");

alter table "better_supabase"."ai_messages"
  enable row level security;

revoke all on "better_supabase"."ai_messages" from public, anon, authenticated;

grant all on "better_supabase"."ai_messages" to service_role;

grant select on "better_supabase"."ai_messages" to authenticated;

create policy bsb_ai_messages_read on "better_supabase"."ai_messages"
  for select
  to authenticated
  using ("chat_id" in (select x."id" from "better_supabase"."ai_chats" x));

-- One generation: the stream it wrote, its usage and cost. A run outlives its
-- chat (chat_id turns null), so deleting a chat keeps the cost evidence; the
-- tenant (copied from the chat on insert) and owner stay. The token columns follow the OpenTelemetry
-- gen_ai.usage attributes: input includes cached tokens, output includes
-- reasoning tokens.
create table "better_supabase"."ai_runs" (
  "id"                     uuid        primary key default gen_random_uuid(),
  "tenant_id"              uuid,
  "chat_id"                uuid        references "better_supabase"."ai_chats" ("id") on delete
    set null,
  "owner_id"               uuid        not null,
  "assistant_message_id"   text,
  "stream_id"              text,
  "engine"                 text        not null default 'ai-sdk' constraint bsb_ai_runs_engine_check
    check (length("engine") >= 1 and length("engine") <= 50),
  "external_run_id"        text        constraint bsb_ai_runs_external_run_id_check
    check (length("external_run_id") <= 200),
  "model"                  text,
  "status"                 text        not null default 'running'
    constraint bsb_ai_runs_status_check
    check
    ("status" in ('queued', 'running', 'cancel_requested', 'completed', 'failed', 'cancelled')),
  "provider_generation_id" text,
  "usage"                  jsonb       not null default '{}' constraint bsb_ai_runs_usage_check
    check (jsonb_typeof("usage") = 'object'),
  "provider"               text,
  "response_model"         text,
  "finish_reason"          text,
  "input_tokens"           bigint      constraint bsb_ai_runs_input_tokens_check
    check ("input_tokens" >= 0),
  "output_tokens"          bigint      constraint bsb_ai_runs_output_tokens_check
    check ("output_tokens" >= 0),
  "cache_read_tokens"      bigint      constraint bsb_ai_runs_cache_read_tokens_check
    check ("cache_read_tokens" >= 0),
  "cache_write_tokens"     bigint      constraint bsb_ai_runs_cache_write_tokens_check
    check ("cache_write_tokens" >= 0),
  "reasoning_tokens"       bigint      constraint bsb_ai_runs_reasoning_tokens_check
    check ("reasoning_tokens" >= 0),
  "cost_micro_usd"         bigint      constraint bsb_ai_runs_cost_micro_usd_check
    check ("cost_micro_usd" >= 0),
  "error"                  text,
  "parent_run_id"          uuid        references "better_supabase"."ai_runs" ("id") on delete
    set null,
  "actor_kind"             text        constraint bsb_ai_runs_actor_kind_check
    check ("actor_kind" in ('user', 'agent', 'service', 'workflow', 'schedule')),
  "actor_id"               text        constraint bsb_ai_runs_actor_id_check
    check (length("actor_id") <= 200),
  "agent_id"               text        constraint bsb_ai_runs_agent_id_check
    check (length("agent_id") <= 200),
  "started_at"             timestamptz not null default now(),
  "ended_at"               timestamptz
);

create index ai_runs_chat_idx on "better_supabase"."ai_runs" ("chat_id", "started_at" desc);

create index ai_runs_owner_idx on "better_supabase"."ai_runs" ("owner_id");

create index ai_runs_tenant_idx on "better_supabase"."ai_runs" ("tenant_id", "started_at" desc);

create index ai_runs_generation_idx on "better_supabase"."ai_runs" ("provider_generation_id")
  where "provider_generation_id" is not null;

create index ai_runs_external_idx on "better_supabase"."ai_runs" ("engine", "external_run_id")
  where "external_run_id" is not null;

create index ai_runs_parent_idx on "better_supabase"."ai_runs" ("parent_run_id")
  where "parent_run_id" is not null;

create index ai_runs_agent_idx on "better_supabase"."ai_runs" ("agent_id", "started_at" desc)
  where "agent_id" is not null;

alter table "better_supabase"."ai_runs"
  enable row level security;

revoke all on "better_supabase"."ai_runs" from public, anon, authenticated;

grant all on "better_supabase"."ai_runs" to service_role;

grant select on "better_supabase"."ai_runs" to authenticated;

create policy bsb_ai_runs_owner_read on "better_supabase"."ai_runs"
  for select
  to authenticated
  using ("owner_id" = (select auth.uid()));

-- A run keeps the tenant of its chat, so it stays attributable (and the
-- tenant purge reaches it) after the chat is deleted. Only the service role and
-- the block's own functions write the table, so the trigger runs as the caller.
create or replace function "better_supabase"."fill_ai_run_tenant"()
  returns trigger
  language plpgsql
  security invoker
  set search_path = ''
  as $$
begin
  if new."tenant_id" is null and new."chat_id" is not null then
    select x."tenant_id" into new."tenant_id" from "better_supabase"."ai_chats" x where x."id" = new."chat_id";
  end if;
  return new;
end;
$$;

revoke execute on function "better_supabase"."fill_ai_run_tenant"() from public, anon, authenticated;

create trigger "bsb_ai_runs_tenant"
  before insert on "better_supabase"."ai_runs"
  for each row
  execute function "better_supabase"."fill_ai_run_tenant"();

-- Tool calls that wait for a person: requested by the server, decided once.
-- An approval outlives its chat (chat_id turns null) as evidence of who
-- decided what; the tenant is copied from the chat on insert.
create table "better_supabase"."ai_tool_approvals" (
  "approval_id"  text        primary key constraint bsb_ai_tool_approvals_approval_id_check
    check (length("approval_id") >= 1 and length("approval_id") <= 200),
  "tenant_id"    uuid,
  "chat_id"      uuid        references "better_supabase"."ai_chats" ("id") on delete set null,
  "owner_id"     uuid        not null,
  "run_id"       uuid        references "better_supabase"."ai_runs" ("id") on delete set null,
  "message_id"   text,
  "tool"         text        not null constraint bsb_ai_tool_approvals_tool_check
    check (length("tool") >= 1 and length("tool") <= 200),
  "tool_call_id" text        not null,
  "input"        jsonb,
  "decision"     text        constraint bsb_ai_tool_approvals_decision_check
    check ("decision" in ('approved', 'denied')),
  "reason"       text        constraint bsb_ai_tool_approvals_reason_check
    check (length("reason") <= 2000),
  "signature"    text,
  "decided_by"   uuid,
  "request_id"   uuid,
  "consumed_at"  timestamptz,
  "decided_at"   timestamptz,
  "created_at"   timestamptz not null default now()
);

create index ai_tool_approvals_chat_idx on "better_supabase"."ai_tool_approvals" ("chat_id");

create index ai_tool_approvals_run_idx on "better_supabase"."ai_tool_approvals" ("run_id");

create index ai_tool_approvals_owner_idx on "better_supabase"."ai_tool_approvals" ("owner_id");

create index ai_tool_approvals_request_idx on "better_supabase"."ai_tool_approvals" ("request_id")
  where "request_id" is not null;

create index ai_tool_approvals_tenant_idx
  on "better_supabase"."ai_tool_approvals" ("tenant_id", "created_at" desc);

alter table "better_supabase"."ai_tool_approvals"
  enable row level security;

revoke all on "better_supabase"."ai_tool_approvals" from public, anon, authenticated;

grant all on "better_supabase"."ai_tool_approvals" to service_role;

grant select on "better_supabase"."ai_tool_approvals" to authenticated;

create policy bsb_ai_tool_approvals_owner_read on "better_supabase"."ai_tool_approvals"
  for select
  to authenticated
  using ("owner_id" = (select auth.uid()));

-- An approval keeps the tenant of its chat, so it stays attributable (and the
-- tenant purge reaches it) after the chat is deleted. Only the service role and
-- the block's own functions write the table, so the trigger runs as the caller.
create or replace function "better_supabase"."fill_ai_tool_approval_tenant"()
  returns trigger
  language plpgsql
  security invoker
  set search_path = ''
  as $$
begin
  if new."tenant_id" is null and new."chat_id" is not null then
    select x."tenant_id" into new."tenant_id" from "better_supabase"."ai_chats" x where x."id" = new."chat_id";
  end if;
  return new;
end;
$$;

revoke execute
  on function "better_supabase"."fill_ai_tool_approval_tenant"()
  from public, anon, authenticated;

create trigger "bsb_ai_tool_approvals_tenant"
  before insert on "better_supabase"."ai_tool_approvals"
  for each row
  execute function "better_supabase"."fill_ai_tool_approval_tenant"();

-- Per tenant: whether a tool runs (auto), waits for approval (ask) or never
-- runs (deny).
create table "better_supabase"."ai_tool_policies" (
  "tenant_id"  uuid        not null,
  "tool"       text        not null constraint bsb_ai_tool_policies_tool_check
    check (length("tool") >= 1 and length("tool") <= 200),
  "policy"     text        not null constraint bsb_ai_tool_policies_policy_check
    check ("policy" in ('auto', 'ask', 'deny')),
  "updated_at" timestamptz not null default now(),
  primary key ("tenant_id", "tool")
);

alter table "better_supabase"."ai_tool_policies"
  enable row level security;

revoke all on "better_supabase"."ai_tool_policies" from public, anon, authenticated;

grant all on "better_supabase"."ai_tool_policies" to service_role;

-- A question the model asked the user mid-run (a form or a choice).
create table "better_supabase"."ai_pending_inputs" (
  "id"           uuid        primary key default gen_random_uuid(),
  "chat_id"      uuid        not null references "better_supabase"."ai_chats" ("id")
    on delete cascade,
  "owner_id"     uuid        not null,
  "run_id"       uuid        references "better_supabase"."ai_runs" ("id") on delete set null,
  "tool_call_id" text,
  "question"     text        not null constraint bsb_ai_pending_inputs_question_check
    check (length("question") >= 1 and length("question") <= 2000),
  "schema"       jsonb,
  "answer"       jsonb,
  "answered_at"  timestamptz,
  "created_at"   timestamptz not null default now()
);

create index ai_pending_inputs_chat_idx on "better_supabase"."ai_pending_inputs" ("chat_id");

create index ai_pending_inputs_run_idx on "better_supabase"."ai_pending_inputs" ("run_id");

create index ai_pending_inputs_owner_idx on "better_supabase"."ai_pending_inputs" ("owner_id");

alter table "better_supabase"."ai_pending_inputs"
  enable row level security;

revoke all on "better_supabase"."ai_pending_inputs" from public, anon, authenticated;

grant all on "better_supabase"."ai_pending_inputs" to service_role;

grant select on "better_supabase"."ai_pending_inputs" to authenticated;

create policy bsb_ai_pending_inputs_owner_read on "better_supabase"."ai_pending_inputs"
  for select
  to authenticated
  using ("owner_id" = (select auth.uid()));

-- The sources a reply cited, copied out of its parts when it is saved. Only
-- http and https URLs are kept, so a javascript: or data: link never reaches
-- a renderer.
create table "better_supabase"."ai_message_sources" (
  "chat_id"           uuid  not null,
  "message_id"        text  not null,
  "source_id"         text  not null,
  "source_type"       text  not null default 'url'
    constraint bsb_ai_message_sources_source_type_check
    check ("source_type" in ('url', 'document')),
  "url"               text  constraint bsb_ai_message_sources_url_check
    check ("url" ~* '^https?://'),
  "title"             text,
  "provider_metadata" jsonb,
  primary key ("chat_id", "message_id", "source_id"),
  foreign key ("chat_id", "message_id") references "better_supabase"."ai_messages" ("chat_id", "id")
    on delete cascade
);

alter table "better_supabase"."ai_message_sources"
  enable row level security;

revoke all on "better_supabase"."ai_message_sources" from public, anon, authenticated;

grant all on "better_supabase"."ai_message_sources" to service_role;

grant select on "better_supabase"."ai_message_sources" to authenticated;

create policy bsb_ai_message_sources_read on "better_supabase"."ai_message_sources"
  for select
  to authenticated
  using ("chat_id" in (select x."id" from "better_supabase"."ai_chats" x));

-- Thumbs up (1) or down (-1) on a reply, one per user.
create table "better_supabase"."ai_message_feedback" (
  "chat_id"    uuid        not null,
  "message_id" text        not null,
  "user_id"    uuid        not null references auth.users (id) on delete cascade,
  "rating"     smallint    not null constraint bsb_ai_message_feedback_rating_check
    check ("rating" in (-1, 1)),
  "reason"     text        constraint bsb_ai_message_feedback_reason_check
    check (length("reason") <= 200),
  "comment"    text        constraint bsb_ai_message_feedback_comment_check
    check (length("comment") <= 4000),
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  primary key ("chat_id", "message_id", "user_id"),
  foreign key ("chat_id", "message_id") references "better_supabase"."ai_messages" ("chat_id", "id")
    on delete cascade
);

create index ai_message_feedback_user_idx on "better_supabase"."ai_message_feedback" ("user_id");

alter table "better_supabase"."ai_message_feedback"
  enable row level security;

revoke all on "better_supabase"."ai_message_feedback" from public, anon, authenticated;

grant all on "better_supabase"."ai_message_feedback" to service_role;

grant select on "better_supabase"."ai_message_feedback" to authenticated;

create policy bsb_ai_message_feedback_own_read on "better_supabase"."ai_message_feedback"
  for select
  to authenticated
  using ("user_id" = (select auth.uid()));

-- That a person was shown a version of the notice that they talk to an AI
-- system, and when. One row per chat, person and version.
create table "better_supabase"."ai_notice_receipts" (
  "chat_id"        uuid        not null references "better_supabase"."ai_chats" ("id")
    on delete cascade,
  "user_id"        uuid        not null references auth.users (id) on delete cascade,
  "notice_version" text        not null constraint bsb_ai_notice_receipts_notice_version_check
    check (length("notice_version") >= 1 and length("notice_version") <= 100),
  "locale"         text        constraint bsb_ai_notice_receipts_locale_check
    check (length("locale") >= 2 and length("locale") <= 35),
  "shown_at"       timestamptz not null default now(),
  primary key ("chat_id", "user_id", "notice_version")
);

create index ai_notice_receipts_user_idx on "better_supabase"."ai_notice_receipts" ("user_id");

alter table "better_supabase"."ai_notice_receipts"
  enable row level security;

revoke all on "better_supabase"."ai_notice_receipts" from public, anon, authenticated;

grant all on "better_supabase"."ai_notice_receipts" to service_role;

grant select on "better_supabase"."ai_notice_receipts" to authenticated;

create policy bsb_ai_notice_receipts_own_read on "better_supabase"."ai_notice_receipts"
  for select
  to authenticated
  using ("user_id" = (select auth.uid()));

-- A read-only link to one branch of a chat. Only the SHA-256 of the token is
-- stored; the token is returned once.
create table "better_supabase"."ai_chat_shares" (
  "id"         uuid        primary key default gen_random_uuid(),
  "chat_id"    uuid        not null references "better_supabase"."ai_chats" ("id")
    on delete cascade,
  "token_hash" text        not null unique constraint bsb_ai_chat_shares_token_hash_check
    check ("token_hash" ~ '^[0-9a-f]{64}$'),
  "leaf_id"    text        not null,
  "created_by" uuid        not null references auth.users (id) on delete cascade,
  "created_at" timestamptz not null default now(),
  "revoked_at" timestamptz
);

create index ai_chat_shares_chat_idx on "better_supabase"."ai_chat_shares" ("chat_id");

create index ai_chat_shares_created_by_idx on "better_supabase"."ai_chat_shares" ("created_by");

alter table "better_supabase"."ai_chat_shares"
  enable row level security;

revoke all on "better_supabase"."ai_chat_shares" from public, anon, authenticated;

grant all on "better_supabase"."ai_chat_shares" to service_role;

-- The live link of a chat: one row, whose salt makes the token
-- <chat>.<sha256(salt || chat)>. Rotating the salt invalidates every old token.
-- Only the SQL functions read the salt.
create table "better_supabase"."ai_chat_links" (
  "chat_id"    uuid        primary key references "better_supabase"."ai_chats" ("id")
    on delete cascade,
  "salt"       text        not null constraint bsb_ai_chat_links_salt_check
    check (length("salt") >= 16),
  "created_by" uuid        not null references auth.users (id) on delete cascade,
  "rotated_at" timestamptz not null default now()
);

create index ai_chat_links_created_by_idx on "better_supabase"."ai_chat_links" ("created_by");

alter table "better_supabase"."ai_chat_links"
  enable row level security;

revoke all on "better_supabase"."ai_chat_links" from public, anon, authenticated;

grant all on "better_supabase"."ai_chat_links" to service_role;

-- The models a tenant may pick, refreshed from the gateway. plans limits a
-- model to tenants with one of those entitlements; empty means everyone.
create table "better_supabase"."ai_model_catalog" (
  "model_id"     text        primary key constraint bsb_ai_model_catalog_model_id_check
    check (length("model_id") >= 1 and length("model_id") <= 200),
  "provider"     text        not null default '',
  "name"         text        not null default '',
  "pricing"      jsonb       not null default '{}',
  "capabilities" jsonb       not null default '{}',
  "plans"        text[]      not null default '{}',
  "enabled"      boolean     not null default true,
  "refreshed_at" timestamptz not null default now()
);

alter table "better_supabase"."ai_model_catalog"
  enable row level security;

revoke all on "better_supabase"."ai_model_catalog" from public, anon, authenticated;

grant all on "better_supabase"."ai_model_catalog" to service_role;

-- What moderation decided about an input, an output or a tool call.
create table "better_supabase"."ai_moderation_events" (
  "id"         uuid        primary key default gen_random_uuid(),
  "tenant_id"  uuid        not null,
  "chat_id"    uuid        references "better_supabase"."ai_chats" ("id") on delete set null,
  "message_id" text,
  "user_id"    uuid        references auth.users (id) on delete set null,
  "stage"      text        not null constraint bsb_ai_moderation_events_stage_check
    check ("stage" in ('input', 'output', 'tool')),
  "category"   text        not null constraint bsb_ai_moderation_events_category_check
    check (length("category") >= 1 and length("category") <= 100),
  "score"      real,
  "action"     text        not null constraint bsb_ai_moderation_events_action_check
    check ("action" in ('allow', 'flag', 'redact', 'block')),
  "created_at" timestamptz not null default now()
);

create index ai_moderation_events_tenant_idx
  on "better_supabase"."ai_moderation_events" ("tenant_id", "created_at" desc, "id" desc);

create index ai_moderation_events_chat_idx on "better_supabase"."ai_moderation_events" ("chat_id");

create index ai_moderation_events_user_idx on "better_supabase"."ai_moderation_events" ("user_id");

alter table "better_supabase"."ai_moderation_events"
  enable row level security;

revoke all on "better_supabase"."ai_moderation_events" from public, anon, authenticated;

grant all on "better_supabase"."ai_moderation_events" to service_role;

-- The progress of a long run, one row per step key, so a reload shows it. A
-- step lives as long as its run, which outlives the chat.
create table "better_supabase"."ai_run_steps" (
  "id"         uuid        primary key default gen_random_uuid(),
  "run_id"     uuid        not null references "better_supabase"."ai_runs" ("id") on delete cascade,
  "chat_id"    uuid        references "better_supabase"."ai_chats" ("id") on delete set null,
  "owner_id"   uuid        not null,
  "step_key"   text        not null constraint bsb_ai_run_steps_step_key_check
    check (length("step_key") >= 1 and length("step_key") <= 200),
  "label"      text        not null constraint bsb_ai_run_steps_label_check
    check (length("label") >= 1 and length("label") <= 300),
  "status"     text        not null default 'running' constraint bsb_ai_run_steps_status_check
    check ("status" in ('running', 'done', 'error', 'skipped')),
  "detail"     jsonb       not null default '{}' constraint bsb_ai_run_steps_detail_check
    check (jsonb_typeof("detail") = 'object'),
  "started_at" timestamptz not null default now(),
  "ended_at"   timestamptz,
  unique ("run_id", "step_key")
);

create index ai_run_steps_chat_idx on "better_supabase"."ai_run_steps" ("chat_id");

create index ai_run_steps_owner_idx on "better_supabase"."ai_run_steps" ("owner_id");

alter table "better_supabase"."ai_run_steps"
  enable row level security;

revoke all on "better_supabase"."ai_run_steps" from public, anon, authenticated;

grant all on "better_supabase"."ai_run_steps" to service_role;

grant select on "better_supabase"."ai_run_steps" to authenticated;

create policy bsb_ai_run_steps_owner_read on "better_supabase"."ai_run_steps"
  for select
  to authenticated
  using ("owner_id" = (select auth.uid()));

-- What a coding-agent harness needs to pick up a chat again: its resume and
-- continue state; its sandbox is a row in ai_sandboxes. lock_holder and lock_expires_at
-- keep two turns from driving one sandbox. Experimental.
create table "better_supabase"."ai_harness_sessions" (
  "chat_id"         uuid        not null references "better_supabase"."ai_chats" ("id")
    on delete cascade,
  "harness_id"      text        not null constraint bsb_ai_harness_sessions_harness_id_check
    check (length("harness_id") >= 1 and length("harness_id") <= 200),
  "owner_id"        uuid        not null,
  "resume_state"    jsonb,
  "continue_state"  jsonb,
  "status"          text        not null default 'active'
    constraint bsb_ai_harness_sessions_status_check
    check ("status" in ('active', 'idle', 'stopped', 'error')),
  "lock_holder"     text        constraint bsb_ai_harness_sessions_lock_holder_check
    check (length("lock_holder") <= 200),
  "lock_expires_at" timestamptz,
  "last_active_at"  timestamptz not null default now(),
  "created_at"      timestamptz not null default now(),
  "updated_at"      timestamptz not null default now(),
  primary key ("chat_id", "harness_id")
);

create index ai_harness_sessions_owner_idx on "better_supabase"."ai_harness_sessions" ("owner_id");

create index ai_harness_sessions_idle_idx
  on "better_supabase"."ai_harness_sessions" ("last_active_at")
  where "status" = 'active';

alter table "better_supabase"."ai_harness_sessions"
  enable row level security;

revoke all on "better_supabase"."ai_harness_sessions" from public, anon, authenticated;

grant all on "better_supabase"."ai_harness_sessions" to service_role;

-- Resume state can carry harness credentials and sandbox ids, so only the
-- service role reads it, through get_ai_harness_session.


-- What a run did, in order: tool calls, their results, errors, status
-- changes and handoffs, one row per event with a sequence per run. Only the
-- server records events; event_key makes a retried record a no-op.
create table "better_supabase"."ai_run_events" (
  "id"           uuid        primary key default gen_random_uuid(),
  "run_id"       uuid        not null references "better_supabase"."ai_runs" ("id")
    on delete cascade,
  "tenant_id"    uuid,
  "chat_id"      uuid        references "better_supabase"."ai_chats" ("id") on delete set null,
  "owner_id"     uuid        not null,
  "seq"          integer     not null constraint bsb_ai_run_events_seq_check check ("seq" > 0),
  "kind"         text        not null constraint bsb_ai_run_events_kind_check
    check ("kind" ~ '^[a-z][a-z0-9_.-]{0,99}$'),
  "event_key"    text        constraint bsb_ai_run_events_event_key_check
    check (length("event_key") >= 1 and length("event_key") <= 200),
  "agent_id"     text        constraint bsb_ai_run_events_agent_id_check
    check (length("agent_id") <= 200),
  "tool"         text        constraint bsb_ai_run_events_tool_check check (length("tool") <= 200),
  "tool_call_id" text        constraint bsb_ai_run_events_tool_call_id_check
    check (length("tool_call_id") <= 200),
  "payload"      jsonb       not null default '{}' constraint bsb_ai_run_events_payload_check
    check (jsonb_typeof("payload") = 'object'),
  "created_at"   timestamptz not null default now(),
  unique ("run_id", "seq")
);

create unique index ai_run_events_key_idx
  on "better_supabase"."ai_run_events" ("run_id", "event_key")
  where "event_key" is not null;

create index ai_run_events_owner_idx on "better_supabase"."ai_run_events" ("owner_id");

create index ai_run_events_tenant_idx
  on "better_supabase"."ai_run_events" ("tenant_id", "created_at" desc);

create index ai_run_events_chat_idx on "better_supabase"."ai_run_events" ("chat_id");

create index ai_run_events_tool_call_idx
  on "better_supabase"."ai_run_events" ("run_id", "tool_call_id");

alter table "better_supabase"."ai_run_events"
  enable row level security;

revoke all on "better_supabase"."ai_run_events" from public, anon, authenticated;

grant all on "better_supabase"."ai_run_events" to service_role;

grant select on "better_supabase"."ai_run_events" to authenticated;

create policy bsb_ai_run_events_owner_read on "better_supabase"."ai_run_events"
  for select
  to authenticated
  using ("owner_id" = (select auth.uid()));

-- An agent handing a run over to another agent. record_ai_run_handoff also
-- records a handoff event, so the handoff has its place in the run's order.
create table "better_supabase"."ai_run_handoffs" (
  "id"            uuid        primary key default gen_random_uuid(),
  "run_id"        uuid        not null references "better_supabase"."ai_runs" ("id")
    on delete cascade,
  "tenant_id"     uuid,
  "owner_id"      uuid        not null,
  "from_agent_id" text        constraint bsb_ai_run_handoffs_from_agent_id_check
    check (length("from_agent_id") <= 200),
  "to_agent_id"   text        not null constraint bsb_ai_run_handoffs_to_agent_id_check
    check (length("to_agent_id") >= 1 and length("to_agent_id") <= 200),
  "reason"        text        constraint bsb_ai_run_handoffs_reason_check
    check (length("reason") <= 2000),
  "metadata"      jsonb       not null default '{}' constraint bsb_ai_run_handoffs_metadata_check
    check (jsonb_typeof("metadata") = 'object'),
  "created_at"    timestamptz not null default now()
);

create index ai_run_handoffs_run_idx on "better_supabase"."ai_run_handoffs" ("run_id", "created_at");

create index ai_run_handoffs_owner_idx on "better_supabase"."ai_run_handoffs" ("owner_id");

create index ai_run_handoffs_tenant_idx
  on "better_supabase"."ai_run_handoffs" ("tenant_id", "created_at" desc);

alter table "better_supabase"."ai_run_handoffs"
  enable row level security;

revoke all on "better_supabase"."ai_run_handoffs" from public, anon, authenticated;

grant all on "better_supabase"."ai_run_handoffs" to service_role;

grant select on "better_supabase"."ai_run_handoffs" to authenticated;

create policy bsb_ai_run_handoffs_owner_read on "better_supabase"."ai_run_handoffs"
  for select
  to authenticated
  using ("owner_id" = (select auth.uid()));

-- Whether the caller may read a chat: its owner, the service role, a member
-- with 'ai_chat.read' when the chat is visible to the organization, or someone
-- who takes part in a shared chat: a participant, a member of a participating
-- team or a customer with guest access. A private chat is its owner's alone.
create or replace function "better_supabase"."ai_chat_can_read" (
  chat uuid
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select exists (
    select 1 from "better_supabase"."ai_chats" x
    where x."id" = ai_chat_can_read.chat
      and (
        coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
        or x."owner_id" = (select auth.uid())
        or (x."visibility" = 'organization' and coalesce(better_supabase.can('tenant', x."tenant_id", 'ai_chat.read'), false))
        or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)))))
      )
  );
$$;

revoke execute on function "better_supabase"."ai_chat_can_read"(uuid) from public, anon;

grant execute on function "better_supabase"."ai_chat_can_read"(uuid) to authenticated, service_role;

-- Sends a payload-free event to a chat's topic and, with list, to its
-- owner's sidebar topic.
create or replace function "better_supabase"."ai_chat_notify" (
  chat    uuid,
  owner   uuid,
  event   text,
  payload jsonb,
  list    boolean
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_payload jsonb := coalesce(payload, '{}'::jsonb) || jsonb_build_object('chatId', chat);
begin
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is null then
    return;
  end if;
  perform realtime.send(v_payload, event, 'ai-chat:' || chat::text, true);
  if list and owner is not null then
    perform realtime.send(v_payload, event, 'ai-chats:' || owner::text, true);
  end if;
end;
$$;

revoke execute
  on function "better_supabase"."ai_chat_notify"(uuid, uuid, text, jsonb, boolean)
  from public, anon, authenticated;

-- Creates a chat for the caller in a tenant ('ai_chat.create'). fields may set
-- id (a client-generated uuid, so a retry returns the same chat), title,
-- model, project_id, agent_id, mode, visibility (private, organization or
-- shared) and is_temporary; the service
-- role also sets owner_id. Temporary chats expire after
-- 1 day and stay out of the sidebar.
create or replace function "better_supabase"."create_ai_chat" (
  tenant uuid,
  fields jsonb default '{}'
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_fields jsonb := coalesce(create_ai_chat.fields, '{}'::jsonb);
  v_owner uuid := auth.uid();
  v_row "better_supabase"."ai_chats";
  v_id uuid;
  v_project uuid := (v_fields ->> 'project_id')::uuid;
  v_temporary boolean := coalesce((v_fields ->> 'is_temporary')::boolean, false);
  v_visibility text := coalesce(v_fields ->> 'visibility', 'private');
  v_subject_type text := nullif(v_fields ->> 'subject_type', '');
  v_subject_id text := nullif(v_fields ->> 'subject_id', '');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_owner := coalesce((v_fields ->> 'owner_id')::uuid, v_owner);
  elsif not coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'ai_chat.create'), false) then
    raise exception 'You may not start chats here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  if v_owner is null then
    raise exception 'Sign in first' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  if v_visibility = 'organization' and create_ai_chat.tenant is null then
    raise exception 'A chat outside a tenant stays private' using errcode = '22023', hint = 'AI_CHAT_NO_TENANT';
  end if;
  if v_visibility = 'organization' and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'ai_chat.share'), false)) then
    raise exception 'You may not share chats here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  v_id := coalesce((v_fields ->> 'id')::uuid, gen_random_uuid());
  select * into v_row from "better_supabase"."ai_chats" x where x."id" = v_id;
  if found then
    if v_row."owner_id" <> v_owner then
      raise exception 'Chat % exists', v_id using errcode = '23505', hint = 'AI_CHAT_EXISTS';
    end if;
    return jsonb_build_object('id', v_row."id", 'organization_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'project_id', v_row."project_id", 'agent_id', v_row."agent_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'title', v_row."title", 'model', v_row."model", 'visibility', v_row."visibility", 'mode', v_row."mode", 'pinned', v_row."pinned", 'archived_at', v_row."archived_at", 'is_temporary', v_row."is_temporary", 'expires_at', v_row."expires_at", 'current_leaf_id', v_row."current_leaf_id", 'active_stream_id', v_row."active_stream_id", 'active_run_id', v_row."active_run_id", 'last_message_at', v_row."last_message_at", 'summary', v_row."summary", 'summary_through_id', v_row."summary_through_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
  end if;
  if v_project is not null and not exists (select 1 from "better_supabase"."ai_projects" pr where pr."id" = v_project and pr."owner_id" = v_owner and (pr."tenant_id" = create_ai_chat.tenant or (pr."tenant_id" is null and create_ai_chat.tenant is null))) then
    raise exception 'No project %', v_project using errcode = 'P0002', hint = 'AI_PROJECT_NOT_FOUND';
  end if;
  if (v_subject_type is null) <> (v_subject_id is null) then
    raise exception 'A chat about a record names both subject_type and subject_id' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if v_subject_type is not null then
    if create_ai_chat.tenant is null then
      raise exception 'A chat about a record belongs to an organization' using errcode = '22023', hint = 'AI_CHAT_NO_TENANT';
    end if;
    if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and v_subject_type in ('message', 'conversation', 'channel', 'company', 'person', 'deal', 'course', 'post', 'activity', 'quote', 'work_item', 'work_project', 'employee', 'ledger_account', 'invoice', 'product', 'product_variant', 'rfq', 'till', 'order', 'calendar_event', 'booking', 'asset', 'asset_location', 'lease', 'rental', 'financing_agreement', 'subscription', 'value_wallet', 'custom_object_record', 'expense_report', 'expense_line', 'donation_fund', 'warranty_claim', 'work_order', 'shipment', 'contract', 'control', 'compliance_policy', 'qualification_type', 'risk', 'case', 'inspection', 'inspection_program', 'inspection_finding', 'form', 'meeting', 'meeting_decision', 'maintenance_plan', 'dam_usage_right', 'lims_sample', 'tax_code', 'production_order', 'work_center', 'bank_account', 'care_plan', 'incident', 'advisory', 'advisory_product', 'vulnerability', 'content_entry', 'document', 'customer', 'drive_node', 'organization', 'application', 'change_request', 'project', 'task')
      and not (case v_subject_type
    when 'message' then exists (select 1 from "better_supabase"."messages" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'messages.read'), false)
    when 'conversation' then exists (select 1 from "better_supabase"."conversations" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'messages.read'), false)
    when 'channel' then exists (select 1 from "better_supabase"."channels" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'messages.read'), false)
    when 'company' then exists (select 1 from "better_supabase"."companies" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'contacts.read'), false)
    when 'person' then exists (select 1 from "better_supabase"."people" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'contacts.read'), false)
    when 'deal' then exists (select 1 from "better_supabase"."deals" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'deals.read'), false)
    when 'course' then exists (select 1 from "better_supabase"."courses" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'courses.read'), false)
    when 'post' then exists (select 1 from "better_supabase"."posts" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'posts.read'), false)
    when 'activity' then exists (select 1 from "better_supabase"."activities" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'activities.read'), false)
    when 'quote' then exists (select 1 from "better_supabase"."quotes" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'quotes.read'), false)
    when 'work_item' then exists (select 1 from "better_supabase"."work_items" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'tasks.read'), false)
    when 'work_project' then exists (select 1 from "better_supabase"."work_projects" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'tasks.read'), false)
    when 'employee' then exists (select 1 from "better_supabase"."employees" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'employees.read'), false)
    when 'ledger_account' then exists (select 1 from "better_supabase"."ledger_accounts" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'ledger.read'), false)
    when 'invoice' then exists (select 1 from "better_supabase"."invoices" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'invoices.read'), false)
    when 'product' then exists (select 1 from "better_supabase"."products" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'catalog.read'), false)
    when 'product_variant' then exists (select 1 from "better_supabase"."product_variants" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'catalog.read'), false)
    when 'rfq' then exists (select 1 from "better_supabase"."rfqs" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'rfqs.read'), false)
    when 'till' then exists (select 1 from "better_supabase"."tills" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'tills.read'), false)
    when 'order' then exists (select 1 from "better_supabase"."orders" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'orders.read'), false)
    when 'calendar_event' then exists (select 1 from "better_supabase"."calendar_events" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'calendar.read'), false)
    when 'booking' then exists (select 1 from "better_supabase"."bookings" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'bookings.read'), false)
    when 'asset' then exists (select 1 from "better_supabase"."assets" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'assets.read'), false)
    when 'asset_location' then exists (select 1 from "better_supabase"."asset_locations" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'assets.read'), false)
    when 'lease' then exists (select 1 from "better_supabase"."leases" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'leases.read'), false)
    when 'rental' then exists (select 1 from "better_supabase"."rentals" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'rentals.read'), false)
    when 'financing_agreement' then exists (select 1 from "better_supabase"."financing_agreements" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'financing.read'), false)
    when 'subscription' then exists (select 1 from "better_supabase"."subscriptions" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'subscriptions.read'), false)
    when 'value_wallet' then exists (select 1 from "better_supabase"."value_wallets" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'stored_value.read'), false)
    when 'custom_object_record' then exists (select 1 from "better_supabase"."custom_object_records" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'custom_objects.read'), false)
    when 'expense_report' then exists (select 1 from "better_supabase"."expense_reports" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'expenses.read'), false)
    when 'expense_line' then exists (select 1 from "better_supabase"."expense_lines" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'expenses.read'), false)
    when 'donation_fund' then exists (select 1 from "better_supabase"."donation_funds" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'donations.read'), false)
    when 'warranty_claim' then exists (select 1 from "better_supabase"."warranty_claims" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'warranty.read'), false)
    when 'work_order' then exists (select 1 from "better_supabase"."work_orders" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'dispatch.read'), false)
    when 'shipment' then exists (select 1 from "better_supabase"."shipments" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'shipments.read'), false)
    when 'contract' then exists (select 1 from "better_supabase"."contracts" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'contracts.read'), false)
    when 'control' then exists (select 1 from "better_supabase"."controls" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'compliance.read'), false)
    when 'compliance_policy' then exists (select 1 from "better_supabase"."compliance_policies" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'compliance.read'), false)
    when 'qualification_type' then exists (select 1 from "better_supabase"."qualification_types" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'qualifications.read'), false)
    when 'risk' then exists (select 1 from "better_supabase"."risks" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'risks.read'), false)
    when 'case' then exists (select 1 from "better_supabase"."cases" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'cases.read'), false)
    when 'inspection' then exists (select 1 from "better_supabase"."inspections" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'inspections.read'), false)
    when 'inspection_program' then exists (select 1 from "better_supabase"."inspection_programs" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'inspections.read'), false)
    when 'inspection_finding' then exists (select 1 from "better_supabase"."inspection_findings" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'inspections.read'), false)
    when 'form' then exists (select 1 from "better_supabase"."forms" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'forms.read'), false)
    when 'meeting' then exists (select 1 from "better_supabase"."meetings" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'meetings.read'), false)
    when 'meeting_decision' then exists (select 1 from "better_supabase"."meeting_decisions" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'meetings.read'), false)
    when 'maintenance_plan' then exists (select 1 from "better_supabase"."maintenance_plans" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'maintenance.read'), false)
    when 'dam_usage_right' then exists (select 1 from "better_supabase"."dam_usage_rights" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'dam.read'), false)
    when 'lims_sample' then exists (select 1 from "better_supabase"."lims_samples" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'lims.read'), false)
    when 'tax_code' then exists (select 1 from "better_supabase"."tax_codes" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'tax.read'), false)
    when 'production_order' then exists (select 1 from "better_supabase"."production_orders" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'manufacturing.read'), false)
    when 'work_center' then exists (select 1 from "better_supabase"."work_centers" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'manufacturing.read'), false)
    when 'bank_account' then exists (select 1 from "better_supabase"."bank_accounts" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'banking.read'), false)
    when 'care_plan' then exists (select 1 from "better_supabase"."care_plans" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'care_plans.read'), false)
    when 'incident' then exists (select 1 from "better_supabase"."incidents" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'incidents.read'), false)
    when 'advisory' then exists (select 1 from "better_supabase"."advisories" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'advisories.read'), false)
    when 'advisory_product' then exists (select 1 from "better_supabase"."advisory_products" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'advisories.read'), false)
    when 'vulnerability' then exists (select 1 from "better_supabase"."vulnerabilities" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'advisories.read'), false)
    when 'content_entry' then exists (select 1 from "better_supabase"."content_entries" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'content.read'), false)
    when 'document' then exists (select 1 from "better_supabase"."documents" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'documents.read'), false)
    when 'customer' then exists (select 1 from "public"."customers" s where s."id" = (v_subject_id)::uuid and s."organization_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'customers.read'), false)
    when 'drive_node' then exists (select 1 from "better_supabase"."drive_nodes" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant and (coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'drive.read'), false) and coalesce("better_supabase"."drive_node_readable"(s."id"), false)))
    when 'organization' then exists (select 1 from "public"."organizations" s where s."id" = (v_subject_id)::uuid and s."id" = create_ai_chat.tenant)
    when 'application' then exists (select 1 from "better_supabase"."applications" s where s."id" = (v_subject_id)::uuid and s."tenant_id" = create_ai_chat.tenant) and coalesce(better_supabase.can('tenant', create_ai_chat.tenant, 'hiring.read'), false)
    when 'change_request' then exists (select 1 from "public"."change_requests" s where s."id" = (v_subject_id)::uuid and s."organization_id" = create_ai_chat.tenant)
    when 'project' then exists (select 1 from "public"."projects" s where s."id" = (v_subject_id)::uuid and s."organization_id" = create_ai_chat.tenant)
    when 'task' then exists (select 1 from "public"."tasks" s where s."id" = (v_subject_id)::uuid and s."organization_id" = create_ai_chat.tenant)
    else false
  end) then
      raise exception 'No record % % in this organization', v_subject_type, v_subject_id using errcode = 'P0002', hint = 'AI_CHAT_SUBJECT_NOT_FOUND';
    end if;
  end if;
  insert into "better_supabase"."ai_chats" ("id", "tenant_id", "owner_id", "project_id", "agent_id", "subject_type", "subject_id", "title", "model", "visibility", "mode", "is_temporary", "expires_at")
  values (
    v_id, create_ai_chat.tenant, v_owner, v_project, v_fields ->> 'agent_id', v_subject_type, v_subject_id,
    coalesce(v_fields ->> 'title', ''), v_fields ->> 'model', v_visibility, v_fields ->> 'mode', v_temporary,
    case when v_temporary then now() + interval '1 day' end
  )
  returning * into v_row;
  if not v_temporary then
    perform "better_supabase"."ai_chat_notify"(v_id, v_owner, 'chat.created', '{}'::jsonb, true);
  end if;
  return jsonb_build_object('id', v_row."id", 'organization_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'project_id', v_row."project_id", 'agent_id', v_row."agent_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'title', v_row."title", 'model', v_row."model", 'visibility', v_row."visibility", 'mode', v_row."mode", 'pinned', v_row."pinned", 'archived_at', v_row."archived_at", 'is_temporary', v_row."is_temporary", 'expires_at', v_row."expires_at", 'current_leaf_id', v_row."current_leaf_id", 'active_stream_id', v_row."active_stream_id", 'active_run_id', v_row."active_run_id", 'last_message_at', v_row."last_message_at", 'summary', v_row."summary", 'summary_through_id', v_row."summary_through_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

revoke execute on function "better_supabase"."create_ai_chat"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."create_ai_chat"(uuid, jsonb)
  to authenticated, service_role;

-- Changes the caller's chat. fields may set title, model, project_id,
-- agent_id, mode, visibility (organization needs 'ai_chat.share'), pinned,
-- archived, and is_temporary = false to keep a temporary chat.
create or replace function "better_supabase"."update_ai_chat" (
  chat   uuid,
  fields jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_fields jsonb := coalesce(update_ai_chat.fields, '{}'::jsonb);
  v_row "better_supabase"."ai_chats";
  v_project uuid := (v_fields ->> 'project_id')::uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."ai_chats" x where x."id" = update_ai_chat.chat for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = (select auth.uid()), false)) then
    raise exception 'No chat %', update_ai_chat.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if v_project is not null and not exists (select 1 from "better_supabase"."ai_projects" pr where pr."id" = v_project and pr."owner_id" = v_row."owner_id" and (pr."tenant_id" = v_row."tenant_id" or (pr."tenant_id" is null and v_row."tenant_id" is null))) then
    raise exception 'No project %', v_project using errcode = 'P0002', hint = 'AI_PROJECT_NOT_FOUND';
  end if;
  if v_fields ->> 'visibility' = 'organization' and v_row."tenant_id" is null then
    raise exception 'A chat outside a tenant stays private' using errcode = '22023', hint = 'AI_CHAT_NO_TENANT';
  end if;
  if v_fields ->> 'visibility' = 'organization' and v_row."visibility" <> 'organization'
    and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'ai_chat.share'), false)) then
    raise exception 'You may not share chats here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  update "better_supabase"."ai_chats" x set
    "title" = case when v_fields ? 'title' then coalesce(v_fields ->> 'title', '') else x."title" end,
    "model" = case when v_fields ? 'model' then v_fields ->> 'model' else x."model" end,
    "project_id" = case when v_fields ? 'project_id' then v_project else x."project_id" end,
    "agent_id" = case when v_fields ? 'agent_id' then v_fields ->> 'agent_id' else x."agent_id" end,
    "mode" = case when v_fields ? 'mode' then v_fields ->> 'mode' else x."mode" end,
    "visibility" = case when v_fields ? 'visibility' then coalesce(v_fields ->> 'visibility', 'private') else x."visibility" end,
    "pinned" = case when v_fields ? 'pinned' then coalesce((v_fields ->> 'pinned')::boolean, false) else x."pinned" end,
    "archived_at" = case
      when not v_fields ? 'archived' then x."archived_at"
      when coalesce((v_fields ->> 'archived')::boolean, false) then coalesce(x."archived_at", now())
    end,
    "is_temporary" = x."is_temporary" and coalesce((v_fields ->> 'is_temporary')::boolean, true),
    "expires_at" = case when x."is_temporary" and coalesce((v_fields ->> 'is_temporary')::boolean, true) then x."expires_at" end,
    "updated_at" = now()
  where x."id" = update_ai_chat.chat
  returning * into v_row;
  perform "better_supabase"."ai_chat_notify"(v_row."id", v_row."owner_id", 'chat.updated', '{}'::jsonb, not v_row."is_temporary");
  return jsonb_build_object('id', v_row."id", 'organization_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'project_id', v_row."project_id", 'agent_id', v_row."agent_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'title', v_row."title", 'model', v_row."model", 'visibility', v_row."visibility", 'mode', v_row."mode", 'pinned', v_row."pinned", 'archived_at', v_row."archived_at", 'is_temporary', v_row."is_temporary", 'expires_at', v_row."expires_at", 'current_leaf_id', v_row."current_leaf_id", 'active_stream_id', v_row."active_stream_id", 'active_run_id', v_row."active_run_id", 'last_message_at', v_row."last_message_at", 'summary', v_row."summary", 'summary_through_id', v_row."summary_through_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

revoke execute on function "better_supabase"."update_ai_chat"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."update_ai_chat"(uuid, jsonb)
  to authenticated, service_role;

-- Deletes a chat with its messages; its owner, the service role or 'ai_chat.manage'.
create or replace function "better_supabase"."delete_ai_chat" (
  chat uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."ai_chats";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."ai_chats" x where x."id" = delete_ai_chat.chat for update;
  if not found then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = (select auth.uid()), false) or coalesce(better_supabase.can('tenant', v_row."tenant_id", 'ai_chat.manage'), false)) then
    raise exception 'No chat %', delete_ai_chat.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  delete from "better_supabase"."ai_chats" x where x."id" = delete_ai_chat.chat;
  perform "better_supabase"."ai_chat_notify"(v_row."id", v_row."owner_id", 'chat.deleted', '{}'::jsonb, true);
  return true;
end;
$$;

revoke execute on function "better_supabase"."delete_ai_chat"(uuid) from public, anon;

grant execute on function "better_supabase"."delete_ai_chat"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."get_ai_chat" (
  chat uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."ai_chats";
begin
  if not "better_supabase"."ai_chat_can_read"(get_ai_chat.chat) then
    raise exception 'No chat %', get_ai_chat.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  select * into v_row from "better_supabase"."ai_chats" x where x."id" = get_ai_chat.chat;
  return jsonb_build_object('id', v_row."id", 'organization_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'project_id', v_row."project_id", 'agent_id', v_row."agent_id", 'subject_type', v_row."subject_type", 'subject_id', v_row."subject_id", 'title', v_row."title", 'model', v_row."model", 'visibility', v_row."visibility", 'mode', v_row."mode", 'pinned', v_row."pinned", 'archived_at', v_row."archived_at", 'is_temporary', v_row."is_temporary", 'expires_at', v_row."expires_at", 'current_leaf_id', v_row."current_leaf_id", 'active_stream_id', v_row."active_stream_id", 'active_run_id', v_row."active_run_id", 'last_message_at', v_row."last_message_at", 'summary', v_row."summary", 'summary_through_id', v_row."summary_through_id", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

revoke execute on function "better_supabase"."get_ai_chat"(uuid) from public, anon;

grant execute on function "better_supabase"."get_ai_chat"(uuid) to authenticated, service_role;

-- The caller's chats and the chats they take part in, newest activity first:
-- { items, next }. Pass next as after for the following page. search matches titles and message text;
-- temporary chats never show.
create or replace function "better_supabase"."list_ai_chats" (
  tenant   uuid    default null,
  search   text    default null,
  project  uuid    default null,
  pinned   boolean default null,
  archived boolean default false,
  after    text    default null,
  size     integer default 50
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_uid uuid := auth.uid();
  v_query tsquery;
  v_at timestamptz;
  v_id uuid;
  v_size integer := least(greatest(coalesce(list_ai_chats.size, 50), 1), 200);
  v_items jsonb;
  v_next text;
begin
  if v_uid is null then
    return jsonb_build_object('items', '[]'::jsonb, 'next', null);
  end if;
  if nullif(btrim(list_ai_chats.search), '') is not null then
    v_query := websearch_to_tsquery('simple'::regconfig, list_ai_chats.search);
  end if;
  if list_ai_chats.after is not null then
    v_at := split_part(list_ai_chats.after, '|', 1)::timestamptz;
    v_id := split_part(list_ai_chats.after, '|', 2)::uuid;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', page."id", 'organization_id', page."tenant_id", 'owner_id', page."owner_id", 'project_id', page."project_id", 'agent_id', page."agent_id", 'subject_type', page."subject_type", 'subject_id', page."subject_id", 'title', page."title", 'model', page."model", 'visibility', page."visibility", 'mode', page."mode", 'pinned', page."pinned", 'archived_at', page."archived_at", 'is_temporary', page."is_temporary", 'expires_at', page."expires_at", 'current_leaf_id', page."current_leaf_id", 'active_stream_id', page."active_stream_id", 'active_run_id', page."active_run_id", 'last_message_at', page."last_message_at", 'summary', page."summary", 'summary_through_id', page."summary_through_id", 'created_at', page."created_at", 'updated_at', page."updated_at") order by page."last_message_at" desc, page."id" desc), '[]'::jsonb)
  into v_items
  from (
    select x.* from "better_supabase"."ai_chats" x
    where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
      and not x."is_temporary"
      and (list_ai_chats.tenant is null or x."tenant_id" = list_ai_chats.tenant)
      and (list_ai_chats.project is null or x."project_id" = list_ai_chats.project)
      and (list_ai_chats.pinned is null or x."pinned" = list_ai_chats.pinned)
      and (list_ai_chats.archived is null or (x."archived_at" is not null) = list_ai_chats.archived)
      and (v_at is null or (x."last_message_at", x."id") < (v_at, v_id))
      and (
        v_query is null
        or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query)
      )
    order by x."last_message_at" desc, x."id" desc
    limit v_size + 1
  ) page;
  if jsonb_array_length(v_items) > v_size then
    v_items := v_items - v_size;
    v_next := (v_items -> (v_size - 1) ->> 'last_message_at') || '|' || (v_items -> (v_size - 1) ->> 'id');
  end if;
  return jsonb_build_object('items', v_items, 'next', v_next);
end;
$$;

revoke execute
  on function "better_supabase"."list_ai_chats"(uuid, text, uuid, boolean, boolean, text, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_ai_chats"(uuid, text, uuid, boolean, boolean, text, integer)
  to authenticated, service_role;

-- Creates a project (id null, needs 'ai_chat.create') or changes the caller's
-- own. fields may set name, instructions, default_model, pinned, archived.
create or replace function "better_supabase"."upsert_ai_project" (
  id     uuid,
  tenant uuid,
  fields jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_fields jsonb := coalesce(upsert_ai_project.fields, '{}'::jsonb);
  v_row "better_supabase"."ai_projects";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if upsert_ai_project.id is null then
    if auth.uid() is null or not coalesce(better_supabase.can('tenant', upsert_ai_project.tenant, 'ai_chat.create'), false) then
      raise exception 'You may not create projects here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
    end if;
    insert into "better_supabase"."ai_projects" ("tenant_id", "owner_id", "name", "instructions", "default_model", "pinned")
    values (
      upsert_ai_project.tenant, auth.uid(), v_fields ->> 'name', coalesce(v_fields ->> 'instructions', ''),
      v_fields ->> 'default_model', coalesce((v_fields ->> 'pinned')::boolean, false)
    )
    returning * into v_row;
    return jsonb_build_object('id', v_row."id", 'organization_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'name', v_row."name", 'instructions', v_row."instructions", 'default_model', v_row."default_model", 'pinned', v_row."pinned", 'archived_at', v_row."archived_at", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
  end if;
  update "better_supabase"."ai_projects" x set
    "name" = coalesce(v_fields ->> 'name', x."name"),
    "instructions" = case when v_fields ? 'instructions' then coalesce(v_fields ->> 'instructions', '') else x."instructions" end,
    "default_model" = case when v_fields ? 'default_model' then v_fields ->> 'default_model' else x."default_model" end,
    "pinned" = case when v_fields ? 'pinned' then coalesce((v_fields ->> 'pinned')::boolean, false) else x."pinned" end,
    "archived_at" = case
      when not v_fields ? 'archived' then x."archived_at"
      when coalesce((v_fields ->> 'archived')::boolean, false) then coalesce(x."archived_at", now())
    end,
    "updated_at" = now()
  where x."id" = upsert_ai_project.id and x."owner_id" = (select auth.uid())
  returning * into v_row;
  if not found then
    raise exception 'No project %', upsert_ai_project.id using errcode = 'P0002', hint = 'AI_PROJECT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'organization_id', v_row."tenant_id", 'owner_id', v_row."owner_id", 'name', v_row."name", 'instructions', v_row."instructions", 'default_model', v_row."default_model", 'pinned', v_row."pinned", 'archived_at', v_row."archived_at", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."upsert_ai_project"(uuid, uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."upsert_ai_project"(uuid, uuid, jsonb)
  to authenticated, service_role;

-- Deletes the caller's project; its chats stay, outside any project.
create or replace function "better_supabase"."delete_ai_project" (
  id uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."ai_projects" x where x."id" = delete_ai_project.id and x."owner_id" = (select auth.uid());
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;

revoke execute on function "better_supabase"."delete_ai_project"(uuid) from public, anon;

grant execute on function "better_supabase"."delete_ai_project"(uuid) to authenticated, service_role;

create or replace function "better_supabase"."list_ai_projects" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'name', x."name", 'instructions', x."instructions", 'default_model', x."default_model", 'pinned', x."pinned", 'archived_at', x."archived_at", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."pinned" desc, x."updated_at" desc), '[]'::jsonb)
  from "better_supabase"."ai_projects" x
  where x."owner_id" = (select auth.uid()) and (x."tenant_id" = list_ai_projects.tenant or (x."tenant_id" is null and list_ai_projects.tenant is null));
$$;

revoke execute on function "better_supabase"."list_ai_projects"(uuid) from public, anon;

grant execute on function "better_supabase"."list_ai_projects"(uuid) to authenticated, service_role;

-- The caller's chats and the chats they take part in, in a tenant, as a keyset
-- page (ADR 1077), newest activity first. filters is { projectId (one uuid),
-- pinned, archived (a value or a list of 'true' and 'false'; without archived
-- the archived chats stay out), search (titles and message text), sort
-- (lastMessageAt, createdAt, title), direction, facet, count, limit, after,
-- paged, total, totalCap }. Temporary chats never show.
create or replace function "better_supabase"."page_ai_chats" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_uid uuid := auth.uid();
  v_filters jsonb := coalesce(page_ai_chats.filters, '{}'::jsonb);
  v_project text := nullif(case when jsonb_typeof(v_filters -> 'projectId') = 'array' then v_filters #>> '{projectId,0}' else v_filters ->> 'projectId' end, '');
  v_query tsquery;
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
  if v_uid is null then
    return case when v_paged then jsonb_build_object('items', '[]'::jsonb, 'hasMore', false, 'nextCursor', null) else '[]'::jsonb end;
  end if;
  if exists (select 1 from jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'projectId') = 'array' then v_filters -> 'projectId' when jsonb_typeof(v_filters -> 'projectId') in ('string', 'number') then jsonb_build_array(v_filters -> 'projectId') else '[]'::jsonb end) s where s !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') then
    raise exception 'projectId is a uuid' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if nullif(btrim(v_filters ->> 'search'), '') is not null then
    v_query := websearch_to_tsquery('simple'::regconfig, v_filters ->> 'search');
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('pinned', 'archived') then
      raise exception 'facet is one of pinned, archived' using errcode = '22023', hint = 'AI_CHAT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'pinned' then (x."pinned")::text when 'archived' then ((x."archived_at" is not null))::text end) as v
      from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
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
      select 1 from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'createdAt', 'title') then
    raise exception 'sort is one of lastMessageAt, createdAt, title' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'project_id', x."project_id", 'agent_id', x."agent_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'title', x."title", 'model', x."model", 'visibility', x."visibility", 'mode', x."mode", 'pinned', x."pinned", 'archived_at', x."archived_at", 'is_temporary', x."is_temporary", 'expires_at', x."expires_at", 'current_leaf_id', x."current_leaf_id", 'active_stream_id', x."active_stream_id", 'active_run_id', x."active_run_id", 'last_message_at', x."last_message_at", 'summary', x."summary", 'summary_through_id', x."summary_through_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
        and (v_after is null or (x."last_message_at" >= (v_after ->> 0)::timestamptz and ((x."last_message_at" > (v_after ->> 0)::timestamptz) or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'project_id', x."project_id", 'agent_id', x."agent_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'title', x."title", 'model', x."model", 'visibility', x."visibility", 'mode', x."mode", 'pinned', x."pinned", 'archived_at', x."archived_at", 'is_temporary', x."is_temporary", 'expires_at', x."expires_at", 'current_leaf_id', x."current_leaf_id", 'active_stream_id', x."active_stream_id", 'active_run_id', x."active_run_id", 'last_message_at', x."last_message_at", 'summary', x."summary", 'summary_through_id', x."summary_through_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'project_id', x."project_id", 'agent_id', x."agent_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'title', x."title", 'model', x."model", 'visibility', x."visibility", 'mode', x."mode", 'pinned', x."pinned", 'archived_at', x."archived_at", 'is_temporary', x."is_temporary", 'expires_at', x."expires_at", 'current_leaf_id', x."current_leaf_id", 'active_stream_id', x."active_stream_id", 'active_run_id', x."active_run_id", 'last_message_at', x."last_message_at", 'summary', x."summary", 'summary_through_id', x."summary_through_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
        and (v_after is null or (x."last_message_at" >= (v_after ->> 0)::timestamptz and ((x."last_message_at" > (v_after ->> 0)::timestamptz) or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'project_id', x."project_id", 'agent_id', x."agent_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'title', x."title", 'model', x."model", 'visibility', x."visibility", 'mode', x."mode", 'pinned', x."pinned", 'archived_at', x."archived_at", 'is_temporary', x."is_temporary", 'expires_at', x."expires_at", 'current_leaf_id', x."current_leaf_id", 'active_stream_id', x."active_stream_id", 'active_run_id', x."active_run_id", 'last_message_at', x."last_message_at", 'summary', x."summary", 'summary_through_id', x."summary_through_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'project_id', x."project_id", 'agent_id', x."agent_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'title', x."title", 'model', x."model", 'visibility', x."visibility", 'mode', x."mode", 'pinned', x."pinned", 'archived_at', x."archived_at", 'is_temporary', x."is_temporary", 'expires_at', x."expires_at", 'current_leaf_id', x."current_leaf_id", 'active_stream_id', x."active_stream_id", 'active_run_id', x."active_run_id", 'last_message_at', x."last_message_at", 'summary', x."summary", 'summary_through_id', x."summary_through_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
        and (v_after is null or (x."created_at" >= (v_after ->> 0)::timestamptz and ((x."created_at" > (v_after ->> 0)::timestamptz) or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid))))
      order by x."created_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'project_id', x."project_id", 'agent_id', x."agent_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'title', x."title", 'model', x."model", 'visibility', x."visibility", 'mode', x."mode", 'pinned', x."pinned", 'archived_at', x."archived_at", 'is_temporary', x."is_temporary", 'expires_at', x."expires_at", 'current_leaf_id', x."current_leaf_id", 'active_stream_id', x."active_stream_id", 'active_run_id', x."active_run_id", 'last_message_at', x."last_message_at", 'summary', x."summary", 'summary_through_id', x."summary_through_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
        and (v_after is null or (x."created_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'project_id', x."project_id", 'agent_id', x."agent_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'title', x."title", 'model', x."model", 'visibility', x."visibility", 'mode', x."mode", 'pinned', x."pinned", 'archived_at', x."archived_at", 'is_temporary', x."is_temporary", 'expires_at', x."expires_at", 'current_leaf_id', x."current_leaf_id", 'active_stream_id', x."active_stream_id", 'active_run_id', x."active_run_id", 'last_message_at', x."last_message_at", 'summary', x."summary", 'summary_through_id', x."summary_through_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
        and (v_after is null or (lower(coalesce(x."title", '')) >= (v_after ->> 0)::text and ((lower(coalesce(x."title", '')) > (v_after ->> 0)::text) or (lower(coalesce(x."title", '')) = (v_after ->> 0)::text and x."id" < (v_after ->> 1)::uuid))))
      order by lower(coalesce(x."title", '')) asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'project_id', x."project_id", 'agent_id', x."agent_id", 'subject_type', x."subject_type", 'subject_id', x."subject_id", 'title', x."title", 'model', x."model", 'visibility', x."visibility", 'mode', x."mode", 'pinned', x."pinned", 'archived_at', x."archived_at", 'is_temporary', x."is_temporary", 'expires_at', x."expires_at", 'current_leaf_id', x."current_leaf_id", 'active_stream_id', x."active_stream_id", 'active_run_id', x."active_run_id", 'last_message_at', x."last_message_at", 'summary', x."summary", 'summary_through_id', x."summary_through_id", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
        and (v_after is null or (lower(coalesce(x."title", '')), x."id") < ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."title", '')) desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."ai_chats" x
      where (x."owner_id" = v_uid or (x."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (x."tenant_id" is null or x."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((x."tenant_id")::text, ('ai-chat')::text, (x."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g))))))
        and not x."is_temporary"
        and x."tenant_id" = page_ai_chats.tenant
        and (v_project is null or x."project_id" = v_project::uuid)
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_query is null or x."search_tsv" @@ v_query
        or exists (select 1 from "better_supabase"."ai_messages" mm where mm."chat_id" = x."id" and mm."search_tsv" @@ v_query))
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;

revoke execute on function "better_supabase"."page_ai_chats"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."page_ai_chats"(uuid, jsonb)
  to authenticated, service_role;

-- The caller's projects in a tenant as a keyset page (ADR 1077), pinned first,
-- then the most recently changed. filters is { pinned, archived (a value or a
-- list of 'true' and 'false'; without archived the archived projects stay
-- out), search (name), sort (updatedAt, name), direction, facet, count,
-- limit, after, paged, total, totalCap }.
create or replace function "better_supabase"."page_ai_projects" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_uid uuid := (select auth.uid());
  v_filters jsonb := coalesce(page_ai_projects.filters, '{}'::jsonb);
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
  if v_uid is null then
    return case when v_paged then jsonb_build_object('items', '[]'::jsonb, 'hasMore', false, 'nextCursor', null) else '[]'::jsonb end;
  end if;
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('pinned', 'archived') then
      raise exception 'facet is one of pinned, archived' using errcode = '22023', hint = 'AI_CHAT_INVALID';
    end if;
    with s as (
      select (case v_facet when 'pinned' then (x."pinned")::text when 'archived' then ((x."archived_at" is not null))::text end) as v
      from "better_supabase"."ai_projects" x
      where x."owner_id" = v_uid
        and (x."tenant_id" = page_ai_projects.tenant or (x."tenant_id" is null and page_ai_projects.tenant is null))
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_search is null or x."name" ilike v_search)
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
      select 1 from "better_supabase"."ai_projects" x
      where x."owner_id" = v_uid
        and (x."tenant_id" = page_ai_projects.tenant or (x."tenant_id" is null and page_ai_projects.tenant is null))
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('updatedAt', 'name') then
    raise exception 'sort is one of updatedAt, name' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'name', x."name", 'instructions', x."instructions", 'default_model', x."default_model", 'pinned', x."pinned", 'archived_at', x."archived_at", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."pinned")::text, (x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_projects" x
      where x."owner_id" = v_uid
        and (x."tenant_id" = page_ai_projects.tenant or (x."tenant_id" is null and page_ai_projects.tenant is null))
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."pinned" >= (v_after ->> 0)::boolean and ((x."pinned" > (v_after ->> 0)::boolean) or (x."pinned" = (v_after ->> 0)::boolean and x."updated_at" < (v_after ->> 1)::timestamptz) or (x."pinned" = (v_after ->> 0)::boolean and x."updated_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."pinned" asc, x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 3) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'name', x."name", 'instructions', x."instructions", 'default_model', x."default_model", 'pinned', x."pinned", 'archived_at', x."archived_at", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."pinned")::text, (x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_projects" x
      where x."owner_id" = v_uid
        and (x."tenant_id" = page_ai_projects.tenant or (x."tenant_id" is null and page_ai_projects.tenant is null))
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."pinned" <= (v_after ->> 0)::boolean and ((x."pinned" < (v_after ->> 0)::boolean) or (x."pinned" = (v_after ->> 0)::boolean and x."updated_at" < (v_after ->> 1)::timestamptz) or (x."pinned" = (v_after ->> 0)::boolean and x."updated_at" = (v_after ->> 1)::timestamptz and x."id" > (v_after ->> 2)::uuid))))
      order by x."pinned" desc, x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'name', x."name", 'instructions', x."instructions", 'default_model', x."default_model", 'pinned', x."pinned", 'archived_at', x."archived_at", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_projects" x
      where x."owner_id" = v_uid
        and (x."tenant_id" = page_ai_projects.tenant or (x."tenant_id" is null and page_ai_projects.tenant is null))
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."updated_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."updated_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'updatedAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'name', x."name", 'instructions', x."instructions", 'default_model', x."default_model", 'pinned', x."pinned", 'archived_at', x."archived_at", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."updated_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_projects" x
      where x."owner_id" = v_uid
        and (x."tenant_id" = page_ai_projects.tenant or (x."tenant_id" is null and page_ai_projects.tenant is null))
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (x."updated_at" <= (v_after ->> 0)::timestamptz and ((x."updated_at" < (v_after ->> 0)::timestamptz) or (x."updated_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid))))
      order by x."updated_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'name', x."name", 'instructions', x."instructions", 'default_model', x."default_model", 'pinned', x."pinned", 'archived_at', x."archived_at", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_projects" x
      where x."owner_id" = v_uid
        and (x."tenant_id" = page_ai_projects.tenant or (x."tenant_id" is null and page_ai_projects.tenant is null))
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (lower(x."name"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."name") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'name' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'name', x."name", 'instructions', x."instructions", 'default_model', x."default_model", 'pinned', x."pinned", 'archived_at', x."archived_at", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."name"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."ai_projects" x
      where x."owner_id" = v_uid
        and (x."tenant_id" = page_ai_projects.tenant or (x."tenant_id" is null and page_ai_projects.tenant is null))
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_search is null or x."name" ilike v_search)
        and (v_after is null or (lower(x."name") <= (v_after ->> 0)::text and ((lower(x."name") < (v_after ->> 0)::text) or (lower(x."name") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid))))
      order by lower(x."name") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."ai_projects" x
      where x."owner_id" = v_uid
        and (x."tenant_id" = page_ai_projects.tenant or (x."tenant_id" is null and page_ai_projects.tenant is null))
        and (not (v_filters -> 'pinned' is not null and jsonb_typeof(v_filters -> 'pinned') <> 'null' and not (jsonb_typeof(v_filters -> 'pinned') = 'array' and jsonb_array_length(v_filters -> 'pinned') = 0)) or x."pinned"::text = any((case when jsonb_typeof(v_filters -> 'pinned') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'pinned')) else array[v_filters ->> 'pinned'] end)::text[]))
        and (case when (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) then (not (v_filters -> 'archived' is not null and jsonb_typeof(v_filters -> 'archived') <> 'null' and not (jsonb_typeof(v_filters -> 'archived') = 'array' and jsonb_array_length(v_filters -> 'archived') = 0)) or (x."archived_at" is not null)::text = any((case when jsonb_typeof(v_filters -> 'archived') = 'array' then array(select jsonb_array_elements_text(v_filters -> 'archived')) else array[v_filters ->> 'archived'] end)::text[])) else not (x."archived_at" is not null) end)
        and (v_search is null or x."name" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;

revoke execute on function "better_supabase"."page_ai_projects"(uuid, jsonb) from public, anon;

grant execute
  on function "better_supabase"."page_ai_projects"(uuid, jsonb)
  to authenticated, service_role;

-- One of the caller's projects, or null.
create or replace function "better_supabase"."get_ai_project" (
  id uuid
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'owner_id', x."owner_id", 'name', x."name", 'instructions', x."instructions", 'default_model', x."default_model", 'pinned', x."pinned", 'archived_at', x."archived_at", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."ai_projects" x
  where x."id" = get_ai_project.id and x."owner_id" = (select auth.uid())
$$;

revoke execute on function "better_supabase"."get_ai_project"(uuid) from public, anon;

grant execute on function "better_supabase"."get_ai_project"(uuid) to authenticated, service_role;

-- The chats about one record that the caller reads, most recent first, at
-- most size (50 by default, 200 at most). Temporary chats stay out.
create or replace function "better_supabase"."list_ai_chats_for_subject" (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  size         integer default 50
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'organization_id', y."tenant_id", 'owner_id', y."owner_id", 'project_id', y."project_id", 'agent_id', y."agent_id", 'subject_type', y."subject_type", 'subject_id', y."subject_id", 'title', y."title", 'model', y."model", 'visibility', y."visibility", 'mode', y."mode", 'pinned', y."pinned", 'archived_at', y."archived_at", 'is_temporary', y."is_temporary", 'expires_at', y."expires_at", 'current_leaf_id', y."current_leaf_id", 'active_stream_id', y."active_stream_id", 'active_run_id', y."active_run_id", 'last_message_at', y."last_message_at", 'summary', y."summary", 'summary_through_id', y."summary_through_id", 'created_at', y."created_at", 'updated_at', y."updated_at") order by y."last_message_at" desc, y."id" desc), '[]'::jsonb)
  from (
    select * from "better_supabase"."ai_chats" x
    where x."tenant_id" = list_ai_chats_for_subject.tenant
      and x."subject_type" = list_ai_chats_for_subject.subject_type
      and x."subject_id" = list_ai_chats_for_subject.subject_id
      and not x."is_temporary"
      and "better_supabase"."ai_chat_can_read"(x."id")
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(list_ai_chats_for_subject.size, 50), 1), 200)
  ) y;
$$;

revoke execute
  on function "better_supabase"."list_ai_chats_for_subject"(uuid, text, text, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_ai_chats_for_subject"(uuid, text, text, integer)
  to authenticated, service_role;

-- Moves this module's rows from one subject record to another when
-- better_supabase.merge_subject_refs merges them.
create or replace function "better_supabase"."ai_chat_subject_merge" (
  subject_table text,
  keep          text,
  drop          text
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_type text;
  v_keep text := keep;
  v_drop text := drop;
begin
  for v_type in select unnest(case subject_table when 'better_supabase.messages' then array['message'] when 'better_supabase.conversations' then array['conversation'] when 'better_supabase.channels' then array['channel'] when 'better_supabase.companies' then array['company'] when 'better_supabase.people' then array['person'] when 'better_supabase.deals' then array['deal'] when 'better_supabase.courses' then array['course'] when 'better_supabase.posts' then array['post'] when 'better_supabase.activities' then array['activity'] when 'better_supabase.quotes' then array['quote'] when 'better_supabase.work_items' then array['work_item'] when 'better_supabase.work_projects' then array['work_project'] when 'better_supabase.employees' then array['employee'] when 'better_supabase.ledger_accounts' then array['ledger_account'] when 'better_supabase.invoices' then array['invoice'] when 'better_supabase.products' then array['product'] when 'better_supabase.product_variants' then array['product_variant'] when 'better_supabase.rfqs' then array['rfq'] when 'better_supabase.tills' then array['till'] when 'better_supabase.orders' then array['order'] when 'better_supabase.calendar_events' then array['calendar_event'] when 'better_supabase.bookings' then array['booking'] when 'better_supabase.assets' then array['asset'] when 'better_supabase.asset_locations' then array['asset_location'] when 'better_supabase.leases' then array['lease'] when 'better_supabase.rentals' then array['rental'] when 'better_supabase.financing_agreements' then array['financing_agreement'] when 'better_supabase.subscriptions' then array['subscription'] when 'better_supabase.value_wallets' then array['value_wallet'] when 'better_supabase.custom_object_records' then array['custom_object_record'] when 'better_supabase.expense_reports' then array['expense_report'] when 'better_supabase.expense_lines' then array['expense_line'] when 'better_supabase.donation_funds' then array['donation_fund'] when 'better_supabase.warranty_claims' then array['warranty_claim'] when 'better_supabase.work_orders' then array['work_order'] when 'better_supabase.shipments' then array['shipment'] when 'better_supabase.contracts' then array['contract'] when 'better_supabase.controls' then array['control'] when 'better_supabase.compliance_policies' then array['compliance_policy'] when 'better_supabase.qualification_types' then array['qualification_type'] when 'better_supabase.risks' then array['risk'] when 'better_supabase.cases' then array['case'] when 'better_supabase.inspections' then array['inspection'] when 'better_supabase.inspection_programs' then array['inspection_program'] when 'better_supabase.inspection_findings' then array['inspection_finding'] when 'better_supabase.forms' then array['form'] when 'better_supabase.meetings' then array['meeting'] when 'better_supabase.meeting_decisions' then array['meeting_decision'] when 'better_supabase.maintenance_plans' then array['maintenance_plan'] when 'better_supabase.dam_usage_rights' then array['dam_usage_right'] when 'better_supabase.lims_samples' then array['lims_sample'] when 'better_supabase.tax_codes' then array['tax_code'] when 'better_supabase.production_orders' then array['production_order'] when 'better_supabase.work_centers' then array['work_center'] when 'better_supabase.bank_accounts' then array['bank_account'] when 'better_supabase.care_plans' then array['care_plan'] when 'better_supabase.incidents' then array['incident'] when 'better_supabase.advisories' then array['advisory'] when 'better_supabase.advisory_products' then array['advisory_product'] when 'better_supabase.vulnerabilities' then array['vulnerability'] when 'better_supabase.content_entries' then array['content_entry'] when 'better_supabase.documents' then array['document'] when 'public.customers' then array['customer'] when 'better_supabase.drive_nodes' then array['drive_node'] when 'public.organizations' then array['organization'] when 'better_supabase.applications' then array['application'] when 'public.change_requests' then array['change_request'] when 'public.projects' then array['project'] when 'public.tasks' then array['task'] else '{}'::text[] end) loop
    update "better_supabase"."ai_chats" x set "subject_id" = v_keep where x."subject_type" = v_type and x."subject_id" = v_drop;
    if subject_table = 'better_supabase.people' then
      delete from "better_supabase"."ai_chat_participants" x
      where x."contact_id" = v_drop::uuid and exists (
        select 1 from "better_supabase"."ai_chat_participants" y where y."chat_id" = x."chat_id" and y."contact_id" = v_keep::uuid
      );
      update "better_supabase"."ai_chat_participants" x set "contact_id" = v_keep::uuid where x."contact_id" = v_drop::uuid;
    end if;
  end loop;
end;
$$;

revoke execute
  on function "better_supabase"."ai_chat_subject_merge"(text, text, text)
  from public, anon, authenticated;

comment on function "better_supabase"."ai_chat_subject_merge"(text, text, text) is
  'better-supabase:subject-merge';

-- Keeps the summary of a chat's older messages (the service role only).
-- through_message_id is the last message the summary covers; the turns after
-- it send the summary in place of the messages up to it. A null summary clears
-- it. Returns whether the chat changed. The service role holds the tables'
-- grants and passes row level security, so the function runs as the caller.
create or replace function "better_supabase"."set_ai_chat_summary" (
  chat               uuid,
  summary            text,
  through_message_id text
)
  returns boolean
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat "better_supabase"."ai_chats";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server keeps a chat''s summary' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = set_ai_chat_summary.chat for update;
  if not found then
    raise exception 'No chat %', set_ai_chat_summary.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if nullif(set_ai_chat_summary.summary, '') is null then
    update "better_supabase"."ai_chats" x set "summary" = null, "summary_through_id" = null
    where x."id" = v_chat."id" and x."summary" is not null;
    return found;
  end if;
  if set_ai_chat_summary.through_message_id is null or not exists (
    select 1 from "better_supabase"."ai_messages" x
    where x."chat_id" = v_chat."id" and x."id" = set_ai_chat_summary.through_message_id
  ) then
    raise exception 'No message %', set_ai_chat_summary.through_message_id using errcode = 'P0002', hint = 'AI_MESSAGE_NOT_FOUND';
  end if;
  update "better_supabase"."ai_chats" x set "summary" = set_ai_chat_summary.summary, "summary_through_id" = set_ai_chat_summary.through_message_id
  where x."id" = v_chat."id";
  return true;
end;
$$;

revoke execute
  on function "better_supabase"."set_ai_chat_summary"(uuid, text, text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."set_ai_chat_summary"(uuid, text, text) to service_role;

-- Adds someone to a chat, or changes their role: viewer or editor. The
-- chat's owner with 'ai_chat.share', or the service role.
create or replace function "better_supabase"."create_ai_chat_participant" (
  chat             uuid,
  participant      uuid,
  participant_role text  default 'viewer',
  fields           jsonb default '{}'
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat record;
  v_role text := coalesce(create_ai_chat_participant.participant_role, 'viewer');
  v_row "better_supabase"."ai_chat_participants";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."id" as id, x."owner_id" as owner, x."tenant_id" as tenant into v_chat
  from "better_supabase"."ai_chats" x where x."id" = create_ai_chat_participant.chat for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_chat.owner = (select auth.uid()), false)) then
    raise exception 'No chat %', create_ai_chat_participant.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and not coalesce(better_supabase.can('tenant', v_chat.tenant, 'ai_chat.share'), false) then
    raise exception 'You may not share chats here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  if v_role not in ('viewer', 'editor') then
    raise exception 'A participant is a viewer or an editor, not %', v_role using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if create_ai_chat_participant.participant is null or create_ai_chat_participant.participant = v_chat.owner then
    raise exception 'The owner already takes part in chat %', create_ai_chat_participant.chat using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if v_chat.tenant is not null and not coalesce(better_supabase.can_user(create_ai_chat_participant.participant, 'tenant', v_chat.tenant, 'ai_chat.read'), false) then
    raise exception '% can''t read chats in the chat''s organization', create_ai_chat_participant.participant using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  insert into "better_supabase"."ai_chat_participants" ("chat_id", "user_id", "kind", "role", "added_by")
  values (v_chat.id, create_ai_chat_participant.participant, 'user', v_role, auth.uid())
  on conflict ("chat_id", "user_id") where "kind" = 'user' do update set "role" = excluded."role"
  returning * into v_row;
  update "better_supabase"."ai_chats" c set "visibility" = 'shared', "updated_at" = now()
  where c."id" = v_chat.id and c."visibility" = 'private';
  perform "better_supabase"."ai_chat_notify"(v_chat.id, create_ai_chat_participant.participant, 'participant.added', jsonb_build_object('userId', create_ai_chat_participant.participant, 'role', v_role), true);
  return jsonb_build_object('id', v_row."id", 'chat_id', v_row."chat_id", 'user_id', v_row."user_id", 'kind', v_row."kind", 'team_id', v_row."team_id", 'customer_id', v_row."customer_id", 'email', v_row."email", 'contact_id', v_row."contact_id", 'role', v_row."role", 'added_by', v_row."added_by", 'created_at', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."create_ai_chat_participant"(uuid, uuid, text, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."create_ai_chat_participant"(uuid, uuid, text, jsonb)
  to authenticated, service_role;

-- Removes someone from a chat: the chat's owner, the service role, or the
-- participant leaving. Returns whether they took part.
create or replace function "better_supabase"."delete_ai_chat_participant" (
  chat        uuid,
  participant uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_owner uuid;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."owner_id" into v_owner from "better_supabase"."ai_chats" x where x."id" = delete_ai_chat_participant.chat;
  if not found or not (
    coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or coalesce(v_owner = (select auth.uid()), false)
    or coalesce(delete_ai_chat_participant.participant = (select auth.uid()), false)
  ) then
    raise exception 'No chat %', delete_ai_chat_participant.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  delete from "better_supabase"."ai_chat_participants" x
  where x."chat_id" = delete_ai_chat_participant.chat and x."user_id" = delete_ai_chat_participant.participant and x."kind"::text = 'user';
  get diagnostics v_count = row_count;
  if v_count > 0 then
    perform "better_supabase"."ai_chat_notify"(delete_ai_chat_participant.chat, delete_ai_chat_participant.participant, 'participant.removed', jsonb_build_object('userId', delete_ai_chat_participant.participant), true);
  end if;
  return v_count > 0;
end;
$$;

revoke execute
  on function "better_supabase"."delete_ai_chat_participant"(uuid, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."delete_ai_chat_participant"(uuid, uuid)
  to authenticated, service_role;

-- The people who take part in a chat, for anyone who reads it: the owner
-- first (role owner), then the rest oldest first.
create or replace function "better_supabase"."list_ai_chat_participants" (
  chat uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not "better_supabase"."ai_chat_can_read"(list_ai_chat_participants.chat) then
    raise exception 'No chat %', list_ai_chat_participants.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  return (
    select jsonb_build_array(jsonb_build_object('id', null, 'chat_id', c."id", 'user_id', c."owner_id", 'kind', 'user', 'team_id', null, 'customer_id', null, 'email', null, 'role', 'owner', 'added_by', null, 'created_at', c."created_at"))
      || coalesce((
        select jsonb_agg(jsonb_build_object('id', x."id", 'chat_id', x."chat_id", 'user_id', x."user_id", 'kind', x."kind", 'team_id', x."team_id", 'customer_id', x."customer_id", 'email', x."email", 'contact_id', x."contact_id", 'role', x."role", 'added_by', x."added_by", 'created_at', x."created_at") order by x."created_at", x."id")
        from "better_supabase"."ai_chat_participants" x
        where x."chat_id" = list_ai_chat_participants.chat
      ), '[]'::jsonb)
    from "better_supabase"."ai_chats" c where c."id" = list_ai_chat_participants.chat
  );
end;
$$;

revoke execute on function "better_supabase"."list_ai_chat_participants"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_ai_chat_participants"(uuid)
  to authenticated, service_role;

-- Adds a team (every member reads the chat), a customer (a user with guest
-- access to the chat), an external email (reads only through the live link)
-- or a contact (a person of the contacts block, who reads nothing by it)
-- to a chat, or changes its role. party_kind is team, customer,
-- external or contact; party is the team id, the customer's user id, the
-- email or the contact's id. A chat with a team, customer or external email
-- becomes shared.
create or replace function "better_supabase"."create_ai_chat_party" (
  chat             uuid,
  party_kind       text,
  party            text,
  participant_role text default 'viewer'
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat record;
  v_role text := coalesce(create_ai_chat_party.participant_role, 'viewer');
  v_team uuid;
  v_row "better_supabase"."ai_chat_participants";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."id" as id, x."owner_id" as owner, x."tenant_id" as tenant into v_chat
  from "better_supabase"."ai_chats" x where x."id" = create_ai_chat_party.chat for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_chat.owner = (select auth.uid()), false)) then
    raise exception 'No chat %', create_ai_chat_party.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and not coalesce(better_supabase.can('tenant', v_chat.tenant, 'ai_chat.share'), false) then
    raise exception 'You may not share chats here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  if v_role not in ('viewer', 'editor') then
    raise exception 'A participant is a viewer or an editor, not %', v_role using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if create_ai_chat_party.party_kind not in ('team', 'customer', 'external', 'contact') or create_ai_chat_party.party is null then
    raise exception 'A party is a team, a customer, an external email or a contact, not %', create_ai_chat_party.party_kind using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if create_ai_chat_party.party_kind = 'team' then
    v_team := create_ai_chat_party.party::uuid;
    if v_chat.tenant is null then
      raise exception 'A chat outside an organization has no teams' using errcode = '22023', hint = 'AI_CHAT_INVALID';
    end if;
  elsif create_ai_chat_party.party_kind = 'customer' then
    if v_chat.tenant is null then
      raise exception 'A customer needs a chat in an organization' using errcode = '22023', hint = 'AI_CHAT_INVALID';
    end if;
    if create_ai_chat_party.party::uuid = v_chat.owner then
      raise exception 'The owner already takes part in chat %', create_ai_chat_party.chat using errcode = '22023', hint = 'AI_CHAT_INVALID';
    end if;
  elsif create_ai_chat_party.party_kind = 'contact' then
    if v_chat.tenant is null or not exists (
      select 1 from "better_supabase"."people" c
      where c."id" = create_ai_chat_party.party::uuid
        and c."tenant_id" = v_chat.tenant
    ) then
      raise exception 'No contact % in the chat''s organization', create_ai_chat_party.party using errcode = 'P0002', hint = 'AI_CHAT_CONTACT_NOT_FOUND';
    end if;
  elsif create_ai_chat_party.party !~* '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception '% is not an email address', create_ai_chat_party.party using errcode = '22023', hint = 'AI_CHAT_INVALID';
  end if;
  if create_ai_chat_party.party_kind = 'team' then
    insert into "better_supabase"."ai_chat_participants" ("chat_id", "kind", "team_id", "role", "added_by")
    values (v_chat.id, 'team', create_ai_chat_party.party::uuid, v_role, auth.uid())
    on conflict ("chat_id", "team_id") where "kind" = 'team' do update set "role" = excluded."role"
    returning * into v_row;
  elsif create_ai_chat_party.party_kind = 'customer' then
    insert into "better_supabase"."ai_chat_participants" ("chat_id", "kind", "customer_id", "role", "added_by")
    values (v_chat.id, 'customer', create_ai_chat_party.party::uuid, v_role, auth.uid())
    on conflict ("chat_id", "customer_id") where "kind" = 'customer' do update set "role" = excluded."role"
    returning * into v_row;
  elsif create_ai_chat_party.party_kind = 'external' then
    insert into "better_supabase"."ai_chat_participants" ("chat_id", "kind", "email", "role", "added_by")
    values (v_chat.id, 'external', lower(btrim(create_ai_chat_party.party)), v_role, auth.uid())
    on conflict ("chat_id", lower("email")) where "kind" = 'external' do update set "role" = excluded."role"
    returning * into v_row;
  elsif create_ai_chat_party.party_kind = 'contact' then
    insert into "better_supabase"."ai_chat_participants" ("chat_id", "kind", "contact_id", "role", "added_by")
    values (v_chat.id, 'contact', create_ai_chat_party.party::uuid, v_role, auth.uid())
    on conflict ("chat_id", "contact_id") where "kind" = 'contact' do update set "role" = excluded."role"
    returning * into v_row;
  end if;
  if create_ai_chat_party.party_kind <> 'contact' then
    update "better_supabase"."ai_chats" c set "visibility" = 'shared', "updated_at" = now()
  where c."id" = v_chat.id and c."visibility" = 'private';
  end if;
  perform "better_supabase"."ai_chat_notify"(v_chat.id, v_chat.owner, 'participant.added', jsonb_build_object('kind', create_ai_chat_party.party_kind, 'role', v_role), true);
  return jsonb_build_object('id', v_row."id", 'chat_id', v_row."chat_id", 'user_id', v_row."user_id", 'kind', v_row."kind", 'team_id', v_row."team_id", 'customer_id', v_row."customer_id", 'email', v_row."email", 'contact_id', v_row."contact_id", 'role', v_row."role", 'added_by', v_row."added_by", 'created_at', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."create_ai_chat_party"(uuid, text, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."create_ai_chat_party"(uuid, text, text, text)
  to authenticated, service_role;

-- Removes a team, customer or external email from a chat: its owner or the
-- service role. Returns whether the party took part.
create or replace function "better_supabase"."delete_ai_chat_party" (
  chat       uuid,
  party_kind text,
  party      text
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat record;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."id" as id, x."owner_id" as owner, x."tenant_id" as tenant into v_chat
  from "better_supabase"."ai_chats" x where x."id" = delete_ai_chat_party.chat for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_chat.owner = (select auth.uid()), false)) then
    raise exception 'No chat %', delete_ai_chat_party.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  delete from "better_supabase"."ai_chat_participants" x
  where x."chat_id" = v_chat.id and x."kind"::text = delete_ai_chat_party.party_kind
    and ((delete_ai_chat_party.party_kind = 'team' and x."team_id" = delete_ai_chat_party.party::uuid) or (delete_ai_chat_party.party_kind = 'customer' and x."customer_id" = delete_ai_chat_party.party::uuid) or (delete_ai_chat_party.party_kind = 'external' and lower(x."email") = lower(btrim(delete_ai_chat_party.party))) or (delete_ai_chat_party.party_kind = 'contact' and x."contact_id" = delete_ai_chat_party.party::uuid));
  get diagnostics v_count = row_count;
  if v_count > 0 then
    perform "better_supabase"."ai_chat_notify"(v_chat.id, v_chat.owner, 'participant.removed', jsonb_build_object('kind', delete_ai_chat_party.party_kind), true);
  end if;
  return v_count > 0;
end;
$$;

revoke execute
  on function "better_supabase"."delete_ai_chat_party"(uuid, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."delete_ai_chat_party"(uuid, text, text)
  to authenticated, service_role;

-- For each chat the caller reads: its people with the owner first, how many
-- teams take part and whether it has a live link.
create or replace function "better_supabase"."ai_chat_share_summaries" (
  chats uuid[]
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'chat_id', x."id",
    'users', (
      select coalesce(jsonb_agg(jsonb_build_object('user_id', u.id, 'role', u.role) order by u.ord), '[]'::jsonb)
      from (
        select c."owner_id" as id, 'owner' as role, 0 as ord from "better_supabase"."ai_chats" c where c."id" = x."id"
        union all
        select pa."user_id", pa."role"::text, 1 from "better_supabase"."ai_chat_participants" pa
        where pa."chat_id" = x."id" and pa."kind"::text = 'user'
      ) u
    ),
    'team_count', (select count(*) from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = x."id" and pa."kind"::text = 'team'),
    'has_link', exists (select 1 from "better_supabase"."ai_chat_links" l where l."chat_id" = x."id")
  )), '[]'::jsonb)
  from "better_supabase"."ai_chats" x
  where x."id" = any (coalesce(ai_chat_share_summaries.chats, '{}'::uuid[]))
    and "better_supabase"."ai_chat_can_read"(x."id");
$$;

revoke execute on function "better_supabase"."ai_chat_share_summaries"(uuid[]) from public, anon;

grant execute
  on function "better_supabase"."ai_chat_share_summaries"(uuid[])
  to authenticated, service_role;

-- The live link of a chat: its owner, or the service role, creates it once
-- and gets { chat_id, token } again on every call. Anyone holding the token
-- reads the chat's active branch through get_ai_chat_by_link. The chat
-- becomes shared; making it private again turns the link off.
create or replace function "better_supabase"."create_ai_chat_link" (
  chat uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat record;
  v_salt text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."id" as id, x."owner_id" as owner, x."tenant_id" as tenant into v_chat
  from "better_supabase"."ai_chats" x where x."id" = create_ai_chat_link.chat for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_chat.owner = (select auth.uid()), false)) then
    raise exception 'No chat %', create_ai_chat_link.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and not coalesce(better_supabase.can('tenant', v_chat.tenant, 'ai_chat.share'), false) then
    raise exception 'You may not share chats here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  insert into "better_supabase"."ai_chat_links" ("chat_id", "salt", "created_by")
  values (v_chat.id, encode(extensions.gen_random_bytes(16), 'hex'), coalesce(auth.uid(), v_chat.owner))
  on conflict ("chat_id") do nothing;
  select l."salt" into v_salt from "better_supabase"."ai_chat_links" l where l."chat_id" = v_chat.id;
  update "better_supabase"."ai_chats" c set "visibility" = 'shared', "updated_at" = now()
  where c."id" = v_chat.id and c."visibility" = 'private';
  return jsonb_build_object('chat_id', v_chat.id, 'token', v_chat.id::text || '.' || encode(extensions.digest(convert_to(v_salt || v_chat.id::text, 'utf8'), 'sha256'), 'hex'));
end;
$$;

revoke execute on function "better_supabase"."create_ai_chat_link"(uuid) from public, anon;

grant execute
  on function "better_supabase"."create_ai_chat_link"(uuid)
  to authenticated, service_role;

-- Gives the link a new salt, so every token handed out before fails, and
-- returns the new one.
create or replace function "better_supabase"."rotate_ai_chat_link" (
  chat uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat record;
  v_salt text := encode(extensions.gen_random_bytes(16), 'hex');
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."id" as id, x."owner_id" as owner, x."tenant_id" as tenant into v_chat
  from "better_supabase"."ai_chats" x where x."id" = rotate_ai_chat_link.chat for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_chat.owner = (select auth.uid()), false)) then
    raise exception 'No chat %', rotate_ai_chat_link.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and not coalesce(better_supabase.can('tenant', v_chat.tenant, 'ai_chat.share'), false) then
    raise exception 'You may not share chats here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  update "better_supabase"."ai_chat_links" l set "salt" = v_salt, "rotated_at" = now()
  where l."chat_id" = v_chat.id;
  if not found then
    raise exception 'Chat % has no link', v_chat.id using errcode = 'P0002', hint = 'AI_CHAT_NO_LINK';
  end if;
  return jsonb_build_object('chat_id', v_chat.id, 'token', v_chat.id::text || '.' || encode(extensions.digest(convert_to(v_salt || v_chat.id::text, 'utf8'), 'sha256'), 'hex'));
end;
$$;

revoke execute on function "better_supabase"."rotate_ai_chat_link"(uuid) from public, anon;

grant execute
  on function "better_supabase"."rotate_ai_chat_link"(uuid)
  to authenticated, service_role;

-- Removes the link. Returns whether the chat had one.
create or replace function "better_supabase"."revoke_ai_chat_link" (
  chat uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat record;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."id" as id, x."owner_id" as owner, x."tenant_id" as tenant into v_chat
  from "better_supabase"."ai_chats" x where x."id" = revoke_ai_chat_link.chat for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_chat.owner = (select auth.uid()), false)) then
    raise exception 'No chat %', revoke_ai_chat_link.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  delete from "better_supabase"."ai_chat_links" l where l."chat_id" = v_chat.id;
  return found;
end;
$$;

revoke execute on function "better_supabase"."revoke_ai_chat_link"(uuid) from public, anon;

grant execute
  on function "better_supabase"."revoke_ai_chat_link"(uuid)
  to authenticated, service_role;

-- The chat and its active branch for a live link token, for anyone holding
-- it: { chat, leaf_id, messages }, or null when the token is unknown, was
-- rotated or revoked, or the chat is private again.
create or replace function "better_supabase"."get_ai_chat_by_link" (
  token text
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat "better_supabase"."ai_chats";
  v_id uuid;
  v_salt text;
begin
  if get_ai_chat_by_link.token is null or get_ai_chat_by_link.token !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.[0-9a-f]{64}$' then
    return null;
  end if;
  v_id := split_part(get_ai_chat_by_link.token, '.', 1)::uuid;
  select l."salt" into v_salt from "better_supabase"."ai_chat_links" l where l."chat_id" = v_id;
  if not found
    or v_id::text || '.' || encode(extensions.digest(convert_to(v_salt || v_id::text, 'utf8'), 'sha256'), 'hex') <> get_ai_chat_by_link.token then
    return null;
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = v_id and x."visibility" <> 'private';
  if not found then
    return null;
  end if;
  return jsonb_build_object(
    'chat', jsonb_build_object('id', v_chat."id", 'title', v_chat."title", 'model', v_chat."model", 'mode', v_chat."mode", 'created_at', v_chat."created_at"),
    'leaf_id', v_chat."current_leaf_id",
    'messages', case when v_chat."current_leaf_id" is null then '[]'::jsonb else "better_supabase"."ai_message_path_of"(v_chat."id", v_chat."current_leaf_id", false) end
  );
end;
$$;

revoke execute on function "better_supabase"."get_ai_chat_by_link"(text) from public;

grant execute
  on function "better_supabase"."get_ai_chat_by_link"(text)
  to anon, authenticated, service_role;

-- The branch that ends at leaf, root first, with each message's place among
-- its siblings (sibling_index of sibling_count) for the "2 / 3" arrows. No
-- permission check: callers check first.
create or replace function "better_supabase"."ai_message_path_of" (
  chat           uuid,
  leaf           text,
  include_native boolean
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  with recursive up as (
    select x.*, 0 as depth from "better_supabase"."ai_messages" x
    where x."chat_id" = ai_message_path_of.chat and x."id" = ai_message_path_of.leaf
    union all
    select x.*, up.depth + 1 from "better_supabase"."ai_messages" x
    join up on x."chat_id" = up."chat_id" and x."id" = up."parent_id"
    where up.depth < 10000
  )
  select coalesce(jsonb_agg(
    jsonb_build_object('id', up."id", 'parent_id', up."parent_id", 'author_id', up."author_id", 'role', up."role", 'parts', up."parts", 'metadata', up."metadata", 'format', up."format", 'native', case when ai_message_path_of.include_native then (up."native")::text end, 'model', up."model", 'status', up."status", 'created_at', up."created_at") || jsonb_build_object(
      'sibling_count', (select count(*) from "better_supabase"."ai_messages" sb where sb."chat_id" = up."chat_id" and sb."parent_id" is not distinct from up."parent_id"),
      'sibling_index', (select count(*) from "better_supabase"."ai_messages" sb where sb."chat_id" = up."chat_id" and sb."parent_id" is not distinct from up."parent_id" and sb."seq" < up."seq")
    )
    order by up.depth desc
  ), '[]'::jsonb)
  from up;
$$;

revoke execute
  on function "better_supabase"."ai_message_path_of"(uuid, text, boolean)
  from public, anon, authenticated;

-- The branch the chat shows (or the one ending at leaf), root first.
create or replace function "better_supabase"."ai_message_path" (
  chat           uuid,
  leaf           text    default null,
  include_native boolean default false
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_leaf text;
begin
  if not "better_supabase"."ai_chat_can_read"(ai_message_path.chat) then
    raise exception 'No chat %', ai_message_path.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  select coalesce(ai_message_path.leaf, x."current_leaf_id"::text) into v_leaf from "better_supabase"."ai_chats" x where x."id" = ai_message_path.chat;
  if v_leaf is null then
    return '[]'::jsonb;
  end if;
  return "better_supabase"."ai_message_path_of"(ai_message_path.chat, v_leaf, coalesce(ai_message_path.include_native, false));
end;
$$;

revoke execute
  on function "better_supabase"."ai_message_path"(uuid, text, boolean)
  from public, anon;

grant execute
  on function "better_supabase"."ai_message_path"(uuid, text, boolean)
  to authenticated, service_role;

-- The versions of a message (same parent), oldest first.
create or replace function "better_supabase"."ai_message_siblings" (
  chat       uuid,
  message_id text
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_parent text;
begin
  if not "better_supabase"."ai_chat_can_read"(ai_message_siblings.chat) then
    raise exception 'No chat %', ai_message_siblings.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  select x."parent_id" into v_parent from "better_supabase"."ai_messages" x
  where x."chat_id" = ai_message_siblings.chat and x."id" = ai_message_siblings.message_id;
  if not found then
    raise exception 'No message %', ai_message_siblings.message_id using errcode = 'P0002', hint = 'AI_MESSAGE_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'role', x."role", 'created_at', x."created_at") order by x."seq"), '[]'::jsonb)
    from "better_supabase"."ai_messages" x
    where x."chat_id" = ai_message_siblings.chat and x."parent_id" is not distinct from v_parent
  );
end;
$$;

revoke execute on function "better_supabase"."ai_message_siblings"(uuid, text) from public, anon;

grant execute
  on function "better_supabase"."ai_message_siblings"(uuid, text)
  to authenticated, service_role;

-- Shows the branch through message_id: the chat's leaf becomes the newest
-- descendant of message_id, following the latest child at each turn.
create or replace function "better_supabase"."switch_ai_branch" (
  chat       uuid,
  message_id text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_chat "better_supabase"."ai_chats";
  v_leaf text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = switch_ai_branch.chat for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_chat."owner_id" = (select auth.uid()), false) or (v_chat."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = v_chat."id" and pa."role"::text in ('editor') and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (v_chat."tenant_id" is null or v_chat."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((v_chat."tenant_id")::text, ('ai-chat')::text, (v_chat."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)))))) then
    raise exception 'No chat %', switch_ai_branch.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if not exists (select 1 from "better_supabase"."ai_messages" x where x."chat_id" = switch_ai_branch.chat and x."id" = switch_ai_branch.message_id) then
    raise exception 'No message %', switch_ai_branch.message_id using errcode = 'P0002', hint = 'AI_MESSAGE_NOT_FOUND';
  end if;
  with recursive down as (
    select switch_ai_branch.message_id as id, 0 as depth
    union all
    select (
      select c."id" from "better_supabase"."ai_messages" c
      where c."chat_id" = switch_ai_branch.chat and c."parent_id" = down.id
      order by c."seq" desc limit 1
    ), down.depth + 1
    from down
    where down.id is not null and down.depth < 10000
  )
  select d.id into v_leaf from down d where d.id is not null order by d.depth desc limit 1;
  update "better_supabase"."ai_chats" x set "current_leaf_id" = v_leaf, "updated_at" = now() where x."id" = switch_ai_branch.chat;
  perform "better_supabase"."ai_chat_notify"(switch_ai_branch.chat, null, 'leaf.changed', jsonb_build_object('leafId', v_leaf), false);
  return jsonb_build_object('leaf_id', v_leaf);
end;
$$;

revoke execute on function "better_supabase"."switch_ai_branch"(uuid, text) from public, anon;

grant execute
  on function "better_supabase"."switch_ai_branch"(uuid, text)
  to authenticated, service_role;

-- Stores the user's message. trigger 'submit-message' appends message under
-- the chat's leaf, or, with message_id, as a new version of that message.
-- The id is the client's, so a retry with the same parts is a no-op; the
-- same id with other parts is an edit and gets a fresh id. trigger
-- 'regenerate-message' stores nothing and moves the leaf to the user
-- message whose reply is regenerated. Returns { message_id, parent_id,
-- created }; the reply goes under message_id (or parent_id on regenerate).
create or replace function "better_supabase"."append_ai_user_message" (
  chat       uuid,
  message    jsonb,
  trigger    text  default 'submit-message',
  message_id text  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat "better_supabase"."ai_chats";
  v_existing "better_supabase"."ai_messages";
  v_id text;
  v_parent text;
  v_target text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = append_ai_user_message.chat for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_chat."owner_id" = (select auth.uid()), false) or (v_chat."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = v_chat."id" and pa."role"::text in ('editor') and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (v_chat."tenant_id" is null or v_chat."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((v_chat."tenant_id")::text, ('ai-chat')::text, (v_chat."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)))))) then
    raise exception 'No chat %', append_ai_user_message.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if coalesce(append_ai_user_message.trigger, 'submit-message') = 'regenerate-message' then
    v_target := coalesce(append_ai_user_message.message_id, v_chat."current_leaf_id");
    select * into v_existing from "better_supabase"."ai_messages" x where x."chat_id" = v_chat."id" and x."id" = v_target;
    if not found then
      raise exception 'No message % to regenerate', v_target using errcode = 'P0002', hint = 'AI_MESSAGE_NOT_FOUND';
    end if;
    v_parent := case when v_existing."role" = 'user' then v_existing."id" else v_existing."parent_id" end;
    update "better_supabase"."ai_chats" x set "current_leaf_id" = v_parent, "updated_at" = now() where x."id" = v_chat."id";
    perform "better_supabase"."ai_chat_notify"(v_chat."id", null, 'leaf.changed', jsonb_build_object('leafId', v_parent), false);
    return jsonb_build_object('message_id', v_parent, 'parent_id', v_parent, 'created', false);
  elsif append_ai_user_message.trigger <> 'submit-message' then
    raise exception 'Unknown trigger %', append_ai_user_message.trigger using errcode = '22023', hint = 'AI_MESSAGE_INVALID';
  end if;
  if jsonb_typeof(append_ai_user_message.message) is distinct from 'object'
    or append_ai_user_message.message ->> 'role' is distinct from 'user'
    or nullif(append_ai_user_message.message ->> 'id', '') is null
    or jsonb_typeof(append_ai_user_message.message -> 'parts') is distinct from 'array' then
    raise exception 'A user message needs an id, role user and parts' using errcode = '22023', hint = 'AI_MESSAGE_INVALID';
  end if;
  v_id := append_ai_user_message.message ->> 'id';
  select * into v_existing from "better_supabase"."ai_messages" x where x."chat_id" = v_chat."id" and x."id" = v_id;
  if found then
    if v_existing."parts" = append_ai_user_message.message -> 'parts' then
      return jsonb_build_object('message_id', v_id, 'parent_id', v_existing."parent_id", 'created', false);
    end if;
    v_parent := v_existing."parent_id";
    v_id := gen_random_uuid()::text;
  elsif append_ai_user_message.message_id is not null then
    select x."parent_id" into v_parent from "better_supabase"."ai_messages" x
    where x."chat_id" = v_chat."id" and x."id" = append_ai_user_message.message_id;
    if not found then
      raise exception 'No message %', append_ai_user_message.message_id using errcode = 'P0002', hint = 'AI_MESSAGE_NOT_FOUND';
    end if;
  else
    v_parent := v_chat."current_leaf_id";
  end if;
  insert into "better_supabase"."ai_messages" ("chat_id", "id", "parent_id", "owner_id", "author_id", "role", "parts", "metadata")
  values (
    v_chat."id", v_id, v_parent, v_chat."owner_id", auth.uid(), 'user', append_ai_user_message.message -> 'parts',
    case when jsonb_typeof(append_ai_user_message.message -> 'metadata') = 'object' then append_ai_user_message.message -> 'metadata' else '{}'::jsonb end
  );
  update "better_supabase"."ai_chats" x set "current_leaf_id" = v_id, "last_message_at" = clock_timestamp(), "updated_at" = now() where x."id" = v_chat."id";
  perform "better_supabase"."ai_chat_notify"(v_chat."id", v_chat."owner_id", 'message.saved', jsonb_build_object('messageId', v_id), not v_chat."is_temporary");
  return jsonb_build_object('message_id', v_id, 'parent_id', v_parent, 'created', true);
end;
$$;

revoke execute
  on function "better_supabase"."append_ai_user_message"(uuid, jsonb, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."append_ai_user_message"(uuid, jsonb, text, text)
  to authenticated, service_role;

-- Stores a reply under parent_id (the service role only): an upsert by id, so
-- the server saves once at the end and again after a resumed stream. Copies
-- source parts to "better_supabase"."ai_message_sources", leaving out a source whose URL is not http or
-- https, and moves the leaf to the reply.
-- native is json: it is stored as sent, in the key order of the model's output.

create or replace function "better_supabase"."upsert_ai_assistant_message" (
  chat      uuid,
  message   jsonb,
  parent_id text,
  status    text  default 'complete',
  model     text  default null,
  format    text  default 'canonical',
  native    json  default null,
  run       uuid  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat "better_supabase"."ai_chats";
  v_id text;
  v_role text := coalesce(upsert_ai_assistant_message.message ->> 'role', 'assistant');
  v_status text := coalesce(upsert_ai_assistant_message.status, 'complete');
  v_created boolean;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server saves replies' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = upsert_ai_assistant_message.chat for update;
  if not found then
    raise exception 'No chat %', upsert_ai_assistant_message.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if nullif(upsert_ai_assistant_message.message ->> 'id', '') is null or v_role = 'user'
    or jsonb_typeof(upsert_ai_assistant_message.message -> 'parts') is distinct from 'array' then
    raise exception 'A reply needs an id, a role other than user and parts' using errcode = '22023', hint = 'AI_MESSAGE_INVALID';
  end if;
  v_id := upsert_ai_assistant_message.message ->> 'id';
  if upsert_ai_assistant_message.parent_id is not null and not exists (
    select 1 from "better_supabase"."ai_messages" x where x."chat_id" = v_chat."id" and x."id" = upsert_ai_assistant_message.parent_id
  ) then
    raise exception 'No message %', upsert_ai_assistant_message.parent_id using errcode = 'P0002', hint = 'AI_MESSAGE_NOT_FOUND';
  end if;
  insert into "better_supabase"."ai_messages" ("chat_id", "id", "parent_id", "owner_id", "role", "parts", "metadata", "format", "native", "model", "status")
  values (
    v_chat."id", v_id, upsert_ai_assistant_message.parent_id, v_chat."owner_id", v_role,
    upsert_ai_assistant_message.message -> 'parts',
    case when jsonb_typeof(upsert_ai_assistant_message.message -> 'metadata') = 'object' then upsert_ai_assistant_message.message -> 'metadata' else '{}'::jsonb end,
    coalesce(upsert_ai_assistant_message.format, 'canonical'), upsert_ai_assistant_message.native,
    upsert_ai_assistant_message.model, v_status
  )
  on conflict ("chat_id", "id") do update set
    "parts" = excluded."parts",
    "metadata" = excluded."metadata",
    "format" = excluded."format",
    "native" = excluded."native",
    "model" = coalesce(excluded."model", "better_supabase"."ai_messages"."model"),
    "status" = excluded."status"
  returning (xmax = 0) into v_created;
  delete from "better_supabase"."ai_message_sources" x where x."chat_id" = v_chat."id" and x."message_id" = v_id;
  insert into "better_supabase"."ai_message_sources" ("chat_id", "message_id", "source_id", "source_type", "url", "title", "provider_metadata")
  select distinct on (coalesce(e ->> 'id', e ->> 'sourceId')) v_chat."id", v_id, coalesce(e ->> 'id', e ->> 'sourceId'), case e ->> 'type' when 'source-url' then 'url' when 'source-document' then 'document' else coalesce(e ->> 'sourceType', 'url') end, e ->> 'url', e ->> 'title', e -> 'providerMetadata'
  from jsonb_array_elements(upsert_ai_assistant_message.message -> 'parts') e
  where e ->> 'type' in ('source', 'source-url', 'source-document') and nullif(coalesce(e ->> 'id', e ->> 'sourceId'), '') is not null and case e ->> 'type' when 'source-url' then 'url' when 'source-document' then 'document' else coalesce(e ->> 'sourceType', 'url') end in ('url', 'document')
    and (e ->> 'url' ~* '^https?://' or (e ->> 'url' is null and case e ->> 'type' when 'source-url' then 'url' when 'source-document' then 'document' else coalesce(e ->> 'sourceType', 'url') end = 'document'))
  order by coalesce(e ->> 'id', e ->> 'sourceId');
  update "better_supabase"."ai_chats" x set "current_leaf_id" = v_id, "last_message_at" = clock_timestamp(), "updated_at" = now() where x."id" = v_chat."id";
  if upsert_ai_assistant_message.run is not null then
    update "better_supabase"."ai_runs" x set "assistant_message_id" = v_id where x."id" = upsert_ai_assistant_message.run and x."chat_id" = v_chat."id";
  end if;
  if v_status = 'complete' then
    perform "better_supabase".emit_event('ai_chat_message.completed', jsonb_build_object('chatId', v_chat."id", 'messageId', v_id, 'organizationId', v_chat."tenant_id"::text, 'ownerId', v_chat."owner_id", 'model', coalesce(upsert_ai_assistant_message.model, v_chat."model"), 'status', v_status), 'ai-chats/' || v_chat."id"::text, (v_chat."tenant_id")::text, 'ai_chat_message.completed:' || v_chat."id"::text || ':' || v_id, 'better-supabase/ai-chat');
  end if;
  perform "better_supabase"."ai_chat_notify"(v_chat."id", v_chat."owner_id", 'message.saved', jsonb_build_object('messageId', v_id), not v_chat."is_temporary");
  return jsonb_build_object('message_id', v_id, 'parent_id', upsert_ai_assistant_message.parent_id, 'created', v_created);
end;
$$;

revoke execute
  on function
    "better_supabase"."upsert_ai_assistant_message"(uuid, jsonb, text, text, text, text, json, uuid)
  from public, anon, authenticated;

grant execute
  on function
    "better_supabase"."upsert_ai_assistant_message"(uuid, jsonb, text, text, text, text, json, uuid)
  to service_role;

-- Claims the reply stream of a chat: an atomic compare-and-set on the chat
-- row. claim_ai_chat_stream and the approval continuation call it after their
-- own checks. A live claim of another stream is refused; one whose run ended,
-- whose stream closed or that is older than 10 minutes is taken over.
-- A second claim of the stream that holds the chat answers the first and
-- records external_run_id when the run has none, so a durable engine can
-- claim from inside its run; stop_requested says a stop was asked for before
-- that claim. A takeover of a run that had not ended cancels
-- that run's stream and returns the run as displaced, so the server can end
-- its writer. It runs as its caller, which is one of this block's definer
-- functions.
create or replace function "better_supabase"."ai_chat_claim_stream" (
  chat            uuid,
  stream          text,
  model           text default null,
  message_id      text default null,
  engine          text default 'ai-sdk',
  external_run_id text default null
)
  returns jsonb
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat "better_supabase"."ai_chats";
  v_run "better_supabase"."ai_runs";
  v_run_id uuid;
  v_displaced jsonb;
begin
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = ai_chat_claim_stream.chat for update;
  if not found then
    raise exception 'No chat %', ai_chat_claim_stream.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if v_chat."active_stream_id" is not null then
    select * into v_run from "better_supabase"."ai_runs" x where x."id" = v_chat."active_run_id";
    if v_chat."active_stream_id" = ai_chat_claim_stream.stream then
      if ai_chat_claim_stream.external_run_id is not null then
        update "better_supabase"."ai_runs" x set "external_run_id" = ai_chat_claim_stream.external_run_id
        where x."id" = v_chat."active_run_id" and x."external_run_id" is null;
      end if;
      return jsonb_build_object('claimed', true, 'stream_id', v_chat."active_stream_id", 'run_id', v_chat."active_run_id")
        || case when v_run."status" = 'cancel_requested' then jsonb_build_object('stop_requested', true) else '{}'::jsonb end;
    end if;
    if v_run."id" is not null
      and v_run."status" in ('queued', 'running', 'cancel_requested')
      and v_run."started_at" > now() - interval '10 minutes'
      and not exists (
        select 1 from "better_supabase"."streams" so
        where so."id" = v_chat."active_stream_id" and so."closed_at" is not null
      ) then
      return jsonb_build_object('claimed', false, 'stream_id', v_chat."active_stream_id", 'run_id', v_chat."active_run_id");
    end if;
    update "better_supabase"."ai_runs" x set "status" = 'cancelled', "ended_at" = now()
    where x."id" = v_chat."active_run_id" and x."ended_at" is null;
    if found then
      v_displaced := jsonb_build_object('run_id', v_run."id", 'stream_id', v_chat."active_stream_id", 'engine', v_run."engine", 'external_run_id', v_run."external_run_id");
      perform "better_supabase"."stream_cancel"(v_chat."active_stream_id");
    end if;
  end if;
  insert into "better_supabase"."ai_runs" ("tenant_id", "chat_id", "owner_id", "assistant_message_id", "stream_id", "engine", "external_run_id", "model")
  values (v_chat."tenant_id", v_chat."id", v_chat."owner_id", ai_chat_claim_stream.message_id, ai_chat_claim_stream.stream, coalesce(ai_chat_claim_stream.engine, 'ai-sdk'), ai_chat_claim_stream.external_run_id, coalesce(ai_chat_claim_stream.model, v_chat."model"))
  returning "id" into v_run_id;
  update "better_supabase"."ai_chats" x set "active_stream_id" = ai_chat_claim_stream.stream, "active_run_id" = v_run_id, "updated_at" = now()
  where x."id" = v_chat."id";
  perform "better_supabase"."ai_chat_notify"(v_chat."id", null, 'stream.started', jsonb_build_object('streamId', ai_chat_claim_stream.stream, 'runId', v_run_id), false);
  return jsonb_build_object('claimed', true, 'stream_id', ai_chat_claim_stream.stream, 'run_id', v_run_id)
    || case when v_displaced is null then '{}'::jsonb else jsonb_build_object('displaced', v_displaced) end;
end;
$$;

revoke execute
  on function "better_supabase"."ai_chat_claim_stream"(uuid, text, text, text, text, text)
  from public, anon, authenticated;

-- Claims the reply stream of a chat (the service role only). Returns
-- { claimed, stream_id, run_id } and, when the claim took over from a run that
-- had not ended, displaced: { run_id, stream_id, engine, external_run_id }.
-- external_run_id is the durable engine's own run id, such as a Workflow
-- SDK run, so stop and resume can reach that run.

create or replace function "better_supabase"."claim_ai_chat_stream" (
  chat            uuid,
  stream          text,
  model           text default null,
  message_id      text default null,
  engine          text default 'ai-sdk',
  external_run_id text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server saves replies' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  return "better_supabase"."ai_chat_claim_stream"(claim_ai_chat_stream.chat, claim_ai_chat_stream.stream, claim_ai_chat_stream.model, claim_ai_chat_stream.message_id, claim_ai_chat_stream.engine, claim_ai_chat_stream.external_run_id);
end;
$$;

revoke execute
  on function "better_supabase"."claim_ai_chat_stream"(uuid, text, text, text, text, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."claim_ai_chat_stream"(uuid, text, text, text, text, text)
  to service_role;

-- Ends the claim when the stream finished (the service role only) and
-- records the run's status, usage, gateway generation id and cost. The typed
-- columns (provider, response_model, finish_reason and the token counts) are
-- copied from the usage keys of the same names.
create or replace function "better_supabase"."release_ai_chat_stream" (
  chat           uuid,
  stream         text,
  status         text   default 'completed',
  usage          jsonb  default null,
  generation_id  text   default null,
  error          text   default null,
  cost_micro_usd bigint default null
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_status text := coalesce(release_ai_chat_stream.status, 'completed');
  v_found boolean := false;
  v_run uuid;
  v_usage jsonb;
  v_owner uuid;
  v_tenant uuid;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server saves replies' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  if v_status not in ('completed', 'failed', 'cancelled') then
    raise exception 'A run ends completed, failed or cancelled, not %', v_status using errcode = '22023', hint = 'AI_RUN_INVALID';
  end if;
  update "better_supabase"."ai_runs" x set
    "status" = v_status,
    "usage" = coalesce(release_ai_chat_stream.usage, x."usage"),
    "provider_generation_id" = coalesce(release_ai_chat_stream.generation_id, x."provider_generation_id"),
    "error" = release_ai_chat_stream.error,
    "cost_micro_usd" = coalesce(release_ai_chat_stream.cost_micro_usd, x."cost_micro_usd"),
    "input_tokens" = coalesce(case when jsonb_typeof(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) -> 'inputTokens') = 'number' then greatest(round((coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'inputTokens')::numeric), 0)::bigint end, x."input_tokens"),
    "output_tokens" = coalesce(case when jsonb_typeof(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) -> 'outputTokens') = 'number' then greatest(round((coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'outputTokens')::numeric), 0)::bigint end, x."output_tokens"),
    "cache_read_tokens" = coalesce(case when jsonb_typeof(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) -> 'cacheReadTokens') = 'number' then greatest(round((coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'cacheReadTokens')::numeric), 0)::bigint end, x."cache_read_tokens"),
    "cache_write_tokens" = coalesce(case when jsonb_typeof(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) -> 'cacheWriteTokens') = 'number' then greatest(round((coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'cacheWriteTokens')::numeric), 0)::bigint end, x."cache_write_tokens"),
    "reasoning_tokens" = coalesce(case when jsonb_typeof(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) -> 'reasoningTokens') = 'number' then greatest(round((coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'reasoningTokens')::numeric), 0)::bigint end, x."reasoning_tokens"),
    "provider" = coalesce(case when jsonb_typeof(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) -> 'provider') = 'string' and length(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'provider') between 1 and 200 then coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'provider' end, x."provider"),
    "response_model" = coalesce(case when jsonb_typeof(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) -> 'responseModel') = 'string' and length(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'responseModel') between 1 and 200 then coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'responseModel' end, x."response_model"),
    "finish_reason" = coalesce(case when jsonb_typeof(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) -> 'finishReason') = 'string' and length(coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'finishReason') between 1 and 200 then coalesce(release_ai_chat_stream.usage, '{}'::jsonb) ->> 'finishReason' end, x."finish_reason"),
    "ended_at" = coalesce(x."ended_at", now())
  where x."chat_id" = release_ai_chat_stream.chat and x."stream_id" = release_ai_chat_stream.stream
  returning x."id", x."usage", x."owner_id" into v_run, v_usage, v_owner;
  if v_run is not null then
    select x."tenant_id" into v_tenant from "better_supabase"."ai_chats" x where x."id" = release_ai_chat_stream.chat;
    if v_tenant is not null and jsonb_typeof(v_usage) = 'object' then
      if jsonb_typeof(v_usage -> 'inputTokens') = 'number' and (v_usage -> 'inputTokens')::numeric > 0 then
        perform "better_supabase"."record_usage"(v_tenant, 'ai.input_tokens', (v_usage -> 'inputTokens')::numeric, 'ai_run:' || v_run || ':' || 'inputTokens', 'ai-chat', jsonb_build_object('chatId', release_ai_chat_stream.chat, 'runId', v_run), v_owner);
      end if;
      if jsonb_typeof(v_usage -> 'outputTokens') = 'number' and (v_usage -> 'outputTokens')::numeric > 0 then
        perform "better_supabase"."record_usage"(v_tenant, 'ai.output_tokens', (v_usage -> 'outputTokens')::numeric, 'ai_run:' || v_run || ':' || 'outputTokens', 'ai-chat', jsonb_build_object('chatId', release_ai_chat_stream.chat, 'runId', v_run), v_owner);
      end if;
    end if;
    if v_tenant is not null then
      if coalesce(release_ai_chat_stream.cost_micro_usd, 0) > 0 then
        perform "better_supabase"."record_usage"(v_tenant, 'ai.cost_micro_usd', coalesce(release_ai_chat_stream.cost_micro_usd, 0), 'ai_run:' || v_run || ':' || 'cost', 'ai-chat', jsonb_build_object('chatId', release_ai_chat_stream.chat, 'runId', v_run), v_owner);
      end if;
    end if;
  end if;
  update "better_supabase"."ai_chats" x set "active_stream_id" = null, "active_run_id" = null, "updated_at" = now()
  where x."id" = release_ai_chat_stream.chat and x."active_stream_id" = release_ai_chat_stream.stream
  returning true into v_found;
  if coalesce(v_found, false) then
    perform "better_supabase"."ai_chat_notify"(release_ai_chat_stream.chat, null, 'stream.ended', jsonb_build_object('streamId', release_ai_chat_stream.stream, 'status', v_status), false);
  end if;
  return coalesce(v_found, false);
end;
$$;

revoke execute
  on function
    "better_supabase"."release_ai_chat_stream"(uuid, text, text, jsonb, text, text, bigint)
  from public, anon, authenticated;

grant execute
  on function
    "better_supabase"."release_ai_chat_stream"(uuid, text, text, jsonb, text, text, bigint)
  to service_role;

-- Asks the active reply to stop: the run turns cancel_requested and the
-- stream's cancel flag is set, which the writer reads on its next append.
-- Returns { stream_id, run_id }, or null when nothing is streaming.
create or replace function "better_supabase"."request_ai_chat_stop" (
  chat uuid
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_chat "better_supabase"."ai_chats";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = request_ai_chat_stop.chat for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_chat."owner_id" = (select auth.uid()), false) or (v_chat."visibility" <> 'private' and exists (select 1 from "better_supabase"."ai_chat_participants" pa where pa."chat_id" = v_chat."id" and pa."role"::text in ('editor') and ((((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text = 'team' and exists (select 1 from "better_supabase"."team_members" tm where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) and (v_chat."tenant_id" is null or v_chat."tenant_id" in (select better_supabase.member_organization_ids()))) or (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and ((v_chat."tenant_id")::text, ('ai-chat')::text, (v_chat."id"::text)::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)))))) then
    raise exception 'No chat %', request_ai_chat_stop.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if v_chat."active_stream_id" is null then
    return null;
  end if;
  update "better_supabase"."ai_runs" x set "status" = 'cancel_requested'
  where x."id" = v_chat."active_run_id" and x."status" in ('queued', 'running');
  perform "better_supabase"."stream_cancel"(v_chat."active_stream_id");
  perform "better_supabase"."ai_chat_notify"(v_chat."id", null, 'stream.stopping', jsonb_build_object('streamId', v_chat."active_stream_id"), false);
  return jsonb_build_object('stream_id', v_chat."active_stream_id", 'run_id', v_chat."active_run_id");
end;
$$;

revoke execute on function "better_supabase"."request_ai_chat_stop"(uuid) from public, anon;

grant execute
  on function "better_supabase"."request_ai_chat_stop"(uuid)
  to authenticated, service_role;

-- Records the cost the gateway reported later, on the run run or else on the
-- runs of the generation id, and copies the typed usage columns from the usage
-- keys it carries. With the usage block it meters the cost once per run.
create or replace function "better_supabase"."set_ai_run_cost" (
  generation_id  text,
  cost_micro_usd bigint,
  usage          jsonb  default null,
  run            uuid   default null
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_run "better_supabase"."ai_runs";
  v_found boolean := false;
  v_tenant uuid;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server saves replies' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  if set_ai_run_cost.cost_micro_usd < 0 then
    raise exception 'A cost is not negative' using errcode = '22023', hint = 'AI_RUN_INVALID';
  end if;
  for v_run in
    update "better_supabase"."ai_runs" x set
      "cost_micro_usd" = set_ai_run_cost.cost_micro_usd,
      "input_tokens" = coalesce(case when jsonb_typeof(coalesce(set_ai_run_cost.usage, '{}'::jsonb) -> 'inputTokens') = 'number' then greatest(round((coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'inputTokens')::numeric), 0)::bigint end, x."input_tokens"),
      "output_tokens" = coalesce(case when jsonb_typeof(coalesce(set_ai_run_cost.usage, '{}'::jsonb) -> 'outputTokens') = 'number' then greatest(round((coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'outputTokens')::numeric), 0)::bigint end, x."output_tokens"),
      "cache_read_tokens" = coalesce(case when jsonb_typeof(coalesce(set_ai_run_cost.usage, '{}'::jsonb) -> 'cacheReadTokens') = 'number' then greatest(round((coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'cacheReadTokens')::numeric), 0)::bigint end, x."cache_read_tokens"),
      "cache_write_tokens" = coalesce(case when jsonb_typeof(coalesce(set_ai_run_cost.usage, '{}'::jsonb) -> 'cacheWriteTokens') = 'number' then greatest(round((coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'cacheWriteTokens')::numeric), 0)::bigint end, x."cache_write_tokens"),
      "reasoning_tokens" = coalesce(case when jsonb_typeof(coalesce(set_ai_run_cost.usage, '{}'::jsonb) -> 'reasoningTokens') = 'number' then greatest(round((coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'reasoningTokens')::numeric), 0)::bigint end, x."reasoning_tokens"),
      "provider" = coalesce(case when jsonb_typeof(coalesce(set_ai_run_cost.usage, '{}'::jsonb) -> 'provider') = 'string' and length(coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'provider') between 1 and 200 then coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'provider' end, x."provider"),
      "response_model" = coalesce(case when jsonb_typeof(coalesce(set_ai_run_cost.usage, '{}'::jsonb) -> 'responseModel') = 'string' and length(coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'responseModel') between 1 and 200 then coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'responseModel' end, x."response_model"),
      "finish_reason" = coalesce(case when jsonb_typeof(coalesce(set_ai_run_cost.usage, '{}'::jsonb) -> 'finishReason') = 'string' and length(coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'finishReason') between 1 and 200 then coalesce(set_ai_run_cost.usage, '{}'::jsonb) ->> 'finishReason' end, x."finish_reason"),
      "usage" = x."usage" || coalesce(set_ai_run_cost.usage, '{}'::jsonb)
    where case
      when set_ai_run_cost.run is not null then x."id" = set_ai_run_cost.run
      else x."provider_generation_id" = set_ai_run_cost.generation_id
    end
    returning x.*
  loop
    v_found := true;
    v_tenant := coalesce(v_run."tenant_id", (select c."tenant_id" from "better_supabase"."ai_chats" c where c."id" = v_run."chat_id"));
    if v_tenant is not null then
      if coalesce(set_ai_run_cost.cost_micro_usd, 0) > 0 then
        perform "better_supabase"."record_usage"(v_tenant, 'ai.cost_micro_usd', coalesce(set_ai_run_cost.cost_micro_usd, 0), 'ai_run:' || v_run."id" || ':' || 'cost', 'ai-chat', jsonb_build_object('chatId', v_run."chat_id", 'runId', v_run."id"), v_run."owner_id");
      end if;
    end if;
  end loop;
  return v_found;
end;
$$;

revoke execute
  on function "better_supabase"."set_ai_run_cost"(text, bigint, jsonb, uuid)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."set_ai_run_cost"(text, bigint, jsonb, uuid)
  to service_role;

-- Records a tool call that waits for approval (the service role only).
-- approval holds approval_id, tool, tool_call_id and optionally input,
-- run_id, message_id and signature. A retry returns the stored row.
create or replace function "better_supabase"."record_ai_tool_approval" (
  chat     uuid,
  approval jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat "better_supabase"."ai_chats";
  v_row "better_supabase"."ai_tool_approvals";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = record_ai_tool_approval.chat;
  if not found then
    raise exception 'No chat %', record_ai_tool_approval.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  insert into "better_supabase"."ai_tool_approvals" ("approval_id", "chat_id", "owner_id", "run_id", "message_id", "tool", "tool_call_id", "input", "signature")
  values (
    record_ai_tool_approval.approval ->> 'approval_id', v_chat."id", v_chat."owner_id",
    (record_ai_tool_approval.approval ->> 'run_id')::uuid, record_ai_tool_approval.approval ->> 'message_id',
    record_ai_tool_approval.approval ->> 'tool', record_ai_tool_approval.approval ->> 'tool_call_id',
    record_ai_tool_approval.approval -> 'input', record_ai_tool_approval.approval ->> 'signature'
  )
  on conflict ("approval_id") do nothing;
  select * into v_row from "better_supabase"."ai_tool_approvals" x where x."approval_id" = record_ai_tool_approval.approval ->> 'approval_id';
  if v_row."chat_id" <> v_chat."id" then
    raise exception 'Approval % belongs to another chat', v_row."approval_id" using errcode = '23505', hint = 'AI_APPROVAL_EXISTS';
  end if;
  perform "better_supabase"."ai_chat_notify"(v_chat."id", null, 'approval.requested', jsonb_build_object('approvalId', v_row."approval_id"), false);
  if v_row."decision" is null and not exists (
    select 1 from "better_supabase"."approval_requests" r
    where r."subject_type" = 'ai_tool_approval' and r."subject_id" = v_row."approval_id"
  ) then
    perform "better_supabase"."open_approval"(
      v_chat."tenant_id", 'ai_tool_approval', v_row."approval_id", 'run', jsonb_build_object('steps', '[{"approvers": {}, "required": 1}]'::jsonb, 'selfApproval', false, 'expiresIn', null, 'run', null), null,
      jsonb_build_object('chatId', v_chat."id", 'tool', v_row."tool", 'toolCallId', v_row."tool_call_id", 'input', v_row."input")
    );
  end if;
  return jsonb_build_object('approval_id', v_row."approval_id", 'chat_id', v_row."chat_id", 'run_id', v_row."run_id", 'message_id', v_row."message_id", 'tool', v_row."tool", 'tool_call_id', v_row."tool_call_id", 'input', v_row."input", 'decision', v_row."decision", 'reason', v_row."reason", 'signature', v_row."signature", 'decided_by', v_row."decided_by", 'decided_at', v_row."decided_at", 'request_id', v_row."request_id", 'consumed_at', v_row."consumed_at", 'created_at', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."record_ai_tool_approval"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."record_ai_tool_approval"(uuid, jsonb) to service_role;

-- Records several waiting tool calls of a chat in one transaction (the service
-- role only). Each entry has the shape of record_ai_tool_approval; a retry
-- returns the stored rows in the same order.
create or replace function "better_supabase"."record_ai_tool_approvals" (
  chat      uuid,
  approvals jsonb
)
  returns jsonb
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_item jsonb;
  v_out jsonb := '[]'::jsonb;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  if jsonb_typeof(record_ai_tool_approvals.approvals) is distinct from 'array' then
    raise exception 'Expected an array of approvals' using errcode = '22023', hint = 'AI_APPROVAL_INVALID';
  end if;
  if jsonb_array_length(record_ai_tool_approvals.approvals) = 0 then
    return '[]'::jsonb;
  end if;
  for v_item in select * from jsonb_array_elements(record_ai_tool_approvals.approvals) loop
    v_out := v_out || jsonb_build_array("better_supabase"."record_ai_tool_approval"(record_ai_tool_approvals.chat, v_item));
  end loop;
  return v_out;
end;
$$;

revoke execute
  on function "better_supabase"."record_ai_tool_approvals"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."record_ai_tool_approvals"(uuid, jsonb) to service_role;

-- Records the decision on a waiting tool call, once; decide_ai_tool_approval and the approvals module call it after their own checks.
-- Repeating the same decision returns the row.
create or replace function "better_supabase"."apply_ai_tool_approval" (
  approval_id text,
  approved    boolean,
  reason      text    default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."ai_tool_approvals";
  v_decision text := case when apply_ai_tool_approval.approved then 'approved' else 'denied' end;
begin
  select * into v_row from "better_supabase"."ai_tool_approvals" x where x."approval_id" = apply_ai_tool_approval.approval_id for update;
  if not found then
    raise exception 'No approval %', apply_ai_tool_approval.approval_id using errcode = 'P0002', hint = 'AI_APPROVAL_NOT_FOUND';
  end if;
  if apply_ai_tool_approval.approved is null then
    raise exception 'Approve or deny' using errcode = '22023', hint = 'AI_APPROVAL_INVALID';
  end if;
  if v_row."decision" is not null then
    if v_row."decision" = v_decision then
      return jsonb_build_object('approval_id', v_row."approval_id", 'chat_id', v_row."chat_id", 'run_id', v_row."run_id", 'message_id', v_row."message_id", 'tool', v_row."tool", 'tool_call_id', v_row."tool_call_id", 'input', v_row."input", 'decision', v_row."decision", 'reason', v_row."reason", 'signature', v_row."signature", 'decided_by', v_row."decided_by", 'decided_at', v_row."decided_at", 'request_id', v_row."request_id", 'consumed_at', v_row."consumed_at", 'created_at', v_row."created_at");
    end if;
    raise exception 'Approval % was already %', v_row."approval_id", v_row."decision" using errcode = 'P0001', hint = 'AI_APPROVAL_DECIDED';
  end if;
  update "better_supabase"."ai_tool_approvals" x set
    "decision" = v_decision,
    "reason" = apply_ai_tool_approval.reason,
    "decided_by" = auth.uid(),
    "decided_at" = now()
  where x."approval_id" = v_row."approval_id"
  returning * into v_row;
  perform "better_supabase"."ai_chat_notify"(v_row."chat_id", null, 'approval.decided', jsonb_build_object('approvalId', v_row."approval_id", 'decision', v_decision), false);
  perform "better_supabase".emit_event('ai_tool_approval.decided', jsonb_build_object('organizationId', (select c."tenant_id" from "better_supabase"."ai_chats" c where c."id" = v_row."chat_id")::text, 'chatId', v_row."chat_id", 'approvalId', v_row."approval_id", 'tool', v_row."tool", 'decision', v_decision), 'ai-chats/' || v_row."chat_id"::text, ((select c."tenant_id" from "better_supabase"."ai_chats" c where c."id" = v_row."chat_id"))::text, 'ai_tool_approval.decided:' || v_row."approval_id", 'better-supabase/ai-chat');
  perform better_supabase.audit_event(
    event_type => 'ai_tool_approval.decided',
    category => 'ai',
    target_type => 'ai_tool_approval',
    record_id => v_row."approval_id",
    target_label => v_row."tool",
    tenant => ((select c."tenant_id" from "better_supabase"."ai_chats" c where c."id" = v_row."chat_id"))::uuid,
    metadata => jsonb_build_object('organizationId', (select c."tenant_id" from "better_supabase"."ai_chats" c where c."id" = v_row."chat_id")::text, 'chatId', v_row."chat_id", 'approvalId', v_row."approval_id", 'tool', v_row."tool", 'decision', v_decision),
    idempotency_key => 'ai_tool_approval.decided:' || v_row."approval_id"
  );
  perform "better_supabase"."approval_settle"('ai_tool_approval', v_row."approval_id", 'run',
    case when apply_ai_tool_approval.approved then 'approved' else 'rejected' end, auth.uid(), apply_ai_tool_approval.reason);
  return jsonb_build_object('approval_id', v_row."approval_id", 'chat_id', v_row."chat_id", 'run_id', v_row."run_id", 'message_id', v_row."message_id", 'tool', v_row."tool", 'tool_call_id', v_row."tool_call_id", 'input', v_row."input", 'decision', v_row."decision", 'reason', v_row."reason", 'signature', v_row."signature", 'decided_by', v_row."decided_by", 'decided_at', v_row."decided_at", 'request_id', v_row."request_id", 'consumed_at', v_row."consumed_at", 'created_at', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."apply_ai_tool_approval"(text, boolean, text)
  from public, anon, authenticated;

-- Whether the caller may decide the waiting tool call: the chat's owner.
create or replace function "better_supabase"."ai_tool_approval_approvable" (
  approval_id text
)
  returns boolean
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."ai_tool_approvals";
begin
  select * into v_row from "better_supabase"."ai_tool_approvals" x where x."approval_id" = ai_tool_approval_approvable.approval_id;
  return found and v_row."decision" is null and coalesce((select better_supabase.caller_is_principal()) and v_row."owner_id" = (select auth.uid()), false);
end;
$$;

revoke execute
  on function "better_supabase"."ai_tool_approval_approvable"(text)
  from public, anon, authenticated;

-- Approves or denies a waiting tool call, once; the service role or the chat's owner.
-- Repeating the same decision returns the row. An agent or OAuth client acting
-- for the user may not decide (ACTOR_APPROVAL_FORBIDDEN).
create or replace function "better_supabase"."decide_ai_tool_approval" (
  approval_id text,
  approved    boolean,
  reason      text    default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."ai_tool_approvals";
begin
  perform better_supabase.raise_actor_readonly() where not better_supabase.actor_may_write();
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."ai_tool_approvals" x where x."approval_id" = decide_ai_tool_approval.approval_id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (select better_supabase.caller_is_principal()) and v_row."owner_id" = (select auth.uid())) then
    raise exception 'No approval %', decide_ai_tool_approval.approval_id using errcode = 'P0002', hint = 'AI_APPROVAL_NOT_FOUND';
  end if;
  return "better_supabase"."apply_ai_tool_approval"(decide_ai_tool_approval.approval_id, decide_ai_tool_approval.approved, decide_ai_tool_approval.reason);
end;
$$;

revoke execute
  on function "better_supabase"."decide_ai_tool_approval"(text, boolean, text)
  from public, anon;

grant execute
  on function "better_supabase"."decide_ai_tool_approval"(text, boolean, text)
  to authenticated, service_role;

-- Claims the next segment of a durable turn once none of the approvals of
-- the run that asked for them is pending; the decision functions call it
-- after their own checks. It locks the chat row first, so the decision that
-- settles a turn is also the one that claims it and a second caller sees the
-- claim. Returns { continued, chat_id, stream_id, run_id, external_run_id,
-- message_id } and, when the claim took over a stream, displaced; resumed is
-- true for a segment an earlier call claimed and that still holds the chat.
-- Without a claim it returns { continued: false, reason }: pending (with the
-- count), not_durable, continued (a later segment ran) or busy. It runs as
-- its caller, which is one of this block's definer functions.
create or replace function "better_supabase"."ai_chat_continue_turn" (
  run uuid
)
  returns jsonb
  language plpgsql
  security invoker
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."ai_runs";
  v_next "better_supabase"."ai_runs";
  v_chat "better_supabase"."ai_chats";
  v_pending integer;
  v_claim jsonb;
begin
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = ai_chat_continue_turn.run;
  if not found or v_run."chat_id" is null or v_run."external_run_id" is null then
    return jsonb_build_object('continued', false, 'reason', 'not_durable');
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = v_run."chat_id" for update;
  if not found then
    return jsonb_build_object('continued', false, 'reason', 'not_durable');
  end if;
  select count(*) into v_pending from "better_supabase"."ai_tool_approvals" x
  where x."run_id" = v_run."id" and x."decision" is null;
  if v_pending > 0 then
    return jsonb_build_object('continued', false, 'reason', 'pending', 'pending', v_pending);
  end if;
  select * into v_next from "better_supabase"."ai_runs" x
  where x."chat_id" = v_run."chat_id"
    and x."engine" = v_run."engine"
    and x."external_run_id" = v_run."external_run_id"
    and x."started_at" > v_run."started_at"
  order by x."started_at" desc
  limit 1;
  if found then
    if v_chat."active_run_id" = v_next."id" and v_next."status" in ('queued', 'running') then
      return jsonb_build_object('continued', true, 'resumed', true, 'chat_id', v_run."chat_id", 'stream_id', v_next."stream_id", 'run_id', v_next."id", 'external_run_id', v_next."external_run_id", 'message_id', v_next."assistant_message_id");
    end if;
    return jsonb_build_object('continued', false, 'reason', 'continued');
  end if;
  -- The approvals of a run are recorded after its pass, so the run that asked
  -- has nothing more to stream even when its release has not arrived yet.
  if v_chat."active_run_id" = v_run."id" then
    update "better_supabase"."ai_chats" x set "active_stream_id" = null, "active_run_id" = null, "updated_at" = now()
    where x."id" = v_chat."id";
    perform "better_supabase"."ai_chat_notify"(v_chat."id", null, 'stream.ended', jsonb_build_object('streamId', v_chat."active_stream_id", 'status', 'completed'), false);
  end if;
  v_claim := "better_supabase"."ai_chat_claim_stream"(v_run."chat_id", gen_random_uuid()::text, v_run."model", v_run."assistant_message_id"::text, v_run."engine", v_run."external_run_id");
  if not coalesce((v_claim ->> 'claimed')::boolean, false) then
    return jsonb_build_object('continued', false, 'reason', 'busy');
  end if;
  return jsonb_build_object('continued', true, 'chat_id', v_run."chat_id", 'stream_id', v_claim ->> 'stream_id', 'run_id', v_claim ->> 'run_id', 'external_run_id', v_run."external_run_id", 'message_id', v_run."assistant_message_id")
    || case when v_claim ? 'displaced' then jsonb_build_object('displaced', v_claim -> 'displaced') else '{}'::jsonb end;
end;
$$;

revoke execute
  on function "better_supabase"."ai_chat_continue_turn"(uuid)
  from public, anon, authenticated;

-- Approves or denies waiting tool calls of one chat together and, when that
-- settles a durable turn, claims its next segment in the same transaction.
-- decisions is a list of { approval_id, approved, reason }. Each one is
-- checked as decide_ai_tool_approval checks it, and one that fails undoes
-- all. The chat row is locked before the first decision, so two calls run one
-- after the other. Returns what ai_chat_continue_turn returns, with approvals:
-- the decided rows.
create or replace function "better_supabase"."decide_ai_tool_approvals" (
  chat      uuid,
  decisions jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_item jsonb;
  v_row "better_supabase"."ai_tool_approvals";
  v_rows jsonb := '[]'::jsonb;
  v_run uuid;
  v_turn jsonb := jsonb_build_object('continued', false, 'reason', 'not_durable');
begin
  perform better_supabase.raise_actor_readonly() where not better_supabase.actor_may_write();
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if jsonb_typeof(decide_ai_tool_approvals.decisions) is distinct from 'array' or jsonb_array_length(decide_ai_tool_approvals.decisions) = 0 then
    raise exception 'Expected a list of decisions' using errcode = '22023', hint = 'AI_APPROVAL_INVALID';
  end if;
  perform 1 from "better_supabase"."ai_chats" x where x."id" = decide_ai_tool_approvals.chat for update;
  for v_item in select * from jsonb_array_elements(decide_ai_tool_approvals.decisions) loop
    select * into v_row from "better_supabase"."ai_tool_approvals" x where x."approval_id" = v_item ->> 'approval_id';
    if not found or v_row."chat_id" is distinct from decide_ai_tool_approvals.chat then
      raise exception 'No approval %', v_item ->> 'approval_id' using errcode = 'P0002', hint = 'AI_APPROVAL_NOT_FOUND';
    end if;
    v_rows := v_rows || jsonb_build_array("better_supabase"."decide_ai_tool_approval"(v_item ->> 'approval_id', (v_item ->> 'approved')::boolean, v_item ->> 'reason'));
    v_run := coalesce(v_run, v_row."run_id");
  end loop;
  if v_run is not null then
    v_turn := "better_supabase"."ai_chat_continue_turn"(v_run);
  end if;
  return v_turn || jsonb_build_object('approvals', v_rows);
end;
$$;

revoke execute
  on function "better_supabase"."decide_ai_tool_approvals"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."decide_ai_tool_approvals"(uuid, jsonb)
  to authenticated, service_role;

-- Claims the next segment of the durable turn an approval belongs to, once
-- none of the turn's approvals is pending (the service role only). The server
-- calls it for a decision made outside decide_ai_tool_approvals, such as one
-- the approvals block applied, which it reads from the
-- ai_tool_approval.decided event. Returns what ai_chat_continue_turn returns.
create or replace function "better_supabase"."continue_ai_chat_turn" (
  approval_id text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."ai_tool_approvals";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."ai_tool_approvals" x where x."approval_id" = continue_ai_chat_turn.approval_id;
  if not found or v_row."run_id" is null then
    return jsonb_build_object('continued', false, 'reason', 'not_durable');
  end if;
  return "better_supabase"."ai_chat_continue_turn"(v_row."run_id");
end;
$$;

revoke execute
  on function "better_supabase"."continue_ai_chat_turn"(text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."continue_ai_chat_turn"(text) to service_role;

-- A chat's approvals, oldest first; ids narrows them.
create or replace function "better_supabase"."get_ai_tool_approvals" (
  chat uuid,
  ids  text[] default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not "better_supabase"."ai_chat_can_read"(get_ai_tool_approvals.chat) then
    raise exception 'No chat %', get_ai_tool_approvals.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('approval_id', x."approval_id", 'chat_id', x."chat_id", 'run_id', x."run_id", 'message_id', x."message_id", 'tool', x."tool", 'tool_call_id', x."tool_call_id", 'input', x."input", 'decision', x."decision", 'reason', x."reason", 'signature', x."signature", 'decided_by', x."decided_by", 'decided_at', x."decided_at", 'request_id', x."request_id", 'consumed_at', x."consumed_at", 'created_at', x."created_at") order by x."created_at"), '[]'::jsonb)
    from "better_supabase"."ai_tool_approvals" x
    where x."chat_id" = get_ai_tool_approvals.chat
      and (get_ai_tool_approvals.ids is null or x."approval_id" = any (get_ai_tool_approvals.ids))
  );
end;
$$;

revoke execute on function "better_supabase"."get_ai_tool_approvals"(uuid, text[]) from public, anon;

grant execute
  on function "better_supabase"."get_ai_tool_approvals"(uuid, text[])
  to authenticated, service_role;

-- Uses an approved tool call once, right before the tool runs (the service
-- role only). input is the input the tool is about to run with: its
-- fingerprint must match the approved one, so an approval never covers a call
-- whose input changed.
create or replace function "better_supabase"."consume_ai_tool_approval" (
  approval_id text,
  input       jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_row "better_supabase"."ai_tool_approvals";
  v_fingerprint text;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."ai_tool_approvals" x where x."approval_id" = consume_ai_tool_approval.approval_id for update;
  if not found then
    raise exception 'No approval %', consume_ai_tool_approval.approval_id using errcode = 'P0002', hint = 'AI_APPROVAL_NOT_FOUND';
  end if;
  if v_row."decision" is distinct from 'approved' then
    raise exception 'Approval % is not approved', v_row."approval_id" using errcode = '22023', hint = 'AI_APPROVAL_NOT_APPROVED';
  end if;
  if v_row."consumed_at" is not null then
    raise exception 'This approval was already used' using errcode = 'PT409', hint = 'AI_APPROVAL_CONSUMED';
  end if;
  v_fingerprint := encode(sha256(convert_to(jsonb_build_object('tool', v_row."tool", 'input', coalesce(consume_ai_tool_approval.input, 'null'::jsonb))::text, 'utf8')), 'hex');
  if v_fingerprint is distinct from encode(sha256(convert_to(jsonb_build_object('tool', v_row."tool", 'input', coalesce(v_row."input", 'null'::jsonb))::text, 'utf8')), 'hex') then
    raise exception 'The tool input changed after it was approved; ask for approval again' using errcode = '22023', hint = 'AI_APPROVAL_INPUT_CHANGED';
  end if;
  update "better_supabase"."ai_tool_approvals" x set "consumed_at" = now() where x."approval_id" = v_row."approval_id"
  returning * into v_row;
  return jsonb_build_object('approval_id', v_row."approval_id", 'chat_id', v_row."chat_id", 'run_id', v_row."run_id", 'message_id', v_row."message_id", 'tool', v_row."tool", 'tool_call_id', v_row."tool_call_id", 'input', v_row."input", 'decision', v_row."decision", 'reason', v_row."reason", 'signature', v_row."signature", 'decided_by', v_row."decided_by", 'decided_at', v_row."decided_at", 'request_id', v_row."request_id", 'consumed_at', v_row."consumed_at", 'created_at', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."consume_ai_tool_approval"(text, jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."consume_ai_tool_approval"(text, jsonb) to service_role;

-- Sets whether a tool runs (auto), asks (ask) or never runs (deny) in a
-- tenant ('ai_chat.manage'); policy null removes the rule. Only the user sets it,
-- so an agent can't turn its own approvals off.
create or replace function "better_supabase"."set_ai_tool_policy" (
  tenant uuid,
  tool   text,
  policy text
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may do this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', set_ai_tool_policy.tenant, 'ai_chat.manage'), false)) then
    raise exception 'You may not change tool policies here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;

  if set_ai_tool_policy.policy is null then
    delete from "better_supabase"."ai_tool_policies" x where x."tenant_id" = set_ai_tool_policy.tenant and x."tool" = set_ai_tool_policy.tool;
    perform "better_supabase".emit_event('ai_tool_policy.updated', jsonb_build_object('organizationId', set_ai_tool_policy.tenant::text, 'tool', set_ai_tool_policy.tool, 'policy', set_ai_tool_policy.policy), 'organizations/' || set_ai_tool_policy.tenant::text || '/ai-tool-policies/' || set_ai_tool_policy.tool, (set_ai_tool_policy.tenant)::text, null, 'better-supabase/ai-chat');
  perform better_supabase.audit_event(
    event_type => 'ai_tool_policy.updated',
    category => 'ai',
    target_type => 'ai_tool_policy',
    record_id => set_ai_tool_policy.tool,
    tenant => (set_ai_tool_policy.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', set_ai_tool_policy.tenant::text, 'tool', set_ai_tool_policy.tool, 'policy', set_ai_tool_policy.policy)
  );
    return jsonb_build_object('tool', set_ai_tool_policy.tool, 'policy', set_ai_tool_policy.policy);
  end if;
  insert into "better_supabase"."ai_tool_policies" ("tenant_id", "tool", "policy")
  values (set_ai_tool_policy.tenant, set_ai_tool_policy.tool, set_ai_tool_policy.policy)
  on conflict ("tenant_id", "tool") do update set "policy" = excluded."policy", "updated_at" = now();
  perform "better_supabase".emit_event('ai_tool_policy.updated', jsonb_build_object('organizationId', set_ai_tool_policy.tenant::text, 'tool', set_ai_tool_policy.tool, 'policy', set_ai_tool_policy.policy), 'organizations/' || set_ai_tool_policy.tenant::text || '/ai-tool-policies/' || set_ai_tool_policy.tool, (set_ai_tool_policy.tenant)::text, null, 'better-supabase/ai-chat');
  perform better_supabase.audit_event(
    event_type => 'ai_tool_policy.updated',
    category => 'ai',
    target_type => 'ai_tool_policy',
    record_id => set_ai_tool_policy.tool,
    tenant => (set_ai_tool_policy.tenant)::uuid,
    metadata => jsonb_build_object('organizationId', set_ai_tool_policy.tenant::text, 'tool', set_ai_tool_policy.tool, 'policy', set_ai_tool_policy.policy)
  );
  return jsonb_build_object('tool', set_ai_tool_policy.tool, 'policy', set_ai_tool_policy.policy);
end;
$$;

revoke execute
  on function "better_supabase"."set_ai_tool_policy"(uuid, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."set_ai_tool_policy"(uuid, text, text)
  to authenticated, service_role;

-- A tenant's tool rules as { tool: policy }, for members ('ai_chat.read').
create or replace function "better_supabase"."ai_tool_policies_for" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', ai_tool_policies_for.tenant, 'ai_chat.read'), false)) then
    return '{}'::jsonb;
  end if;
  return (
    select coalesce(jsonb_object_agg(x."tool", x."policy"), '{}'::jsonb)
    from "better_supabase"."ai_tool_policies" x where x."tenant_id" = ai_tool_policies_for.tenant
  );
end;
$$;

revoke execute on function "better_supabase"."ai_tool_policies_for"(uuid) from public, anon;

grant execute
  on function "better_supabase"."ai_tool_policies_for"(uuid)
  to authenticated, service_role;

-- Records a question for the user (the service role only): input holds
-- question and optionally schema (a JSON Schema), run_id and tool_call_id.
create or replace function "better_supabase"."open_ai_pending_input" (
  chat  uuid,
  input jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_chat "better_supabase"."ai_chats";
  v_row "better_supabase"."ai_pending_inputs";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = open_ai_pending_input.chat;
  if not found then
    raise exception 'No chat %', open_ai_pending_input.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  insert into "better_supabase"."ai_pending_inputs" ("chat_id", "owner_id", "run_id", "tool_call_id", "question", "schema")
  values (
    v_chat."id", v_chat."owner_id", (open_ai_pending_input.input ->> 'run_id')::uuid,
    open_ai_pending_input.input ->> 'tool_call_id', open_ai_pending_input.input ->> 'question',
    open_ai_pending_input.input -> 'schema'
  )
  returning * into v_row;
  perform "better_supabase"."ai_chat_notify"(v_chat."id", null, 'input.requested', jsonb_build_object('inputId', v_row."id"), false);
  return jsonb_build_object('id', v_row."id", 'chat_id', v_row."chat_id", 'run_id', v_row."run_id", 'tool_call_id', v_row."tool_call_id", 'question', v_row."question", 'schema', v_row."schema", 'answer', v_row."answer", 'answered_at', v_row."answered_at", 'created_at', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."open_ai_pending_input"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."open_ai_pending_input"(uuid, jsonb) to service_role;

-- Answers a question once; the chat's owner or the service role.
-- @bsb-human-only
create or replace function "better_supabase"."answer_ai_pending_input" (
  id     uuid,
  answer jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."ai_pending_inputs";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."ai_pending_inputs" x where x."id" = answer_ai_pending_input.id for update;
  if not found or not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_row."owner_id" = (select auth.uid()), false)) then
    raise exception 'No question %', answer_ai_pending_input.id using errcode = 'P0002', hint = 'AI_INPUT_NOT_FOUND';
  end if;
  if v_row."answered_at" is not null then
    raise exception 'Question % was answered', answer_ai_pending_input.id using errcode = 'P0001', hint = 'AI_INPUT_ANSWERED';
  end if;
  update "better_supabase"."ai_pending_inputs" x set "answer" = coalesce(answer_ai_pending_input.answer, 'null'::jsonb), "answered_at" = now()
  where x."id" = v_row."id"
  returning * into v_row;
  perform "better_supabase"."ai_chat_notify"(v_row."chat_id", null, 'input.answered', jsonb_build_object('inputId', v_row."id"), false);
  return jsonb_build_object('id', v_row."id", 'chat_id', v_row."chat_id", 'run_id', v_row."run_id", 'tool_call_id', v_row."tool_call_id", 'question', v_row."question", 'schema', v_row."schema", 'answer', v_row."answer", 'answered_at', v_row."answered_at", 'created_at', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."answer_ai_pending_input"(uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase"."answer_ai_pending_input"(uuid, jsonb)
  to authenticated, service_role;

-- Rates a reply: 1 or -1, with an optional reason and comment; rating null
-- removes the caller's rating. Anyone who can read the chat may rate.
create or replace function "better_supabase"."rate_ai_message" (
  chat       uuid,
  message_id text,
  rating     integer,
  reason     text    default null,
  comment    text    default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null or not "better_supabase"."ai_chat_can_read"(rate_ai_message.chat) then
    raise exception 'No chat %', rate_ai_message.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  if not exists (select 1 from "better_supabase"."ai_messages" x where x."chat_id" = rate_ai_message.chat and x."id" = rate_ai_message.message_id) then
    raise exception 'No message %', rate_ai_message.message_id using errcode = 'P0002', hint = 'AI_MESSAGE_NOT_FOUND';
  end if;
  if rate_ai_message.rating is null then
    delete from "better_supabase"."ai_message_feedback" x
    where x."chat_id" = rate_ai_message.chat and x."message_id" = rate_ai_message.message_id and x."user_id" = auth.uid();
    return null;
  end if;
  insert into "better_supabase"."ai_message_feedback" ("chat_id", "message_id", "user_id", "rating", "reason", "comment")
  values (rate_ai_message.chat, rate_ai_message.message_id, auth.uid(), rate_ai_message.rating, rate_ai_message.reason, rate_ai_message.comment)
  on conflict ("chat_id", "message_id", "user_id") do update set
    "rating" = excluded."rating", "reason" = excluded."reason", "comment" = excluded."comment", "updated_at" = now();
  return jsonb_build_object('chat_id', rate_ai_message.chat, 'message_id', rate_ai_message.message_id, 'rating', rate_ai_message.rating, 'reason', rate_ai_message.reason, 'comment', rate_ai_message.comment);
end;
$$;

revoke execute
  on function "better_supabase"."rate_ai_message"(uuid, text, integer, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."rate_ai_message"(uuid, text, integer, text, text)
  to authenticated, service_role;

-- Records that the caller was shown a version of the AI notice in a chat they
-- can read. The first time stands: a second call returns the same receipt. Only
-- a person sees a notice, so an agent acting for them leaves no receipt.
-- @bsb-human-only
create or replace function "better_supabase"."record_ai_notice" (
  chat    uuid,
  version text,
  locale  text default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."ai_notice_receipts";
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (select better_supabase.caller_is_principal()) then
    raise exception 'Only the user may decide this, not an agent or client acting for them' using errcode = '42501', hint = 'ACTOR_APPROVAL_FORBIDDEN';
  end if;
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
$$;

revoke execute on function "better_supabase"."record_ai_notice"(uuid, text, text) from public, anon;

grant execute
  on function "better_supabase"."record_ai_notice"(uuid, text, text)
  to authenticated, service_role;

-- The receipts of a chat, oldest first: the caller's own, or everyone's for
-- the service role.
create or replace function "better_supabase"."list_ai_notices" (
  chat uuid
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('chat_id', x."chat_id", 'user_id', x."user_id", 'version', x."notice_version", 'locale', x."locale", 'shown_at', x."shown_at") order by x."shown_at", x."user_id", x."notice_version"), '[]'::jsonb)
  from "better_supabase"."ai_notice_receipts" x
  where x."chat_id" = list_ai_notices.chat and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or x."user_id" = auth.uid());
$$;

revoke execute on function "better_supabase"."list_ai_notices"(uuid) from public, anon;

grant execute on function "better_supabase"."list_ai_notices"(uuid) to authenticated, service_role;

-- Upserts models from the gateway (the service role only): models is an
-- array, or an object whose models key holds one. Each element holds id, and optionally provider, name, pricing, capabilities, plans and
-- enabled. prune deletes the models missing from the list.
create or replace function "better_supabase"."upsert_ai_models" (
  models jsonb,
  prune  boolean default false
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_count integer;
  v_models jsonb := case jsonb_typeof(upsert_ai_models.models)
    when 'array' then upsert_ai_models.models
    when 'object' then coalesce(upsert_ai_models.models -> 'models', '[]'::jsonb)
    else '[]'::jsonb
  end;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  insert into "better_supabase"."ai_model_catalog" ("model_id", "provider", "name", "pricing", "capabilities", "plans", "enabled")
  select
    e ->> 'id',
    coalesce(e ->> 'provider', split_part(e ->> 'id', '/', 1)),
    coalesce(e ->> 'name', e ->> 'id'),
    coalesce(e -> 'pricing', '{}'::jsonb),
    coalesce(e -> 'capabilities', '{}'::jsonb),
    coalesce(array(select jsonb_array_elements_text(e -> 'plans')), '{}'::text[]),
    coalesce((e ->> 'enabled')::boolean, true)
  from jsonb_array_elements(v_models) e
  where nullif(e ->> 'id', '') is not null
  on conflict ("model_id") do update set
    "provider" = excluded."provider",
    "name" = excluded."name",
    "pricing" = excluded."pricing",
    "capabilities" = excluded."capabilities",
    "refreshed_at" = now();
  get diagnostics v_count = row_count;
  if upsert_ai_models.prune then
    delete from "better_supabase"."ai_model_catalog" x
    where x."model_id" not in (select e ->> 'id' from jsonb_array_elements(v_models) e where e ->> 'id' is not null);
  end if;
  return v_count;
end;
$$;

revoke execute
  on function "better_supabase"."upsert_ai_models"(jsonb, boolean)
  from public, anon, authenticated;

grant execute on function "better_supabase"."upsert_ai_models"(jsonb, boolean) to service_role;

-- The models a tenant may pick: enabled ones with no plans, and, with the
-- entitlements module, those whose plans the tenant holds.
create or replace function "better_supabase"."allowed_ai_models" (
  tenant uuid default null
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_tenant uuid := allowed_ai_models.tenant;
begin
  if v_tenant is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', v_tenant, 'ai_chat.read'), false)) then
    v_tenant := null;
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('model_id', x."model_id", 'provider', x."provider", 'name', x."name", 'pricing', x."pricing", 'capabilities', x."capabilities", 'plans', to_jsonb(x."plans"), 'enabled', x."enabled", 'refreshed_at', x."refreshed_at") order by x."provider", x."name"), '[]'::jsonb)
    from "better_supabase"."ai_model_catalog" x
    where x."enabled" and (cardinality(x."plans") = 0 or (v_tenant is not null and x."plans" && better_supabase.tenant_entitlements(v_tenant)))
  );
end;
$$;

revoke execute on function "better_supabase"."allowed_ai_models"(uuid) from public, anon;

grant execute on function "better_supabase"."allowed_ai_models"(uuid) to authenticated, service_role;

-- Records a moderation decision (the service role only): event holds
-- organization_id, stage, category, action and optionally chat_id,
-- message_id, user_id and score.
create or replace function "better_supabase"."record_ai_moderation_event" (
  event jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."ai_moderation_events";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  insert into "better_supabase"."ai_moderation_events" ("tenant_id", "chat_id", "message_id", "user_id", "stage", "category", "score", "action")
  values (
    (record_ai_moderation_event.event ->> 'organization_id')::uuid,
    (record_ai_moderation_event.event ->> 'chat_id')::uuid,
    record_ai_moderation_event.event ->> 'message_id',
    (record_ai_moderation_event.event ->> 'user_id')::uuid,
    record_ai_moderation_event.event ->> 'stage',
    record_ai_moderation_event.event ->> 'category',
    (record_ai_moderation_event.event ->> 'score')::real,
    record_ai_moderation_event.event ->> 'action'
  )
  returning * into v_row;
  return jsonb_build_object('id', v_row."id", 'organization_id', v_row."tenant_id", 'chat_id', v_row."chat_id", 'message_id', v_row."message_id", 'user_id', v_row."user_id", 'stage', v_row."stage", 'category', v_row."category", 'score', v_row."score", 'action', v_row."action", 'created_at', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."record_ai_moderation_event"(jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."record_ai_moderation_event"(jsonb) to service_role;

-- A tenant's moderation decisions, newest first ('ai_chat.moderate').
create or replace function "better_supabase"."list_ai_moderation_events" (
  tenant uuid,
  size   integer default 100
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', list_ai_moderation_events.tenant, 'ai_chat.moderate'), false)) then
    raise exception 'You may not review moderation here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', page."id", 'organization_id', page."tenant_id", 'chat_id', page."chat_id", 'message_id', page."message_id", 'user_id', page."user_id", 'stage', page."stage", 'category', page."category", 'score', page."score", 'action', page."action", 'created_at', page."created_at") order by page."created_at" desc), '[]'::jsonb)
    from (
      select * from "better_supabase"."ai_moderation_events" x
      where x."tenant_id" = list_ai_moderation_events.tenant
      order by x."created_at" desc
      limit least(greatest(coalesce(list_ai_moderation_events.size, 100), 1), 1000)
    ) page
  );
end;
$$;

revoke execute
  on function "better_supabase"."list_ai_moderation_events"(uuid, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_ai_moderation_events"(uuid, integer)
  to authenticated, service_role;

-- Deletes expired temporary chats, at most batch per call.
create or replace function "better_supabase"."purge_ai_chats" (
  batch integer default 1000
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_count integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  with doomed as (
    select x."id" from "better_supabase"."ai_chats" x
    where x."is_temporary" and x."expires_at" <= now()
      and not "better_supabase"."is_held_memo"('ai_chats', (x."tenant_id")::text)
    limit greatest(coalesce(purge_ai_chats.batch, 1000), 1)
  )
  delete from "better_supabase"."ai_chats" c using doomed where c."id" = doomed."id";
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke execute
  on function "better_supabase"."purge_ai_chats"(integer)
  from public, anon, authenticated;

grant execute on function "better_supabase"."purge_ai_chats"(integer) to service_role;

-- Sandboxes and provider containers a chat started, harness sessions'
-- included, so one idle-stop claim stops the ones nobody used for
-- idle_seconds or past expires_at.
create table "better_supabase"."ai_sandboxes" (
  "id"           uuid        primary key default gen_random_uuid(),
  "tenant_id"    uuid        not null,
  "user_id"      uuid        references auth.users (id) on delete cascade,
  "chat_id"      uuid,
  "harness_id"   text        constraint bsb_ai_sandboxes_harness_id_check
    check (length("harness_id") >= 1 and length("harness_id") <= 200),
  "provider"     text        not null constraint bsb_ai_sandboxes_provider_check
    check ("provider" ~ '^[a-z0-9][a-z0-9._-]{0,63}$'),
  "sandbox_id"   text        not null constraint bsb_ai_sandboxes_sandbox_id_check
    check (length("sandbox_id") >= 1 and length("sandbox_id") <= 200),
  "container_id" text        constraint bsb_ai_sandboxes_container_id_check
    check (length("container_id") <= 200),
  "status"       text        not null default 'running' constraint bsb_ai_sandboxes_status_check
    check ("status" in ('running', 'stopping', 'stopped')),
  "metadata"     jsonb       not null default '{}' constraint bsb_ai_sandboxes_metadata_check
    check (jsonb_typeof("metadata") = 'object'),
  "idle_seconds" integer     not null default 600 constraint bsb_ai_sandboxes_idle_seconds_check
    check ("idle_seconds" > 0),
  "error"        text        constraint bsb_ai_sandboxes_error_check
    check (length("error") <= 4000),
  "last_used_at" timestamptz not null default now(),
  "expires_at"   timestamptz,
  "stopped_at"   timestamptz,
  "created_at"   timestamptz not null default now(),
  "updated_at"   timestamptz not null default now(),
  unique ("provider", "sandbox_id")
);

create index ai_sandboxes_open_idx on "better_supabase"."ai_sandboxes" ("last_used_at")
  where "status" <> 'stopped';

create index ai_sandboxes_chat_idx on "better_supabase"."ai_sandboxes" ("chat_id");

create index ai_sandboxes_harness_idx on "better_supabase"."ai_sandboxes" ("chat_id", "harness_id")
  where "harness_id" is not null;

create index ai_sandboxes_tenant_idx on "better_supabase"."ai_sandboxes" ("tenant_id");

create index ai_sandboxes_user_idx on "better_supabase"."ai_sandboxes" ("user_id");

alter table "better_supabase"."ai_sandboxes"
  enable row level security;

revoke all on "better_supabase"."ai_sandboxes" from public, anon, authenticated;

grant select on "better_supabase"."ai_sandboxes" to authenticated;

grant all on "better_supabase"."ai_sandboxes" to service_role;

create policy bsb_ai_sandboxes_read on "better_supabase"."ai_sandboxes"
  for select
  to authenticated
  using
    ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select
    better_supabase.tenant_ids_with('ai_chat.manage'))));

-- Records a sandbox or container the app started, or marks a known one used
-- (service role). fields: user_id, chat_id, harness_id, container_id,
-- metadata, idle_seconds, expires_at.
create or replace function "better_supabase"."register_ai_sandbox" (
  tenant     uuid,
  provider   text,
  sandbox_id text,
  fields     jsonb default '{}'
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."ai_sandboxes"%rowtype;
  v_fields jsonb := coalesce(register_ai_sandbox.fields, '{}');
begin
  insert into "better_supabase"."ai_sandboxes" as cur ("tenant_id", "user_id", "chat_id", "harness_id", "provider", "sandbox_id", "container_id", "metadata", "idle_seconds", "expires_at")
  values (
    register_ai_sandbox.tenant,
    (v_fields ->> 'user_id')::uuid,
    (v_fields ->> 'chat_id')::uuid,
    v_fields ->> 'harness_id',
    register_ai_sandbox.provider,
    register_ai_sandbox.sandbox_id,
    v_fields ->> 'container_id',
    coalesce(v_fields -> 'metadata', '{}'),
    coalesce((v_fields ->> 'idle_seconds')::integer, 600),
    (v_fields ->> 'expires_at')::timestamptz
  )
  on conflict ("provider", "sandbox_id") do update set
    "container_id" = coalesce(excluded."container_id", cur."container_id"),
    "chat_id" = coalesce(excluded."chat_id", cur."chat_id"),
    "harness_id" = coalesce(excluded."harness_id", cur."harness_id"),
    "metadata" = cur."metadata" || excluded."metadata",
    "idle_seconds" = excluded."idle_seconds",
    "expires_at" = coalesce(excluded."expires_at", cur."expires_at"),
    "status" = 'running',
    "error" = null,
    "stopped_at" = null,
    "last_used_at" = now(),
    "updated_at" = now()
  where (cur."tenant_id" = excluded."tenant_id" or (cur."tenant_id" is null and excluded."tenant_id" is null))
  returning * into v_row;
  if not found then
    raise exception 'sandbox % belongs to another tenant', register_ai_sandbox.sandbox_id using errcode = '42501', hint = 'AI_SANDBOX_FORBIDDEN';
  end if;
  return jsonb_build_object('id', v_row."id", 'organization_id', v_row."tenant_id", 'user_id', v_row."user_id", 'chat_id', v_row."chat_id", 'harness_id', v_row."harness_id", 'provider', v_row."provider", 'sandbox_id', v_row."sandbox_id", 'container_id', v_row."container_id", 'status', v_row."status", 'metadata', v_row."metadata", 'idle_seconds', v_row."idle_seconds", 'error', v_row."error", 'last_used_at', v_row."last_used_at", 'expires_at', v_row."expires_at", 'stopped_at', v_row."stopped_at", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."register_ai_sandbox"(uuid, text, text, jsonb)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."register_ai_sandbox"(uuid, text, text, jsonb)
  to service_role;

-- Marks a sandbox used now (service role); false when it is not running.
create or replace function "better_supabase"."touch_ai_sandbox" (
  id uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  update "better_supabase"."ai_sandboxes" x set "last_used_at" = now(), "updated_at" = now()
  where x."id" = touch_ai_sandbox.id and x."status" = 'running';
  return found;
end;
$$;

revoke execute
  on function "better_supabase"."touch_ai_sandbox"(uuid)
  from public, anon, authenticated;

grant execute on function "better_supabase"."touch_ai_sandbox"(uuid) to service_role;

-- The running sandbox of a chat for a provider, to reuse it (service role).
create or replace function "better_supabase"."ai_sandbox_for" (
  chat_id  uuid,
  provider text
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'user_id', x."user_id", 'chat_id', x."chat_id", 'harness_id', x."harness_id", 'provider', x."provider", 'sandbox_id', x."sandbox_id", 'container_id', x."container_id", 'status', x."status", 'metadata', x."metadata", 'idle_seconds', x."idle_seconds", 'error', x."error", 'last_used_at', x."last_used_at", 'expires_at', x."expires_at", 'stopped_at', x."stopped_at", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."ai_sandboxes" x
  where x."chat_id" = ai_sandbox_for.chat_id and x."provider" = ai_sandbox_for.provider and x."status" = 'running'
    and (x."expires_at" is null or x."expires_at" > now())
  order by x."last_used_at" desc
  limit 1
$$;

revoke execute
  on function "better_supabase"."ai_sandbox_for"(uuid, text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."ai_sandbox_for"(uuid, text) to service_role;

-- Claims sandboxes to stop (service role): running ones idle for
-- idle_seconds or past expires_at, and ones a stopper claimed more than
-- lease_seconds ago without finishing. A sandbox whose harness session a
-- turn holds the lock of is skipped.
create or replace function "better_supabase"."idle_ai_sandboxes" (
  batch         integer default 50,
  lease_seconds integer default 300
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_rows jsonb;
begin
  with due as (
    select y."id" from "better_supabase"."ai_sandboxes" y
    where ((y."status" = 'running' and (y."last_used_at" + make_interval(secs => y."idle_seconds") <= now() or y."expires_at" <= now()))
       or (y."status" = 'stopping' and y."updated_at" <= now() - make_interval(secs => greatest(idle_ai_sandboxes.lease_seconds, 1))))
      and not exists (
        select 1 from "better_supabase"."ai_harness_sessions" z
        where z."chat_id" = y."chat_id" and z."harness_id" = y."harness_id" and z."lock_expires_at" > now()
      )
    order by y."last_used_at"
    limit least(greatest(idle_ai_sandboxes.batch, 1), 500)
    for update skip locked
  ), claimed as (
    update "better_supabase"."ai_sandboxes" x set "status" = 'stopping', "updated_at" = now()
    from due where x."id" = due."id"
    returning x.*
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', claimed."id", 'organization_id', claimed."tenant_id", 'user_id', claimed."user_id", 'chat_id', claimed."chat_id", 'harness_id', claimed."harness_id", 'provider', claimed."provider", 'sandbox_id', claimed."sandbox_id", 'container_id', claimed."container_id", 'status', claimed."status", 'metadata', claimed."metadata", 'idle_seconds', claimed."idle_seconds", 'error', claimed."error", 'last_used_at', claimed."last_used_at", 'expires_at', claimed."expires_at", 'stopped_at', claimed."stopped_at", 'created_at', claimed."created_at", 'updated_at', claimed."updated_at")), '[]') into v_rows from claimed;
  return v_rows;
end;
$$;

revoke execute
  on function "better_supabase"."idle_ai_sandboxes"(integer, integer)
  from public, anon, authenticated;

grant execute on function "better_supabase"."idle_ai_sandboxes"(integer, integer) to service_role;

-- Finishes a stop the caller claimed (service role): stopped, or back to
-- running with the error so the next run tries again. A stopped harness
-- sandbox also stops its session. False when a turn used the sandbox again
-- since the claim.
create or replace function "better_supabase"."finish_ai_sandbox_stop" (
  id      uuid,
  stopped boolean,
  error   text    default null
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."ai_sandboxes"%rowtype;
begin
  update "better_supabase"."ai_sandboxes" x set
    "status" = case when finish_ai_sandbox_stop.stopped then 'stopped' else 'running' end,
    "stopped_at" = case when finish_ai_sandbox_stop.stopped then now() else null end,
    "error" = left(finish_ai_sandbox_stop.error, 4000),
    "updated_at" = now()
  where x."id" = finish_ai_sandbox_stop.id and x."status" = 'stopping'
  returning x.* into v_row;
  if not found then
    return false;
  end if;
  if finish_ai_sandbox_stop.stopped and v_row."harness_id" is not null then
    update "better_supabase"."ai_harness_sessions" z set "status" = 'stopped', "updated_at" = now()
    where z."chat_id" = v_row."chat_id" and z."harness_id" = v_row."harness_id"
      and z."status" in ('active', 'idle')
      and not exists (
        select 1 from "better_supabase"."ai_sandboxes" y
        where y."chat_id" = v_row."chat_id" and y."harness_id" = v_row."harness_id" and y."status" <> 'stopped'
      );
  end if;
  return true;
end;
$$;

revoke execute
  on function "better_supabase"."finish_ai_sandbox_stop"(uuid, boolean, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."finish_ai_sandbox_stop"(uuid, boolean, text)
  to service_role;

create or replace function "better_supabase"."list_ai_sandboxes" (
  tenant  uuid,
  chat_id uuid default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'organization_id', x."tenant_id", 'user_id', x."user_id", 'chat_id', x."chat_id", 'harness_id', x."harness_id", 'provider', x."provider", 'sandbox_id', x."sandbox_id", 'container_id', x."container_id", 'status', x."status", 'metadata', x."metadata", 'idle_seconds', x."idle_seconds", 'error', x."error", 'last_used_at', x."last_used_at", 'expires_at', x."expires_at", 'stopped_at', x."stopped_at", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."created_at" desc), '[]')
  from "better_supabase"."ai_sandboxes" x
  where (x."tenant_id" = list_ai_sandboxes.tenant or (x."tenant_id" is null and list_ai_sandboxes.tenant is null)) and (list_ai_sandboxes.chat_id is null or x."chat_id" = list_ai_sandboxes.chat_id)
$$;

revoke execute on function "better_supabase"."list_ai_sandboxes"(uuid, uuid) from public, anon;

grant execute
  on function "better_supabase"."list_ai_sandboxes"(uuid, uuid)
  to authenticated, service_role;

-- One run, when the caller may read its chat or owns the run (a run
-- outlives its chat).
create or replace function "better_supabase"."get_ai_run" (
  run uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_run "better_supabase"."ai_runs";
begin
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = get_ai_run.run;
  if not found or not (
    coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or v_run."owner_id" = (select auth.uid())
    or (v_run."chat_id" is not null and "better_supabase"."ai_chat_can_read"(v_run."chat_id"))
  ) then
    raise exception 'No run %', get_ai_run.run using errcode = 'P0002', hint = 'AI_RUN_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_run."id", 'chat_id', v_run."chat_id", 'owner_id', v_run."owner_id", 'assistant_message_id', v_run."assistant_message_id", 'stream_id', v_run."stream_id", 'engine', v_run."engine", 'external_run_id', v_run."external_run_id", 'organization_id', v_run."tenant_id", 'model', v_run."model", 'status', v_run."status", 'usage', v_run."usage", 'provider', v_run."provider", 'response_model', v_run."response_model", 'finish_reason', v_run."finish_reason", 'input_tokens', v_run."input_tokens", 'output_tokens', v_run."output_tokens", 'cache_read_tokens', v_run."cache_read_tokens", 'cache_write_tokens', v_run."cache_write_tokens", 'reasoning_tokens', v_run."reasoning_tokens", 'cost_micro_usd', v_run."cost_micro_usd", 'error', v_run."error", 'started_at', v_run."started_at", 'ended_at', v_run."ended_at", 'parent_run_id', v_run."parent_run_id", 'actor_kind', v_run."actor_kind", 'actor_id', v_run."actor_id", 'agent_id', v_run."agent_id", 'agent_name', (select ag."name" from "better_supabase"."agents" ag where ag."id" = (case when v_run."agent_id" ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_run."agent_id"::uuid end) and ag."tenant_id" = v_run."tenant_id"));
end;
$$;

revoke execute on function "better_supabase"."get_ai_run"(uuid) from public, anon;

grant execute on function "better_supabase"."get_ai_run"(uuid) to authenticated, service_role;

-- Runs, newest first: a chat's when chat is set, else the caller's own
-- (every run for the service role). active keeps the unfinished ones.
create or replace function "better_supabase"."list_ai_runs" (
  chat   uuid    default null,
  active boolean default null,
  size   integer default 50
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if list_ai_runs.chat is not null and not "better_supabase"."ai_chat_can_read"(list_ai_runs.chat) then
    raise exception 'No chat %', list_ai_runs.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'chat_id', y."chat_id", 'owner_id', y."owner_id", 'assistant_message_id', y."assistant_message_id", 'stream_id', y."stream_id", 'engine', y."engine", 'external_run_id', y."external_run_id", 'organization_id', y."tenant_id", 'model', y."model", 'status', y."status", 'usage', y."usage", 'provider', y."provider", 'response_model', y."response_model", 'finish_reason', y."finish_reason", 'input_tokens', y."input_tokens", 'output_tokens', y."output_tokens", 'cache_read_tokens', y."cache_read_tokens", 'cache_write_tokens', y."cache_write_tokens", 'reasoning_tokens', y."reasoning_tokens", 'cost_micro_usd', y."cost_micro_usd", 'error', y."error", 'started_at', y."started_at", 'ended_at', y."ended_at", 'parent_run_id', y."parent_run_id", 'actor_kind', y."actor_kind", 'actor_id', y."actor_id", 'agent_id', y."agent_id", 'agent_name', (select ag."name" from "better_supabase"."agents" ag where ag."id" = (case when y."agent_id" ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then y."agent_id"::uuid end) and ag."tenant_id" = y."tenant_id")) order by y."started_at" desc), '[]'::jsonb)
    from (
      select * from "better_supabase"."ai_runs" x
      where (
          case when list_ai_runs.chat is not null then x."chat_id" = list_ai_runs.chat
          else coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or x."owner_id" = (select auth.uid()) end
        )
        and (
          list_ai_runs.active is null
          or (x."status" in ('queued', 'running', 'cancel_requested')) = list_ai_runs.active
        )
      order by x."started_at" desc
      limit least(greatest(coalesce(list_ai_runs.size, 50), 1), 200)
    ) y
  );
end;
$$;

revoke execute
  on function "better_supabase"."list_ai_runs"(uuid, boolean, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_ai_runs"(uuid, boolean, integer)
  to authenticated, service_role;

-- What each user of a tenant spent on runs, most expensive first, for the
-- runs that started in since (inclusive) to until (exclusive), runs of
-- deleted chats included. ai_runs is readable by its owner only, so this is
-- the one read across a tenant ('ai_chat.manage'). Token counts come from
-- the typed columns, or the usage keys of a run recorded before them; a key
-- that is not a number counts as zero.
create or replace function "better_supabase"."ai_usage_by_user" (
  tenant uuid,
  since  timestamptz default null,
  until  timestamptz default null,
  size   integer     default 50
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', ai_usage_by_user.tenant, 'ai_chat.manage'), false)) then
    raise exception 'You may not read usage here' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object(
      'user_id', u.user_id,
      'runs', u.runs,
      'failed', u.failed,
      'input_tokens', u.input_tokens,
      'output_tokens', u.output_tokens,
      'cache_read_tokens', u.cache_read_tokens,
      'cache_write_tokens', u.cache_write_tokens,
      'reasoning_tokens', u.reasoning_tokens,
      'cost_micro_usd', u.cost_micro_usd,
      'last_run_at', u.last_run_at
    ) order by u.cost_micro_usd desc, u.runs desc, u.user_id), '[]'::jsonb)
    from (
      select
        x."owner_id" as user_id,
        count(*) as runs,
        count(*) filter (where x."status" = 'failed') as failed,
        coalesce(sum(coalesce(x."input_tokens", case when jsonb_typeof(x."usage" -> 'inputTokens') = 'number' then greatest(round((x."usage" ->> 'inputTokens')::numeric), 0)::bigint end)), 0)::bigint as input_tokens,
        coalesce(sum(coalesce(x."output_tokens", case when jsonb_typeof(x."usage" -> 'outputTokens') = 'number' then greatest(round((x."usage" ->> 'outputTokens')::numeric), 0)::bigint end)), 0)::bigint as output_tokens,
        coalesce(sum(coalesce(x."cache_read_tokens", case when jsonb_typeof(x."usage" -> 'cacheReadTokens') = 'number' then greatest(round((x."usage" ->> 'cacheReadTokens')::numeric), 0)::bigint end, case when jsonb_typeof(x."usage" -> 'cachedInputTokens') = 'number' then greatest(round((x."usage" ->> 'cachedInputTokens')::numeric), 0)::bigint end)), 0)::bigint as cache_read_tokens,
        coalesce(sum(coalesce(x."cache_write_tokens", case when jsonb_typeof(x."usage" -> 'cacheWriteTokens') = 'number' then greatest(round((x."usage" ->> 'cacheWriteTokens')::numeric), 0)::bigint end)), 0)::bigint as cache_write_tokens,
        coalesce(sum(coalesce(x."reasoning_tokens", case when jsonb_typeof(x."usage" -> 'reasoningTokens') = 'number' then greatest(round((x."usage" ->> 'reasoningTokens')::numeric), 0)::bigint end)), 0)::bigint as reasoning_tokens,
        coalesce(sum(x."cost_micro_usd"), 0)::bigint as cost_micro_usd,
        max(x."started_at") as last_run_at
      from "better_supabase"."ai_runs" x
      where x."tenant_id" = ai_usage_by_user.tenant
        and (ai_usage_by_user.since is null or x."started_at" >= ai_usage_by_user.since)
        and (ai_usage_by_user.until is null or x."started_at" < ai_usage_by_user.until)
      group by x."owner_id"
      order by cost_micro_usd desc, runs desc, user_id
      limit least(greatest(coalesce(ai_usage_by_user.size, 50), 1), 500)
    ) u
  );
end;
$$;

revoke execute
  on function "better_supabase"."ai_usage_by_user"(uuid, timestamptz, timestamptz, integer)
  from public, anon;

grant execute
  on function "better_supabase"."ai_usage_by_user"(uuid, timestamptz, timestamptz, integer)
  to authenticated, service_role;

-- Records the durable engine's run id on a run claimed before the engine
-- started (the service role only).
create or replace function "better_supabase"."attach_ai_run" (
  run             uuid,
  external_run_id text
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_count integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  update "better_supabase"."ai_runs" x set "external_run_id" = attach_ai_run.external_run_id
  where x."id" = attach_ai_run.run;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;

revoke execute
  on function "better_supabase"."attach_ai_run"(uuid, text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."attach_ai_run"(uuid, text) to service_role;

-- The caller's undecided approvals across chats, newest first, with the
-- chat's title: the approval inbox.
create or replace function "better_supabase"."list_pending_ai_tool_approvals" (
  size integer default 50
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(y.approval order by y.created desc), '[]'::jsonb)
  from (
    select jsonb_build_object('approval_id', x."approval_id", 'chat_id', x."chat_id", 'run_id', x."run_id", 'message_id', x."message_id", 'tool', x."tool", 'tool_call_id', x."tool_call_id", 'input', x."input", 'decision', x."decision", 'reason', x."reason", 'signature', x."signature", 'decided_by', x."decided_by", 'decided_at', x."decided_at", 'request_id', x."request_id", 'consumed_at', x."consumed_at", 'created_at', x."created_at") || jsonb_build_object('chat_title', c."title") as approval, x."created_at" as created
    from "better_supabase"."ai_tool_approvals" x
    join "better_supabase"."ai_chats" c on c."id" = x."chat_id"
    where x."owner_id" = (select auth.uid()) and x."decision" is null
    order by x."created_at" desc
    limit least(greatest(coalesce(list_pending_ai_tool_approvals.size, 50), 1), 200)
  ) y;
$$;

revoke execute
  on function "better_supabase"."list_pending_ai_tool_approvals"(integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_pending_ai_tool_approvals"(integer)
  to authenticated, service_role;

-- Records one step of a run's progress (the service role only). step holds
-- key (the idempotency key), label, status and detail; a retry with the same
-- key updates the row and merges detail.
create or replace function "better_supabase"."record_ai_run_step" (
  run  uuid,
  step jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."ai_runs";
  v_row "better_supabase"."ai_run_steps";
  v_status text := coalesce(record_ai_run_step.step ->> 'status', 'running');
  v_detail jsonb := coalesce(record_ai_run_step.step -> 'detail', '{}'::jsonb);
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = record_ai_run_step.run;
  if not found then
    raise exception 'No run %', record_ai_run_step.run using errcode = 'P0002', hint = 'AI_RUN_NOT_FOUND';
  end if;
  if nullif(record_ai_run_step.step ->> 'key', '') is null
    or v_status not in ('running', 'done', 'error', 'skipped')
    or jsonb_typeof(v_detail) <> 'object' then
    raise exception 'A step needs a key, a status of running, done, error or skipped and an object detail' using errcode = '22023', hint = 'AI_RUN_STEP_INVALID';
  end if;
  insert into "better_supabase"."ai_run_steps" ("run_id", "chat_id", "owner_id", "step_key", "label", "status", "detail", "ended_at")
  values (
    v_run."id", v_run."chat_id", v_run."owner_id", record_ai_run_step.step ->> 'key',
    coalesce(nullif(record_ai_run_step.step ->> 'label', ''), record_ai_run_step.step ->> 'key'),
    v_status, v_detail, case when v_status <> 'running' then now() end
  )
  on conflict ("run_id", "step_key") do update set
    "label" = coalesce(nullif(record_ai_run_step.step ->> 'label', ''), "better_supabase"."ai_run_steps"."label"),
    "status" = excluded."status",
    "detail" = "better_supabase"."ai_run_steps"."detail" || excluded."detail",
    "ended_at" = case when excluded."status" <> 'running' then coalesce("better_supabase"."ai_run_steps"."ended_at", now()) end
  returning * into v_row;
  if v_run."chat_id" is not null then
    perform "better_supabase"."ai_chat_notify"(v_run."chat_id", null, 'run.step', jsonb_build_object('runId', v_run."id", 'key', v_row."step_key", 'status', v_row."status"), false);
  end if;
  return jsonb_build_object('id', v_row."id", 'run_id', v_row."run_id", 'chat_id', v_row."chat_id", 'step_key', v_row."step_key", 'label', v_row."label", 'status', v_row."status", 'detail', v_row."detail", 'started_at', v_row."started_at", 'ended_at', v_row."ended_at");
end;
$$;

revoke execute
  on function "better_supabase"."record_ai_run_step"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."record_ai_run_step"(uuid, jsonb) to service_role;

-- A run's steps in the order they started.
create or replace function "better_supabase"."list_ai_run_steps" (
  run uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_run "better_supabase"."ai_runs";
begin
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = list_ai_run_steps.run;
  if not found or not (
    coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or v_run."owner_id" = (select auth.uid())
    or (v_run."chat_id" is not null and "better_supabase"."ai_chat_can_read"(v_run."chat_id"))
  ) then
    raise exception 'No run %', list_ai_run_steps.run using errcode = 'P0002', hint = 'AI_RUN_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'run_id', x."run_id", 'chat_id', x."chat_id", 'step_key', x."step_key", 'label', x."label", 'status', x."status", 'detail', x."detail", 'started_at', x."started_at", 'ended_at', x."ended_at") order by x."started_at", x."id"), '[]'::jsonb)
    from "better_supabase"."ai_run_steps" x where x."run_id" = v_run."id"
  );
end;
$$;

revoke execute on function "better_supabase"."list_ai_run_steps"(uuid) from public, anon;

grant execute on function "better_supabase"."list_ai_run_steps"(uuid) to authenticated, service_role;

-- The first per_run steps of many runs in one read, each run's steps in the
-- order they started. A run that is missing or in a chat the caller cannot
-- read is left out instead of failing the batch.
create or replace function "better_supabase"."list_ai_run_steps_for" (
  runs    uuid[],
  per_run integer default 50
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  with readable_chats as materialized (
    select c.chat
    from (
      select distinct x."chat_id" as chat from "better_supabase"."ai_runs" x where x."id" = any (list_ai_run_steps_for.runs)
    ) c
    where "better_supabase"."ai_chat_can_read"(c.chat)
  ),
  ranked as (
    select x.*, row_number() over (partition by x."run_id" order by x."started_at", x."id") as step_rank
    from "better_supabase"."ai_run_steps" x
    join "better_supabase"."ai_runs" r on r."id" = x."run_id"
    where x."run_id" = any (list_ai_run_steps_for.runs)
      and r."chat_id" in (select chat from readable_chats)
  )
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'run_id', x."run_id", 'chat_id', x."chat_id", 'step_key', x."step_key", 'label', x."label", 'status', x."status", 'detail', x."detail", 'started_at', x."started_at", 'ended_at', x."ended_at") order by x."run_id", x.step_rank), '[]'::jsonb)
  from ranked x
  where x.step_rank <= greatest(coalesce(list_ai_run_steps_for.per_run, 50), 1)
$$;

revoke execute
  on function "better_supabase"."list_ai_run_steps_for"(uuid[], integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_ai_run_steps_for"(uuid[], integer)
  to authenticated, service_role;

-- Deletes moderation events older than 180 days
-- (options.moderationRetention), at most batch per call, and returns how many.
create or replace function "better_supabase"."purge_ai_moderation_events" (
  batch integer default 1000
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_count integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server purges moderation events' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  with doomed as (
    select x."id" from "better_supabase"."ai_moderation_events" x
    where x."created_at" < now() - interval '180 days'
      and not "better_supabase"."is_held_memo"('ai_moderation_events', (x."tenant_id")::text)
    limit greatest(coalesce(purge_ai_moderation_events.batch, 1000), 1)
  )
  delete from "better_supabase"."ai_moderation_events" m using doomed where m."id" = doomed."id";
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

revoke execute
  on function "better_supabase"."purge_ai_moderation_events"(integer)
  from public, anon, authenticated;

grant execute on function "better_supabase"."purge_ai_moderation_events"(integer) to service_role;

-- A harness session's state, or null (the service role only). Experimental.
create or replace function "better_supabase"."get_ai_harness_session" (
  chat    uuid,
  harness text
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_row "better_supabase"."ai_harness_sessions";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_row from "better_supabase"."ai_harness_sessions" x
  where x."chat_id" = get_ai_harness_session.chat and x."harness_id" = get_ai_harness_session.harness;
  if not found then
    return null;
  end if;
  return jsonb_build_object('chat_id', v_row."chat_id", 'harness_id', v_row."harness_id", 'owner_id', v_row."owner_id", 'resume_state', v_row."resume_state", 'continue_state', v_row."continue_state", 'sandbox_id', (select y."sandbox_id" from "better_supabase"."ai_sandboxes" y where y."chat_id" = v_row."chat_id" and y."harness_id" = v_row."harness_id" and y."status" <> 'stopped' order by y."last_used_at" desc limit 1), 'status', v_row."status", 'lock_holder', v_row."lock_holder", 'lock_expires_at', v_row."lock_expires_at", 'last_active_at', v_row."last_active_at", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."get_ai_harness_session"(uuid, text)
  from public, anon, authenticated;

grant execute on function "better_supabase"."get_ai_harness_session"(uuid, text) to service_role;

-- Saves a harness session (the service role only). fields may set
-- resume_state, continue_state, sandbox_id (with sandbox_provider) and
-- status; a key that is absent keeps its value. sandbox_id registers the
-- session's sandbox in ai_sandboxes, and null marks it stopped. A session
-- locked by another holder raises AI_HARNESS_LOCKED.
create or replace function "better_supabase"."upsert_ai_harness_session" (
  chat    uuid,
  harness text,
  fields  jsonb,
  holder  text  default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat "better_supabase"."ai_chats";
  v_row "better_supabase"."ai_harness_sessions";
  v_status text := upsert_ai_harness_session.fields ->> 'status';
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  if nullif(upsert_ai_harness_session.harness, '') is null then
    raise exception 'A harness session needs a harness id' using errcode = '22023', hint = 'AI_HARNESS_INVALID';
  end if;
  if jsonb_typeof(upsert_ai_harness_session.fields) is distinct from 'object'
    or (v_status is not null and v_status not in ('active', 'idle', 'stopped', 'error')) then
    raise exception 'fields must be an object and status active, idle, stopped or error' using errcode = '22023', hint = 'AI_HARNESS_INVALID';
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = upsert_ai_harness_session.chat;
  if not found then
    raise exception 'No chat %', upsert_ai_harness_session.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  insert into "better_supabase"."ai_harness_sessions" ("chat_id", "harness_id", "owner_id")
  values (v_chat."id", upsert_ai_harness_session.harness, v_chat."owner_id")
  on conflict ("chat_id", "harness_id") do nothing;
  select * into v_row from "better_supabase"."ai_harness_sessions" x
  where x."chat_id" = v_chat."id" and x."harness_id" = upsert_ai_harness_session.harness
  for update;
  if v_row."lock_expires_at" > now() and v_row."lock_holder" is distinct from upsert_ai_harness_session.holder then
    raise exception 'Harness session % is locked', upsert_ai_harness_session.harness using errcode = '55P03', hint = 'AI_HARNESS_LOCKED';
  end if;
  update "better_supabase"."ai_harness_sessions" x set
    "resume_state" = case when upsert_ai_harness_session.fields ? 'resume_state' then upsert_ai_harness_session.fields -> 'resume_state' else x."resume_state" end,
    "continue_state" = case when upsert_ai_harness_session.fields ? 'continue_state' then upsert_ai_harness_session.fields -> 'continue_state' else x."continue_state" end,
    -- A save without a status is a turn using the sandbox: an idle session
    -- turns active again.
    "status" = coalesce(v_status, case when x."status" = 'idle' then 'active' else x."status" end),
    "last_active_at" = now(),
    "updated_at" = now()
  where x."chat_id" = v_row."chat_id" and x."harness_id" = v_row."harness_id"
  returning * into v_row;
  if upsert_ai_harness_session.fields ? 'sandbox_id' then
    if nullif(upsert_ai_harness_session.fields ->> 'sandbox_id', '') is null then
      update "better_supabase"."ai_sandboxes" y set "status" = 'stopped', "stopped_at" = now(), "updated_at" = now()
      where y."chat_id" = v_row."chat_id" and y."harness_id" = v_row."harness_id" and y."status" <> 'stopped';
    else
      insert into "better_supabase"."ai_sandboxes" as cur ("tenant_id", "user_id", "chat_id", "harness_id", "provider", "sandbox_id")
      values (v_chat."tenant_id", v_chat."owner_id", v_chat."id", v_row."harness_id", coalesce(nullif(upsert_ai_harness_session.fields ->> 'sandbox_provider', ''), 'harness'), upsert_ai_harness_session.fields ->> 'sandbox_id')
      on conflict ("provider", "sandbox_id") do update set
        "chat_id" = excluded."chat_id",
        "harness_id" = excluded."harness_id",
        "status" = 'running',
        "error" = null,
        "stopped_at" = null,
        "last_used_at" = now(),
        "updated_at" = now()
      where (cur."tenant_id" = excluded."tenant_id" or (cur."tenant_id" is null and excluded."tenant_id" is null));
      if not found then
        raise exception 'sandbox % belongs to another tenant', upsert_ai_harness_session.fields ->> 'sandbox_id' using errcode = '42501', hint = 'AI_SANDBOX_FORBIDDEN';
      end if;
    end if;
  elsif upsert_ai_harness_session.fields ->> 'status' is null then
    update "better_supabase"."ai_sandboxes" y set "last_used_at" = now(), "updated_at" = now()
    where y."chat_id" = v_row."chat_id" and y."harness_id" = v_row."harness_id" and y."status" = 'running';
  end if;
  return jsonb_build_object('chat_id', v_row."chat_id", 'harness_id', v_row."harness_id", 'owner_id', v_row."owner_id", 'resume_state', v_row."resume_state", 'continue_state', v_row."continue_state", 'sandbox_id', (select y."sandbox_id" from "better_supabase"."ai_sandboxes" y where y."chat_id" = v_row."chat_id" and y."harness_id" = v_row."harness_id" and y."status" <> 'stopped' order by y."last_used_at" desc limit 1), 'status', v_row."status", 'lock_holder', v_row."lock_holder", 'lock_expires_at', v_row."lock_expires_at", 'last_active_at', v_row."last_active_at", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;

revoke execute
  on function "better_supabase"."upsert_ai_harness_session"(uuid, text, jsonb, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."upsert_ai_harness_session"(uuid, text, jsonb, text)
  to service_role;

-- Takes a harness session's lock for ttl_seconds (the service role only):
-- true when the caller holds it, false when another holder does.
create or replace function "better_supabase"."lock_ai_harness_session" (
  chat        uuid,
  harness     text,
  holder      text,
  ttl_seconds integer default 300
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_chat "better_supabase"."ai_chats";
  v_row "better_supabase"."ai_harness_sessions";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  if nullif(lock_ai_harness_session.harness, '') is null then
    raise exception 'A harness session needs a harness id' using errcode = '22023', hint = 'AI_HARNESS_INVALID';
  end if;
  if nullif(lock_ai_harness_session.holder, '') is null
    or coalesce(lock_ai_harness_session.ttl_seconds, 0) not between 1 and 86400 then
    raise exception 'A lock needs a holder and a ttl between 1 and 86400 seconds' using errcode = '22023', hint = 'AI_HARNESS_INVALID';
  end if;
  select * into v_chat from "better_supabase"."ai_chats" x where x."id" = lock_ai_harness_session.chat;
  if not found then
    raise exception 'No chat %', lock_ai_harness_session.chat using errcode = 'P0002', hint = 'AI_CHAT_NOT_FOUND';
  end if;
  insert into "better_supabase"."ai_harness_sessions" ("chat_id", "harness_id", "owner_id")
  values (v_chat."id", lock_ai_harness_session.harness, v_chat."owner_id")
  on conflict ("chat_id", "harness_id") do nothing;
  select * into v_row from "better_supabase"."ai_harness_sessions" x
  where x."chat_id" = v_chat."id" and x."harness_id" = lock_ai_harness_session.harness
  for update;
  if v_row."lock_expires_at" > now() and v_row."lock_holder" is distinct from lock_ai_harness_session.holder then
    return false;
  end if;
  update "better_supabase"."ai_harness_sessions" x set
    "lock_holder" = lock_ai_harness_session.holder,
    "lock_expires_at" = now() + make_interval(secs => lock_ai_harness_session.ttl_seconds),
    "updated_at" = now()
  where x."chat_id" = v_row."chat_id" and x."harness_id" = v_row."harness_id";
  return true;
end;
$$;

revoke execute
  on function "better_supabase"."lock_ai_harness_session"(uuid, text, text, integer)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."lock_ai_harness_session"(uuid, text, text, integer)
  to service_role;

-- Releases a harness session's lock when holder holds it (the service role only).
create or replace function "better_supabase"."unlock_ai_harness_session" (
  chat    uuid,
  harness text,
  holder  text
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_count integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  update "better_supabase"."ai_harness_sessions" x set "lock_holder" = null, "lock_expires_at" = null, "updated_at" = now()
  where x."chat_id" = unlock_ai_harness_session.chat
    and x."harness_id" = unlock_ai_harness_session.harness
    and x."lock_holder" = unlock_ai_harness_session.holder;
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;

revoke execute
  on function "better_supabase"."unlock_ai_harness_session"(uuid, text, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."unlock_ai_harness_session"(uuid, text, text)
  to service_role;

-- Sets a run's parent run (a run an agent started from another), who started
-- it (actor_kind and actor_id) and the agent that runs it (agent_id), the
-- service role only. A key left out of fields keeps its value; null clears it.
create or replace function "better_supabase"."update_ai_run" (
  run    uuid,
  fields jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."ai_runs";
  v_parent "better_supabase"."ai_runs";
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = update_ai_run.run for update;
  if not found then
    raise exception 'No run %', update_ai_run.run using errcode = 'P0002', hint = 'AI_RUN_NOT_FOUND';
  end if;
  if jsonb_typeof(update_ai_run.fields) is distinct from 'object' then
    raise exception 'fields must be an object' using errcode = '22023', hint = 'AI_RUN_INVALID';
  end if;
  if update_ai_run.fields ->> 'parent_run_id' is not null then
    select * into v_parent from "better_supabase"."ai_runs" x where x."id" = (update_ai_run.fields ->> 'parent_run_id')::uuid;
    if not found then
      raise exception 'No run %', update_ai_run.fields ->> 'parent_run_id' using errcode = 'P0002', hint = 'AI_RUN_NOT_FOUND';
    end if;
    if v_parent."tenant_id" is distinct from v_run."tenant_id" then
      raise exception 'A parent run belongs to the run''s organization' using errcode = '22023', hint = 'AI_RUN_INVALID';
    end if;
    if exists (
      with recursive up (id, parent, depth) as (
        select v_parent."id", v_parent."parent_run_id", 1
        union all
        select x."id", x."parent_run_id", up.depth + 1
        from "better_supabase"."ai_runs" x join up on x."id" = up.parent
        where up.depth < 100
      )
      select 1 from up where up.id = v_run."id"
    ) then
      raise exception 'A run can''t be its own ancestor' using errcode = '22023', hint = 'AI_RUN_INVALID';
    end if;
  end if;
  if update_ai_run.fields ->> 'actor_kind' is not null and update_ai_run.fields ->> 'actor_kind' not in ('user', 'agent', 'service', 'workflow', 'schedule') then
    raise exception 'An actor kind is user, agent, service, workflow or schedule, not %', update_ai_run.fields ->> 'actor_kind' using errcode = '22023', hint = 'AI_RUN_INVALID';
  end if;
  update "better_supabase"."ai_runs" x set
    "parent_run_id" = case when update_ai_run.fields ? 'parent_run_id' then (update_ai_run.fields ->> 'parent_run_id')::uuid else x."parent_run_id" end,
    "actor_kind" = case when update_ai_run.fields ? 'actor_kind' then (update_ai_run.fields ->> 'actor_kind') else x."actor_kind" end,
    "actor_id" = case when update_ai_run.fields ? 'actor_id' then (update_ai_run.fields ->> 'actor_id') else x."actor_id" end,
    "agent_id" = case when update_ai_run.fields ? 'agent_id' then (update_ai_run.fields ->> 'agent_id') else x."agent_id" end,
    "id" = x."id"
  where x."id" = v_run."id"
  returning * into v_run;
  return jsonb_build_object('id', v_run."id", 'parent_run_id', v_run."parent_run_id", 'actor_kind', v_run."actor_kind", 'actor_id', v_run."actor_id", 'agent_id', v_run."agent_id");
end;
$$;

revoke execute
  on function "better_supabase"."update_ai_run"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."update_ai_run"(uuid, jsonb) to service_role;

-- Appends one event to a run (the service role only). event holds kind (such
-- as tool_call, tool_result, error, status or handoff), payload, and
-- optionally key, agent_id, tool and tool_call_id. The event gets the run's
-- next sequence; a retry with the same key returns the stored event.
create or replace function "better_supabase"."record_ai_run_event" (
  run   uuid,
  event jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."ai_runs";
  v_row "better_supabase"."ai_run_events";
  v_seq integer;
  v_kind text := record_ai_run_event.event ->> 'kind';
  v_payload jsonb := coalesce(record_ai_run_event.event -> 'payload', '{}'::jsonb);
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  -- The lock on the run orders its events.
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = record_ai_run_event.run for update;
  if not found then
    raise exception 'No run %', record_ai_run_event.run using errcode = 'P0002', hint = 'AI_RUN_NOT_FOUND';
  end if;
  if v_kind is null or v_kind !~ '^[a-z][a-z0-9_.-]{0,99}$' or jsonb_typeof(v_payload) <> 'object' then
    raise exception 'An event needs a lowercase kind and an object payload' using errcode = '22023', hint = 'AI_RUN_EVENT_INVALID';
  end if;
  if record_ai_run_event.event ->> 'key' is not null then
    select * into v_row from "better_supabase"."ai_run_events" x where x."run_id" = v_run."id" and x."event_key" = record_ai_run_event.event ->> 'key';
    if found then
      return jsonb_build_object('id', v_row."id", 'run_id', v_row."run_id", 'chat_id', v_row."chat_id", 'seq', v_row."seq", 'kind', v_row."kind", 'event_key', v_row."event_key", 'agent_id', v_row."agent_id", 'tool', v_row."tool", 'tool_call_id', v_row."tool_call_id", 'payload', v_row."payload", 'created_at', v_row."created_at");
    end if;
  end if;
  select coalesce(max(x."seq"), 0) + 1 into v_seq from "better_supabase"."ai_run_events" x where x."run_id" = v_run."id";
  insert into "better_supabase"."ai_run_events" ("run_id", "tenant_id", "chat_id", "owner_id", "seq", "kind", "event_key", "agent_id", "tool", "tool_call_id", "payload")
  values (
    v_run."id", v_run."tenant_id", v_run."chat_id", v_run."owner_id", v_seq, v_kind,
    record_ai_run_event.event ->> 'key', record_ai_run_event.event ->> 'agent_id', record_ai_run_event.event ->> 'tool', record_ai_run_event.event ->> 'tool_call_id',
    v_payload
  )
  returning * into v_row;
  if v_run."chat_id" is not null then
    perform "better_supabase"."ai_chat_notify"(v_run."chat_id", null, 'run.event', jsonb_build_object('runId', v_run."id", 'seq', v_row."seq", 'kind', v_row."kind"), false);
  end if;
  return jsonb_build_object('id', v_row."id", 'run_id', v_row."run_id", 'chat_id', v_row."chat_id", 'seq', v_row."seq", 'kind', v_row."kind", 'event_key', v_row."event_key", 'agent_id', v_row."agent_id", 'tool', v_row."tool", 'tool_call_id', v_row."tool_call_id", 'payload', v_row."payload", 'created_at', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."record_ai_run_event"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."record_ai_run_event"(uuid, jsonb) to service_role;

-- A run's events in sequence order, after the sequence after (exclusive),
-- at most size (200 by default, 1000 at most).
create or replace function "better_supabase"."list_ai_run_events" (
  run   uuid,
  after integer default null,
  size  integer default 200
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_run "better_supabase"."ai_runs";
begin
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = list_ai_run_events.run;
  if not found or not (
    coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or v_run."owner_id" = (select auth.uid())
    or (v_run."chat_id" is not null and "better_supabase"."ai_chat_can_read"(v_run."chat_id"))
  ) then
    raise exception 'No run %', list_ai_run_events.run using errcode = 'P0002', hint = 'AI_RUN_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', y."id", 'run_id', y."run_id", 'chat_id', y."chat_id", 'seq', y."seq", 'kind', y."kind", 'event_key', y."event_key", 'agent_id', y."agent_id", 'tool', y."tool", 'tool_call_id', y."tool_call_id", 'payload', y."payload", 'created_at', y."created_at") order by y."seq"), '[]'::jsonb)
    from (
      select * from "better_supabase"."ai_run_events" x
      where x."run_id" = v_run."id"
        and (list_ai_run_events.after is null or x."seq" > list_ai_run_events.after)
      order by x."seq"
      limit least(greatest(coalesce(list_ai_run_events.size, 200), 1), 1000)
    ) y
  );
end;
$$;

revoke execute
  on function "better_supabase"."list_ai_run_events"(uuid, integer, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_ai_run_events"(uuid, integer, integer)
  to authenticated, service_role;

-- Records that the run's agent handed it to another agent (the service role
-- only): handoff holds to_agent_id, and optionally from_agent_id (the run's
-- agent by default), reason and metadata. The run's agent becomes the target,
-- and a handoff event takes the next sequence.
create or replace function "better_supabase"."record_ai_run_handoff" (
  run     uuid,
  handoff jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_variable
declare
  v_run "better_supabase"."ai_runs";
  v_row "better_supabase"."ai_run_handoffs";
  v_from text;
  v_metadata jsonb := coalesce(record_ai_run_handoff.handoff -> 'metadata', '{}'::jsonb);
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'Only the server records this' using errcode = '42501', hint = 'AI_CHAT_FORBIDDEN';
  end if;
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = record_ai_run_handoff.run;
  if not found then
    raise exception 'No run %', record_ai_run_handoff.run using errcode = 'P0002', hint = 'AI_RUN_NOT_FOUND';
  end if;
  v_from := coalesce(record_ai_run_handoff.handoff ->> 'from_agent_id', v_run."agent_id");
  if nullif(record_ai_run_handoff.handoff ->> 'to_agent_id', '') is null or jsonb_typeof(v_metadata) <> 'object'
    or record_ai_run_handoff.handoff ->> 'to_agent_id' is not distinct from v_from then
    raise exception 'A handoff needs a to_agent_id other than the agent handing over, and an object metadata' using errcode = '22023', hint = 'AI_RUN_HANDOFF_INVALID';
  end if;
  insert into "better_supabase"."ai_run_handoffs" ("run_id", "tenant_id", "owner_id", "from_agent_id", "to_agent_id", "reason", "metadata")
  values (
    v_run."id", v_run."tenant_id", v_run."owner_id", v_from,
    record_ai_run_handoff.handoff ->> 'to_agent_id', record_ai_run_handoff.handoff ->> 'reason', v_metadata
  )
  returning * into v_row;
  update "better_supabase"."ai_runs" x set "agent_id" = v_row."to_agent_id" where x."id" = v_run."id";
  perform "better_supabase"."record_ai_run_event"(v_run."id", jsonb_build_object(
    'kind', 'handoff', 'agent_id', v_from,
    'payload', jsonb_build_object('handoffId', v_row."id", 'fromAgentId', v_from, 'toAgentId', v_row."to_agent_id")
  ));
  return jsonb_build_object('id', v_row."id", 'run_id', v_row."run_id", 'from_agent_id', v_row."from_agent_id", 'to_agent_id', v_row."to_agent_id", 'reason', v_row."reason", 'metadata', v_row."metadata", 'created_at', v_row."created_at");
end;
$$;

revoke execute
  on function "better_supabase"."record_ai_run_handoff"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."record_ai_run_handoff"(uuid, jsonb) to service_role;

-- A run's handoffs, oldest first.
create or replace function "better_supabase"."list_ai_run_handoffs" (
  run uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_run "better_supabase"."ai_runs";
begin
  select * into v_run from "better_supabase"."ai_runs" x where x."id" = list_ai_run_handoffs.run;
  if not found or not (
    coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or v_run."owner_id" = (select auth.uid())
    or (v_run."chat_id" is not null and "better_supabase"."ai_chat_can_read"(v_run."chat_id"))
  ) then
    raise exception 'No run %', list_ai_run_handoffs.run using errcode = 'P0002', hint = 'AI_RUN_NOT_FOUND';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'run_id', x."run_id", 'from_agent_id', x."from_agent_id", 'to_agent_id', x."to_agent_id", 'reason', x."reason", 'metadata', x."metadata", 'created_at', x."created_at") order by x."created_at", x."id"), '[]'::jsonb)
    from "better_supabase"."ai_run_handoffs" x where x."run_id" = v_run."id"
  );
end;
$$;

revoke execute on function "better_supabase"."list_ai_run_handoffs"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_ai_run_handoffs"(uuid)
  to authenticated, service_role;

-- A chat's readers join ai-chat:{chatId}; each user joins
-- ai-chats:{userId} for their sidebar. Payloads carry ids only.
create policy bsb_ai_chat_receive on realtime.messages
  for select
  to authenticated
  using (realtime.messages.extension = 'broadcast'
        and (select realtime.topic()) like 'ai-chat:%'
        and substr((select realtime.topic()), 9) ~
          '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
        and "better_supabase"."ai_chat_can_read"(substr((select realtime.topic()), 9)::uuid));

create policy bsb_ai_chats_receive on realtime.messages
  for select
  to authenticated
  using (realtime.messages.extension = 'broadcast'
        and (select realtime.topic()) = 'ai-chats:' || (select auth.uid())::text);

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."ai_projects"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."ai_projects"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."ai_projects"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."ai_projects"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."ai_chats"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()))
    or ("tenant_id" = any(array(select better_supabase.tenant_ids_with('ai_chat.read'))))
    or
      (("better_supabase"."ai_chats"."visibility" <> 'private' and exists (select 1 from
      "better_supabase"."ai_chat_participants" pa
      where pa."chat_id" = "better_supabase"."ai_chats"."id" and
      (((pa."kind"::text = 'user' and pa."user_id" = (select auth.uid())) or (pa."kind"::text =
      'team' and exists (select 1 from "better_supabase"."team_members" tm
      where tm."team_id"::text = pa."team_id"::text and tm."user_id" = (select auth.uid())))) or
      (pa."kind"::text = 'customer' and pa."customer_id" = (select auth.uid()) and
      (("better_supabase"."ai_chats"."tenant_id")::text, ('ai-chat')::text,
      ("better_supabase"."ai_chats"."id"::text)::text) in
      (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read')
      g))))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."ai_chats"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."ai_chats"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."ai_chats"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."ai_runs"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."ai_runs"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."ai_runs"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."ai_runs"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."ai_tool_approvals"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."ai_tool_approvals"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."ai_tool_approvals"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."ai_tool_approvals"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."ai_run_events"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."ai_run_events"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."ai_run_events"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."ai_run_events"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."ai_run_handoffs"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("owner_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."ai_run_handoffs"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."ai_run_handoffs"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."ai_run_handoffs"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."ai_sandboxes"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or
      ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select
      better_supabase.tenant_ids_with('ai_chat.manage'))))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."ai_sandboxes"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."ai_sandboxes"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."ai_sandboxes"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "ai_projects_tenant_idx" on "better_supabase"."ai_projects" ("tenant_id");

create trigger bsb_updated_at
  before update on "better_supabase"."ai_projects"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."ai_chats"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."ai_tool_policies"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."ai_message_feedback"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."ai_sandboxes"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

create trigger bsb_updated_at
  before update on "better_supabase"."ai_harness_sessions"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What ai-chat declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_ai_chat"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"ai-chat","level":3,"operations":{"read":"ai_chat.read","create":"ai_chat.create","share":"ai_chat.share","moderate":"ai_chat.moderate","manage":"ai_chat.manage"},"tables":[
  {"name":"better_supabase.ai_projects","table":"\"better_supabase\".\"ai_projects\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_chats","table":"\"better_supabase\".\"ai_chats\"","user":"owner_id","tenant":"tenant_id","omit":["search_tsv"],"record":{"type":"subject_type","id":"subject_id","tenant":"tenant_id"}},
  {"name":"better_supabase.ai_chat_participants","table":"\"better_supabase\".\"ai_chat_participants\"","user":"user_id"},
  {"name":"better_supabase.ai_chat_links","table":"\"better_supabase\".\"ai_chat_links\"","user":"created_by","omit":["salt"]},
  {"name":"better_supabase.ai_messages","table":"\"better_supabase\".\"ai_messages\"","user":"owner_id","omit":["search_tsv"]},
  {"name":"better_supabase.ai_runs","table":"\"better_supabase\".\"ai_runs\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_tool_approvals","table":"\"better_supabase\".\"ai_tool_approvals\"","user":"owner_id","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.ai_tool_policies","table":"\"better_supabase\".\"ai_tool_policies\"","tenant":"tenant_id"},
  {"name":"better_supabase.ai_pending_inputs","table":"\"better_supabase\".\"ai_pending_inputs\"","user":"owner_id"},
  {"name":"better_supabase.ai_message_feedback","table":"\"better_supabase\".\"ai_message_feedback\"","user":"user_id"},
  {"name":"better_supabase.ai_notice_receipts","table":"\"better_supabase\".\"ai_notice_receipts\"","user":"user_id"},
  {"name":"better_supabase.ai_chat_shares","table":"\"better_supabase\".\"ai_chat_shares\"","user":"created_by","omit":["token_hash"]},
  {"name":"better_supabase.ai_moderation_events","table":"\"better_supabase\".\"ai_moderation_events\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_run_steps","table":"\"better_supabase\".\"ai_run_steps\"","user":"owner_id"},
  {"name":"better_supabase.ai_run_events","table":"\"better_supabase\".\"ai_run_events\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_run_handoffs","table":"\"better_supabase\".\"ai_run_handoffs\"","user":"owner_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_sandboxes","table":"\"better_supabase\".\"ai_sandboxes\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.ai_harness_sessions","table":"\"better_supabase\".\"ai_harness_sessions\"","user":"owner_id"}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_ai_chat"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_ai_chat"() to service_role;

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.ai_chats deferrable initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"ai_chat","event_prefix":"ai_chat","archive_column":"archived_at"}');

create constraint trigger bsb_audit
  after insert or update or delete on better_supabase.ai_projects deferrable initially deferred
  for each row
  when
    (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true)
    is distinct from 'summary')
  execute function
    better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"ai_project","event_prefix":"ai_project","archive_column":"archived_at"}');

-- blocks.ai-chat.api: entry points for the Data API.
create schema if not exists "api";

grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."ai_chat_can_read" (
  chat uuid
)
  returns boolean
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."ai_chat_can_read"($1) $$;

revoke execute on function "api"."ai_chat_can_read"(uuid) from public, anon;

grant execute on function "api"."ai_chat_can_read"(uuid) to authenticated, service_role;

create or replace function "api"."create_ai_chat" (
  tenant uuid,
  fields jsonb default '{}'
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."create_ai_chat"($1, $2) $$;

revoke execute on function "api"."create_ai_chat"(uuid, jsonb) from public, anon;

grant execute on function "api"."create_ai_chat"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."update_ai_chat" (
  chat   uuid,
  fields jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."update_ai_chat"($1, $2) $$;

revoke execute on function "api"."update_ai_chat"(uuid, jsonb) from public, anon;

grant execute on function "api"."update_ai_chat"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."delete_ai_chat" (
  chat uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."delete_ai_chat"($1) $$;

revoke execute on function "api"."delete_ai_chat"(uuid) from public, anon;

grant execute on function "api"."delete_ai_chat"(uuid) to authenticated, service_role;

create or replace function "api"."get_ai_chat" (
  chat uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_ai_chat"($1) $$;

revoke execute on function "api"."get_ai_chat"(uuid) from public, anon;

grant execute on function "api"."get_ai_chat"(uuid) to authenticated, service_role;

create or replace function "api"."list_ai_chats" (
  tenant   uuid    default null,
  search   text    default null,
  project  uuid    default null,
  pinned   boolean default null,
  archived boolean default false,
  after    text    default null,
  size     integer default 50
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_chats"($1, $2, $3, $4, $5, $6, $7) $$;

revoke execute
  on function "api"."list_ai_chats"(uuid, text, uuid, boolean, boolean, text, integer)
  from public, anon;

grant execute
  on function "api"."list_ai_chats"(uuid, text, uuid, boolean, boolean, text, integer)
  to authenticated, service_role;

create or replace function "api"."upsert_ai_project" (
  id     uuid,
  tenant uuid,
  fields jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_ai_project"($1, $2, $3) $$;

revoke execute on function "api"."upsert_ai_project"(uuid, uuid, jsonb) from public, anon;

grant execute
  on function "api"."upsert_ai_project"(uuid, uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."delete_ai_project" (
  id uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."delete_ai_project"($1) $$;

revoke execute on function "api"."delete_ai_project"(uuid) from public, anon;

grant execute on function "api"."delete_ai_project"(uuid) to authenticated, service_role;

create or replace function "api"."list_ai_projects" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_projects"($1) $$;

revoke execute on function "api"."list_ai_projects"(uuid) from public, anon;

grant execute on function "api"."list_ai_projects"(uuid) to authenticated, service_role;

create or replace function "api"."page_ai_chats" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."page_ai_chats"($1, $2) $$;

revoke execute on function "api"."page_ai_chats"(uuid, jsonb) from public, anon;

grant execute on function "api"."page_ai_chats"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."page_ai_projects" (
  tenant  uuid,
  filters jsonb default '{}'
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."page_ai_projects"($1, $2) $$;

revoke execute on function "api"."page_ai_projects"(uuid, jsonb) from public, anon;

grant execute on function "api"."page_ai_projects"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_ai_project" (
  id uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_ai_project"($1) $$;

revoke execute on function "api"."get_ai_project"(uuid) from public, anon;

grant execute on function "api"."get_ai_project"(uuid) to authenticated, service_role;

create or replace function "api"."list_ai_chats_for_subject" (
  tenant       uuid,
  subject_type text,
  subject_id   text,
  size         integer default 50
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_chats_for_subject"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."list_ai_chats_for_subject"(uuid, text, text, integer)
  from public, anon;

grant execute
  on function "api"."list_ai_chats_for_subject"(uuid, text, text, integer)
  to authenticated, service_role;

create or replace function "api"."set_ai_chat_summary" (
  chat               uuid,
  summary            text,
  through_message_id text
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_ai_chat_summary"($1, $2, $3) $$;

revoke execute
  on function "api"."set_ai_chat_summary"(uuid, text, text)
  from public, anon, authenticated;

grant execute on function "api"."set_ai_chat_summary"(uuid, text, text) to service_role;

create or replace function "api"."create_ai_chat_participant" (
  chat             uuid,
  participant      uuid,
  participant_role text  default 'viewer',
  fields           jsonb default '{}'
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."create_ai_chat_participant"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."create_ai_chat_participant"(uuid, uuid, text, jsonb)
  from public, anon;

grant execute
  on function "api"."create_ai_chat_participant"(uuid, uuid, text, jsonb)
  to authenticated, service_role;

create or replace function "api"."delete_ai_chat_participant" (
  chat        uuid,
  participant uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."delete_ai_chat_participant"($1, $2) $$;

revoke execute on function "api"."delete_ai_chat_participant"(uuid, uuid) from public, anon;

grant execute
  on function "api"."delete_ai_chat_participant"(uuid, uuid)
  to authenticated, service_role;

create or replace function "api"."list_ai_chat_participants" (
  chat uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_chat_participants"($1) $$;

revoke execute on function "api"."list_ai_chat_participants"(uuid) from public, anon;

grant execute on function "api"."list_ai_chat_participants"(uuid) to authenticated, service_role;

create or replace function "api"."create_ai_chat_party" (
  chat             uuid,
  party_kind       text,
  party            text,
  participant_role text default 'viewer'
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."create_ai_chat_party"($1, $2, $3, $4) $$;

revoke execute on function "api"."create_ai_chat_party"(uuid, text, text, text) from public, anon;

grant execute
  on function "api"."create_ai_chat_party"(uuid, text, text, text)
  to authenticated, service_role;

create or replace function "api"."delete_ai_chat_party" (
  chat       uuid,
  party_kind text,
  party      text
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."delete_ai_chat_party"($1, $2, $3) $$;

revoke execute on function "api"."delete_ai_chat_party"(uuid, text, text) from public, anon;

grant execute
  on function "api"."delete_ai_chat_party"(uuid, text, text)
  to authenticated, service_role;

create or replace function "api"."ai_chat_share_summaries" (
  chats uuid[]
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."ai_chat_share_summaries"($1) $$;

revoke execute on function "api"."ai_chat_share_summaries"(uuid[]) from public, anon;

grant execute on function "api"."ai_chat_share_summaries"(uuid[]) to authenticated, service_role;

create or replace function "api"."create_ai_chat_link" (
  chat uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."create_ai_chat_link"($1) $$;

revoke execute on function "api"."create_ai_chat_link"(uuid) from public, anon;

grant execute on function "api"."create_ai_chat_link"(uuid) to authenticated, service_role;

create or replace function "api"."rotate_ai_chat_link" (
  chat uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."rotate_ai_chat_link"($1) $$;

revoke execute on function "api"."rotate_ai_chat_link"(uuid) from public, anon;

grant execute on function "api"."rotate_ai_chat_link"(uuid) to authenticated, service_role;

create or replace function "api"."revoke_ai_chat_link" (
  chat uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."revoke_ai_chat_link"($1) $$;

revoke execute on function "api"."revoke_ai_chat_link"(uuid) from public, anon;

grant execute on function "api"."revoke_ai_chat_link"(uuid) to authenticated, service_role;

create or replace function "api"."get_ai_chat_by_link" (
  token text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_ai_chat_by_link"($1) $$;

revoke execute on function "api"."get_ai_chat_by_link"(text) from public;

grant execute on function "api"."get_ai_chat_by_link"(text) to anon, authenticated, service_role;

create or replace function "api"."ai_message_path" (
  chat           uuid,
  leaf           text    default null,
  include_native boolean default false
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."ai_message_path"($1, $2, $3) $$;

revoke execute on function "api"."ai_message_path"(uuid, text, boolean) from public, anon;

grant execute
  on function "api"."ai_message_path"(uuid, text, boolean)
  to authenticated, service_role;

create or replace function "api"."ai_message_siblings" (
  chat       uuid,
  message_id text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."ai_message_siblings"($1, $2) $$;

revoke execute on function "api"."ai_message_siblings"(uuid, text) from public, anon;

grant execute on function "api"."ai_message_siblings"(uuid, text) to authenticated, service_role;

create or replace function "api"."switch_ai_branch" (
  chat       uuid,
  message_id text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."switch_ai_branch"($1, $2) $$;

revoke execute on function "api"."switch_ai_branch"(uuid, text) from public, anon;

grant execute on function "api"."switch_ai_branch"(uuid, text) to authenticated, service_role;

create or replace function "api"."append_ai_user_message" (
  chat       uuid,
  message    jsonb,
  trigger    text  default 'submit-message',
  message_id text  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."append_ai_user_message"($1, $2, $3, $4) $$;

revoke execute on function "api"."append_ai_user_message"(uuid, jsonb, text, text) from public, anon;

grant execute
  on function "api"."append_ai_user_message"(uuid, jsonb, text, text)
  to authenticated, service_role;

create or replace function "api"."upsert_ai_assistant_message" (
  chat      uuid,
  message   jsonb,
  parent_id text,
  status    text  default 'complete',
  model     text  default null,
  format    text  default 'canonical',
  native    json  default null,
  run       uuid  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_ai_assistant_message"($1, $2, $3, $4, $5, $6, $7, $8) $$;

revoke execute
  on function "api"."upsert_ai_assistant_message"(uuid, jsonb, text, text, text, text, json, uuid)
  from public, anon, authenticated;

grant execute
  on function "api"."upsert_ai_assistant_message"(uuid, jsonb, text, text, text, text, json, uuid)
  to service_role;

create or replace function "api"."claim_ai_chat_stream" (
  chat            uuid,
  stream          text,
  model           text default null,
  message_id      text default null,
  engine          text default 'ai-sdk',
  external_run_id text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."claim_ai_chat_stream"($1, $2, $3, $4, $5, $6) $$;

revoke execute
  on function "api"."claim_ai_chat_stream"(uuid, text, text, text, text, text)
  from public, anon, authenticated;

grant execute
  on function "api"."claim_ai_chat_stream"(uuid, text, text, text, text, text)
  to service_role;

create or replace function "api"."release_ai_chat_stream" (
  chat           uuid,
  stream         text,
  status         text   default 'completed',
  usage          jsonb  default null,
  generation_id  text   default null,
  error          text   default null,
  cost_micro_usd bigint default null
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."release_ai_chat_stream"($1, $2, $3, $4, $5, $6, $7) $$;

revoke execute
  on function "api"."release_ai_chat_stream"(uuid, text, text, jsonb, text, text, bigint)
  from public, anon, authenticated;

grant execute
  on function "api"."release_ai_chat_stream"(uuid, text, text, jsonb, text, text, bigint)
  to service_role;

create or replace function "api"."request_ai_chat_stop" (
  chat uuid
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."request_ai_chat_stop"($1) $$;

revoke execute on function "api"."request_ai_chat_stop"(uuid) from public, anon;

grant execute on function "api"."request_ai_chat_stop"(uuid) to authenticated, service_role;

create or replace function "api"."set_ai_run_cost" (
  generation_id  text,
  cost_micro_usd bigint,
  usage          jsonb  default null,
  run            uuid   default null
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_ai_run_cost"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."set_ai_run_cost"(text, bigint, jsonb, uuid)
  from public, anon, authenticated;

grant execute on function "api"."set_ai_run_cost"(text, bigint, jsonb, uuid) to service_role;

create or replace function "api"."record_ai_tool_approval" (
  chat     uuid,
  approval jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_ai_tool_approval"($1, $2) $$;

revoke execute
  on function "api"."record_ai_tool_approval"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "api"."record_ai_tool_approval"(uuid, jsonb) to service_role;

create or replace function "api"."record_ai_tool_approvals" (
  chat      uuid,
  approvals jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_ai_tool_approvals"($1, $2) $$;

revoke execute
  on function "api"."record_ai_tool_approvals"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "api"."record_ai_tool_approvals"(uuid, jsonb) to service_role;

create or replace function "api"."decide_ai_tool_approval" (
  approval_id text,
  approved    boolean,
  reason      text    default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."decide_ai_tool_approval"($1, $2, $3) $$;

revoke execute on function "api"."decide_ai_tool_approval"(text, boolean, text) from public, anon;

grant execute
  on function "api"."decide_ai_tool_approval"(text, boolean, text)
  to authenticated, service_role;

create or replace function "api"."decide_ai_tool_approvals" (
  chat      uuid,
  decisions jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."decide_ai_tool_approvals"($1, $2) $$;

revoke execute on function "api"."decide_ai_tool_approvals"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."decide_ai_tool_approvals"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."continue_ai_chat_turn" (
  approval_id text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."continue_ai_chat_turn"($1) $$;

revoke execute on function "api"."continue_ai_chat_turn"(text) from public, anon, authenticated;

grant execute on function "api"."continue_ai_chat_turn"(text) to service_role;

create or replace function "api"."get_ai_tool_approvals" (
  chat uuid,
  ids  text[] default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_ai_tool_approvals"($1, $2) $$;

revoke execute on function "api"."get_ai_tool_approvals"(uuid, text[]) from public, anon;

grant execute on function "api"."get_ai_tool_approvals"(uuid, text[]) to authenticated, service_role;

create or replace function "api"."consume_ai_tool_approval" (
  approval_id text,
  input       jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."consume_ai_tool_approval"($1, $2) $$;

revoke execute
  on function "api"."consume_ai_tool_approval"(text, jsonb)
  from public, anon, authenticated;

grant execute on function "api"."consume_ai_tool_approval"(text, jsonb) to service_role;

create or replace function "api"."set_ai_tool_policy" (
  tenant uuid,
  tool   text,
  policy text
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."set_ai_tool_policy"($1, $2, $3) $$;

revoke execute on function "api"."set_ai_tool_policy"(uuid, text, text) from public, anon;

grant execute
  on function "api"."set_ai_tool_policy"(uuid, text, text)
  to authenticated, service_role;

create or replace function "api"."ai_tool_policies_for" (
  tenant uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."ai_tool_policies_for"($1) $$;

revoke execute on function "api"."ai_tool_policies_for"(uuid) from public, anon;

grant execute on function "api"."ai_tool_policies_for"(uuid) to authenticated, service_role;

create or replace function "api"."open_ai_pending_input" (
  chat  uuid,
  input jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."open_ai_pending_input"($1, $2) $$;

revoke execute
  on function "api"."open_ai_pending_input"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "api"."open_ai_pending_input"(uuid, jsonb) to service_role;

create or replace function "api"."answer_ai_pending_input" (
  id     uuid,
  answer jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."answer_ai_pending_input"($1, $2) $$;

revoke execute on function "api"."answer_ai_pending_input"(uuid, jsonb) from public, anon;

grant execute
  on function "api"."answer_ai_pending_input"(uuid, jsonb)
  to authenticated, service_role;

create or replace function "api"."rate_ai_message" (
  chat       uuid,
  message_id text,
  rating     integer,
  reason     text    default null,
  comment    text    default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."rate_ai_message"($1, $2, $3, $4, $5) $$;

revoke execute
  on function "api"."rate_ai_message"(uuid, text, integer, text, text)
  from public, anon;

grant execute
  on function "api"."rate_ai_message"(uuid, text, integer, text, text)
  to authenticated, service_role;

create or replace function "api"."record_ai_notice" (
  chat    uuid,
  version text,
  locale  text default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_ai_notice"($1, $2, $3) $$;

revoke execute on function "api"."record_ai_notice"(uuid, text, text) from public, anon;

grant execute on function "api"."record_ai_notice"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."list_ai_notices" (
  chat uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_notices"($1) $$;

revoke execute on function "api"."list_ai_notices"(uuid) from public, anon;

grant execute on function "api"."list_ai_notices"(uuid) to authenticated, service_role;

create or replace function "api"."upsert_ai_models" (
  models jsonb,
  prune  boolean default false
)
  returns integer
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_ai_models"($1, $2) $$;

revoke execute on function "api"."upsert_ai_models"(jsonb, boolean) from public, anon, authenticated;

grant execute on function "api"."upsert_ai_models"(jsonb, boolean) to service_role;

create or replace function "api"."allowed_ai_models" (
  tenant uuid default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."allowed_ai_models"($1) $$;

revoke execute on function "api"."allowed_ai_models"(uuid) from public, anon;

grant execute on function "api"."allowed_ai_models"(uuid) to authenticated, service_role;

create or replace function "api"."record_ai_moderation_event" (
  event jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_ai_moderation_event"($1) $$;

revoke execute
  on function "api"."record_ai_moderation_event"(jsonb)
  from public, anon, authenticated;

grant execute on function "api"."record_ai_moderation_event"(jsonb) to service_role;

create or replace function "api"."list_ai_moderation_events" (
  tenant uuid,
  size   integer default 100
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_moderation_events"($1, $2) $$;

revoke execute on function "api"."list_ai_moderation_events"(uuid, integer) from public, anon;

grant execute
  on function "api"."list_ai_moderation_events"(uuid, integer)
  to authenticated, service_role;

create or replace function "api"."purge_ai_chats" (
  batch integer default 1000
)
  returns integer
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."purge_ai_chats"($1) $$;

revoke execute on function "api"."purge_ai_chats"(integer) from public, anon, authenticated;

grant execute on function "api"."purge_ai_chats"(integer) to service_role;

create or replace function "api"."register_ai_sandbox" (
  tenant     uuid,
  provider   text,
  sandbox_id text,
  fields     jsonb default '{}'
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."register_ai_sandbox"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."register_ai_sandbox"(uuid, text, text, jsonb)
  from public, anon, authenticated;

grant execute on function "api"."register_ai_sandbox"(uuid, text, text, jsonb) to service_role;

create or replace function "api"."touch_ai_sandbox" (
  id uuid
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."touch_ai_sandbox"($1) $$;

revoke execute on function "api"."touch_ai_sandbox"(uuid) from public, anon, authenticated;

grant execute on function "api"."touch_ai_sandbox"(uuid) to service_role;

create or replace function "api"."ai_sandbox_for" (
  chat_id  uuid,
  provider text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."ai_sandbox_for"($1, $2) $$;

revoke execute on function "api"."ai_sandbox_for"(uuid, text) from public, anon, authenticated;

grant execute on function "api"."ai_sandbox_for"(uuid, text) to service_role;

create or replace function "api"."idle_ai_sandboxes" (
  batch         integer default 50,
  lease_seconds integer default 300
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."idle_ai_sandboxes"($1, $2) $$;

revoke execute
  on function "api"."idle_ai_sandboxes"(integer, integer)
  from public, anon, authenticated;

grant execute on function "api"."idle_ai_sandboxes"(integer, integer) to service_role;

create or replace function "api"."finish_ai_sandbox_stop" (
  id      uuid,
  stopped boolean,
  error   text    default null
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."finish_ai_sandbox_stop"($1, $2, $3) $$;

revoke execute
  on function "api"."finish_ai_sandbox_stop"(uuid, boolean, text)
  from public, anon, authenticated;

grant execute on function "api"."finish_ai_sandbox_stop"(uuid, boolean, text) to service_role;

create or replace function "api"."list_ai_sandboxes" (
  tenant  uuid,
  chat_id uuid default null
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_sandboxes"($1, $2) $$;

revoke execute on function "api"."list_ai_sandboxes"(uuid, uuid) from public, anon;

grant execute on function "api"."list_ai_sandboxes"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."get_ai_run" (
  run uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_ai_run"($1) $$;

revoke execute on function "api"."get_ai_run"(uuid) from public, anon;

grant execute on function "api"."get_ai_run"(uuid) to authenticated, service_role;

create or replace function "api"."list_ai_runs" (
  chat   uuid    default null,
  active boolean default null,
  size   integer default 50
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_runs"($1, $2, $3) $$;

revoke execute on function "api"."list_ai_runs"(uuid, boolean, integer) from public, anon;

grant execute
  on function "api"."list_ai_runs"(uuid, boolean, integer)
  to authenticated, service_role;

create or replace function "api"."ai_usage_by_user" (
  tenant uuid,
  since  timestamptz default null,
  until  timestamptz default null,
  size   integer     default 50
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."ai_usage_by_user"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."ai_usage_by_user"(uuid, timestamptz, timestamptz, integer)
  from public, anon;

grant execute
  on function "api"."ai_usage_by_user"(uuid, timestamptz, timestamptz, integer)
  to authenticated, service_role;

create or replace function "api"."attach_ai_run" (
  run             uuid,
  external_run_id text
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."attach_ai_run"($1, $2) $$;

revoke execute on function "api"."attach_ai_run"(uuid, text) from public, anon, authenticated;

grant execute on function "api"."attach_ai_run"(uuid, text) to service_role;

create or replace function "api"."list_pending_ai_tool_approvals" (
  size integer default 50
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_pending_ai_tool_approvals"($1) $$;

revoke execute on function "api"."list_pending_ai_tool_approvals"(integer) from public, anon;

grant execute
  on function "api"."list_pending_ai_tool_approvals"(integer)
  to authenticated, service_role;

create or replace function "api"."record_ai_run_step" (
  run  uuid,
  step jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_ai_run_step"($1, $2) $$;

revoke execute on function "api"."record_ai_run_step"(uuid, jsonb) from public, anon, authenticated;

grant execute on function "api"."record_ai_run_step"(uuid, jsonb) to service_role;

create or replace function "api"."list_ai_run_steps" (
  run uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_run_steps"($1) $$;

revoke execute on function "api"."list_ai_run_steps"(uuid) from public, anon;

grant execute on function "api"."list_ai_run_steps"(uuid) to authenticated, service_role;

create or replace function "api"."list_ai_run_steps_for" (
  runs    uuid[],
  per_run integer default 50
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_run_steps_for"($1, $2) $$;

revoke execute on function "api"."list_ai_run_steps_for"(uuid[], integer) from public, anon;

grant execute
  on function "api"."list_ai_run_steps_for"(uuid[], integer)
  to authenticated, service_role;

create or replace function "api"."purge_ai_moderation_events" (
  batch integer default 1000
)
  returns integer
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."purge_ai_moderation_events"($1) $$;

revoke execute
  on function "api"."purge_ai_moderation_events"(integer)
  from public, anon, authenticated;

grant execute on function "api"."purge_ai_moderation_events"(integer) to service_role;

create or replace function "api"."get_ai_harness_session" (
  chat    uuid,
  harness text
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."get_ai_harness_session"($1, $2) $$;

revoke execute
  on function "api"."get_ai_harness_session"(uuid, text)
  from public, anon, authenticated;

grant execute on function "api"."get_ai_harness_session"(uuid, text) to service_role;

create or replace function "api"."upsert_ai_harness_session" (
  chat    uuid,
  harness text,
  fields  jsonb,
  holder  text  default null
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."upsert_ai_harness_session"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."upsert_ai_harness_session"(uuid, text, jsonb, text)
  from public, anon, authenticated;

grant execute on function "api"."upsert_ai_harness_session"(uuid, text, jsonb, text) to service_role;

create or replace function "api"."lock_ai_harness_session" (
  chat        uuid,
  harness     text,
  holder      text,
  ttl_seconds integer default 300
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."lock_ai_harness_session"($1, $2, $3, $4) $$;

revoke execute
  on function "api"."lock_ai_harness_session"(uuid, text, text, integer)
  from public, anon, authenticated;

grant execute on function "api"."lock_ai_harness_session"(uuid, text, text, integer) to service_role;

create or replace function "api"."unlock_ai_harness_session" (
  chat    uuid,
  harness text,
  holder  text
)
  returns boolean
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."unlock_ai_harness_session"($1, $2, $3) $$;

revoke execute
  on function "api"."unlock_ai_harness_session"(uuid, text, text)
  from public, anon, authenticated;

grant execute on function "api"."unlock_ai_harness_session"(uuid, text, text) to service_role;

create or replace function "api"."update_ai_run" (
  run    uuid,
  fields jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."update_ai_run"($1, $2) $$;

revoke execute on function "api"."update_ai_run"(uuid, jsonb) from public, anon, authenticated;

grant execute on function "api"."update_ai_run"(uuid, jsonb) to service_role;

create or replace function "api"."record_ai_run_event" (
  run   uuid,
  event jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_ai_run_event"($1, $2) $$;

revoke execute on function "api"."record_ai_run_event"(uuid, jsonb) from public, anon, authenticated;

grant execute on function "api"."record_ai_run_event"(uuid, jsonb) to service_role;

create or replace function "api"."list_ai_run_events" (
  run   uuid,
  after integer default null,
  size  integer default 200
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_run_events"($1, $2, $3) $$;

revoke execute on function "api"."list_ai_run_events"(uuid, integer, integer) from public, anon;

grant execute
  on function "api"."list_ai_run_events"(uuid, integer, integer)
  to authenticated, service_role;

create or replace function "api"."record_ai_run_handoff" (
  run     uuid,
  handoff jsonb
)
  returns jsonb
  language sql
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."record_ai_run_handoff"($1, $2) $$;

revoke execute
  on function "api"."record_ai_run_handoff"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "api"."record_ai_run_handoff"(uuid, jsonb) to service_role;

create or replace function "api"."list_ai_run_handoffs" (
  run uuid
)
  returns jsonb
  language sql
  stable
  security invoker
  set search_path = ''
  as $$ select "better_supabase"."list_ai_run_handoffs"($1) $$;

revoke execute on function "api"."list_ai_run_handoffs"(uuid) from public, anon;

grant execute on function "api"."list_ai_run_handoffs"(uuid) to authenticated, service_role;
