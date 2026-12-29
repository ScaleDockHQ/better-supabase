import type { BlockSqlContext } from "../context.ts";
import type { AiChatNames } from "./ai-chat.ts";

import { loadRecordUnguarded } from "../record-guard.ts";
import { raise, SERVICE_CALLER, serviceGrant } from "../shared.ts";

/**
 * `set_ai_chat_summary`: the summary of a chat's older messages, kept on the
 * chat so every later turn sends the same summary text and reads the prompt
 * cache. Rendered only when the chats table has both summary columns.
 */
export function chatSummaryFunctions(
  ctx: BlockSqlContext,
  names: AiChatNames,
): string {
  if (!ctx.has("chats", "summary") || !ctx.has("chats", "summaryThrough")) {
    return "";
  }

  const fn = ctx.fn("set_ai_chat_summary");
  const { t } = names;
  const ch = names.c.chats;
  const m = names.c.messages;
  const key = names.messages.id;

  return `
-- Keeps the summary of a chat's older messages (the service role only).
-- through_message_id is the last message the summary covers; the turns after
-- it send the summary in place of the messages up to it. A null summary clears
-- it. Returns whether the chat changed. The service role holds the tables'
-- grants and passes row level security, so the function runs as the caller.
create or replace function ${fn}(chat uuid, summary text, through_message_id text)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_chat ${t.chats};
begin
  if not ${SERVICE_CALLER} then
    ${raise("Only the server keeps a chat's summary", "42501", "AI_CHAT_FORBIDDEN")}
  end if;
  ${loadRecordUnguarded(`select * into v_chat from ${t.chats} x where x.${ch.id} = set_ai_chat_summary.chat for update;`, raise("No chat %", "P0002", "AI_CHAT_NOT_FOUND", "set_ai_chat_summary.chat"), "service caller")}
  if nullif(set_ai_chat_summary.summary, '') is null then
    update ${t.chats} x set ${ch.summary} = null, ${ch.summaryThrough} = null
    where x.${ch.id} = v_chat.${ch.id} and x.${ch.summary} is not null;
    return found;
  end if;
  if set_ai_chat_summary.through_message_id is null or not exists (
    select 1 from ${t.messages} x
    where x.${m.chat} = v_chat.${ch.id} and x.${m.id} = ${key("set_ai_chat_summary.through_message_id")}
  ) then
    ${raise("No message %", "P0002", "AI_MESSAGE_NOT_FOUND", "set_ai_chat_summary.through_message_id")}
  end if;
  update ${t.chats} x set ${ch.summary} = set_ai_chat_summary.summary, ${ch.summaryThrough} = ${key("set_ai_chat_summary.through_message_id")}
  where x.${ch.id} = v_chat.${ch.id};
  return true;
end;
$$;
${serviceGrant(`${fn}(uuid, text, text)`)}
`;
}
