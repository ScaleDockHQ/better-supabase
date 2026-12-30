-- @bsb-migration reviewed_upgrade 0.128.0
-- better-supabase upgrade: steps pg-delta can't express (renames, backfills, expression changes).
-- Review them before you apply this migration; the module files hold everything else.
-- destructive: reviewed
-- squawk-ignore-file changing-column-type

-- ai-chat: version 10 to 11. ai_messages.native is json instead of jsonb, so a stored answer keeps the key order of the model's output and the next turn sends the same bytes to the prompt cache; rows written before the upgrade keep the order jsonb gave them. upsert_ai_assistant_message takes native as json (the upgrade drops the jsonb signature), and ai_message_path returns native as JSON text. ai_chats gains summary and summary_through_id: set_ai_chat_summary(chat, summary, through_message_id) keeps the summary of the older messages on the chat for the service role. A second claim_ai_chat_stream of the stream that holds the chat records external_run_id on the run when it has none.
alter table "better_supabase"."ai_chats" add column if not exists "summary" text;
do $$
begin
  execute format(
    'alter table "better_supabase"."ai_chats" add column if not exists %I %s',
    'summary_through_id',
    (select format_type(a.atttypid, a.atttypmod) from pg_attribute a
      where a.attrelid = '"better_supabase"."ai_chats"'::regclass and a.attname = 'current_leaf_id')
  );
end;
$$;
alter table "better_supabase"."ai_messages" alter column "native" type json using "native"::json;
do $$ begin drop function if exists "better_supabase"."upsert_ai_assistant_message"(uuid, jsonb, text, text, text, text, jsonb, uuid); exception when dependent_objects_still_exist then null; end $$;

