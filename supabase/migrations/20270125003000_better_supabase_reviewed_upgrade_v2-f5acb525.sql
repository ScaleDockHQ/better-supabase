-- @bsb-migration reviewed_upgrade 0.108.0
-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed

-- ai-chat: version 7 to 8. options.approvals: "block" files each waiting tool call as an approval request (subject type options.approvalSubject, default ai_tool_approval, subject id the approval id, action the tool name) under the tenant's approval rules, and set_ai_tool_policy keeps an ask rule per tool there. ai_tool_approvals gains request_id, the request it was filed as, and consumed_at: consume_ai_tool_approval uses an approved call once, against the fingerprint of the tool input, in either mode. ai_run_events and ai_run_handoffs record what a run did and its agent handoffs, and ai_runs gains parent_run_id, actor_kind, actor_id and agent_id (update_ai_run). ai_chats gains subject_type and subject_id for the record a chat is about (list_ai_chats_for_subject), and ai_chat_participants gains contact_id with the kind contact. set_ai_run_cost takes the run as a fourth argument (the upgrade drops the three-argument function) and, like release_ai_chat_stream, meters the cost on options.costMeter (ai.cost_micro_usd) once per run when the usage block is installed.
alter table "better_supabase"."ai_tool_approvals" add column if not exists "request_id" uuid;
alter table "better_supabase"."ai_tool_approvals" add column if not exists "consumed_at" timestamptz;
alter table "better_supabase"."ai_runs" add column if not exists "parent_run_id" uuid;
alter table "better_supabase"."ai_runs" add column if not exists "actor_kind" text;
alter table "better_supabase"."ai_runs" add column if not exists "actor_id" text;
alter table "better_supabase"."ai_runs" add column if not exists "agent_id" text;
alter table "better_supabase"."ai_chats" add column if not exists "subject_type" text;
alter table "better_supabase"."ai_chats" add column if not exists "subject_id" text;
alter table "better_supabase"."ai_chat_participants" add column if not exists "contact_id" uuid;
do $$ begin drop function if exists "better_supabase"."set_ai_run_cost"(text, bigint, jsonb); exception when dependent_objects_still_exist then null; end $$;

