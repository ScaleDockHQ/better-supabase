-- Validates the ai-chat checks and keys the previous migration added NOT
-- VALID, in its own transaction.
SET lock_timeout = '5s';

ALTER TABLE "better_supabase"."ai_chat_participants"
  VALIDATE CONSTRAINT "bsb_ai_chat_participants_check";
ALTER TABLE "better_supabase"."ai_chat_participants"
  VALIDATE CONSTRAINT "bsb_ai_chat_participants_kind_check";
ALTER TABLE "better_supabase"."ai_chats"
  VALIDATE CONSTRAINT "bsb_ai_chats_subject_check";
ALTER TABLE "better_supabase"."ai_chats"
  VALIDATE CONSTRAINT "bsb_ai_chats_subject_id_check";
ALTER TABLE "better_supabase"."ai_chats"
  VALIDATE CONSTRAINT "bsb_ai_chats_subject_type_check";
ALTER TABLE "better_supabase"."ai_runs"
  VALIDATE CONSTRAINT "ai_runs_parent_run_id_fkey";
ALTER TABLE "better_supabase"."ai_runs"
  VALIDATE CONSTRAINT "bsb_ai_runs_actor_id_check";
ALTER TABLE "better_supabase"."ai_runs"
  VALIDATE CONSTRAINT "bsb_ai_runs_actor_kind_check";
ALTER TABLE "better_supabase"."ai_runs"
  VALIDATE CONSTRAINT "bsb_ai_runs_agent_id_check";
