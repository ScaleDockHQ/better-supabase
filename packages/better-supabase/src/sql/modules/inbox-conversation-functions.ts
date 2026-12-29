import type { InboxFunctionParts } from "./inbox-function-parts.ts";

import { loadRecord } from "../record-guard.ts";
import { fail } from "../shared.ts";
import { forbidden, messageSeen, missing } from "./inbox-names.ts";
import { inboxReactFunction } from "./inbox-reads.ts";

/**
 * The writes on a conversation: assignment, status, bot mode, the active
 * stream, reads and edits.
 */
export function inboxConversationFunctions(parts: InboxFunctionParts): string {
  const {
    q,
    fn,
    cv,
    dt,
    T,
    service,
    core,
    cm,
    ck,
    at,
    a,
    authed,
    ctx,
    has,
    or,
    join,
    notify,
    notifyDeclare,
    conversationEvent,
    log,
    audience,
    conversationJson,
    messagesJson,
    staffCan,
    command,
    getConversation,
    ready,
    tooLong,
    ownContact,
  } = parts;

  return `-- Assigns a conversation to a member (null unassigns) and optionally a team.
-- The assign key assigns anyone; the reply key only takes it for oneself.
create or replace function ${fn("assign_conversation")}(conversation uuid, assignee uuid, team uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv ${T("conversations")}%rowtype;
  v_before uuid;${notifyDeclare}
begin
  ${getConversation("assign_conversation.conversation")}
  if not (${service} or ${command("assign", "assign")} or (coalesce(assignee = (select auth.uid()), false) and ${staffCan("reply")})) then
    ${forbidden("not allowed to assign this conversation")}
  end if;
  if assignee is not null and not ${ctx.scope.canUser("assignee", `v_conv.${cv("tenant")}`, q.key("read"))} then
    ${fail("INBOX_ASSIGNEE_INVALID", "the assignee cannot read this inbox", "22023")}
  end if;
  v_before := v_conv.${cv("assignee")};
  ${ctx.hook("before_inbox_conversation_assign", [
    ["uuid", `v_conv.${cv("id")}`],
    ["uuid", "assign_conversation.assignee"],
    ["uuid", "assign_conversation.team"],
  ])}
  update ${T("conversations")} set
    ${cv("assignee")} = assign_conversation.assignee,
    ${cv("team")} = coalesce(assign_conversation.team, ${cv("team")})
  where ${cv("id")} = v_conv.${cv("id")}
  returning * into v_conv;
  if v_before is distinct from assignee then
    ${log("assigned", "jsonb_build_object('from', v_before, 'to', assign_conversation.assignee)")}
    ${conversationEvent("inbox_conversation.assigned", ", 'previousAssigneeId', v_before")}
    if assignee is not null then
      ${join(`v_conv.${cv("id")}`, `v_conv.${cv("tenant")}`, "assign_conversation.assignee")}
    end if;
    if assignee is not null and assignee is distinct from (select auth.uid()) then${notify(`jsonb_build_object(
        'type', 'inbox.assigned',
        'tenant', v_conv.${cv("tenant")},
        'actor', (select auth.uid()),
        'subject_type', 'conversation',
        'subject_id', v_conv.${cv("id")}::text,
        'summary', ${or("conversations", "v_conv", "subject")},
        'recipients', to_jsonb(array[assignee]),
        'key', 'inbox.assigned:' || v_conv.${cv("id")}::text || ':' || assignee::text || ':' || extract(epoch from now())::text,
        'data', jsonb_build_object('conversationId', v_conv.${cv("id")})
      )`)}
      null;
    end if;
  end if;
  ${ctx.hook("after_inbox_conversation_assign", [["uuid", `v_conv.${cv("id")}`]])}
  return ${conversationJson}(v_conv.${cv("id")});
end;
$$;
${authed(`${fn("assign_conversation")}(uuid, uuid, uuid)`)}

create or replace function ${fn("set_conversation_status")}(conversation uuid, status text, snooze_expires_at timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv ${T("conversations")}%rowtype;
  v_before text;
begin
  ${getConversation("set_conversation_status.conversation")}
  if not (${service} or ${command("set_status", "reply")}) then
    ${forbidden("not allowed to change this conversation")}
  end if;
  if status = 'snoozed' and (snooze_expires_at is null or snooze_expires_at <= now()) then
    ${fail("INBOX_SNOOZE_UNTIL", "snoozing needs a snooze_expires_at in the future", "22023")}
  end if;
  v_before := v_conv.${cv("status")};
  ${ctx.hook("before_inbox_conversation_status_change", [
    ["uuid", `v_conv.${cv("id")}`],
    ["text", "set_conversation_status.status"],
  ])}
  update ${T("conversations")} set
    ${cv("status")} = ${q.cast("conversations", "status", "set_conversation_status.status")},
    ${cv("snoozedUntil")} = case when set_conversation_status.status = 'snoozed' then set_conversation_status.snooze_expires_at end${
      has("conversations", "resolvedAt")
        ? `,
    ${cv("resolvedAt")} = case when set_conversation_status.status = 'resolved' then now() end`
        : ""
    }
  where ${cv("id")} = v_conv.${cv("id")}
  returning * into v_conv;
  if status = 'snoozed' then
    ${ctx.enqueue(q.scheduleQueue, `jsonb_build_object('type', 'inbox.wake', 'conversation_id', v_conv.${cv("id")})`, `'inbox-wake:' || v_conv.${cv("id")}::text || ':' || extract(epoch from set_conversation_status.snooze_expires_at)::text`, { delay: `greatest(ceil(extract(epoch from (set_conversation_status.snooze_expires_at - now())))::integer, 0)` })}
  end if;
  if v_before is distinct from status then
    ${log("status", "jsonb_build_object('from', v_before, 'to', set_conversation_status.status)")}
    if status = 'resolved' then
      ${conversationEvent("inbox_conversation.resolved", "")}
    elsif v_before = 'resolved' then
      ${conversationEvent("inbox_conversation.reopened", "")}
    end if;
  end if;
  ${ctx.hook("after_inbox_conversation_status_change", [["uuid", `v_conv.${cv("id")}`]])}
  return ${conversationJson}(v_conv.${cv("id")});
end;
$$;
${authed(`${fn("set_conversation_status")}(uuid, text, timestamptz)`)}

-- Sets who answers: bot, human (staff) or paused (nobody, e.g. while the
-- contact is blocked). Going from bot to human is a hand-off: the assignee
-- (or the inbox's members) are told.
create or replace function ${fn("set_bot_mode")}(conversation uuid, mode text, reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv ${T("conversations")}%rowtype;
  v_before text;${notifyDeclare}
begin
  ${getConversation("set_bot_mode.conversation")}
  if not (${service} or ${command("set_bot_mode", "reply")}) then
    ${forbidden("not allowed to change this conversation")}
  end if;
  v_before := v_conv.${cv("botMode")};
  update ${T("conversations")} set ${cv("botMode")} = ${q.cast("conversations", "botMode", ctx.owns("conversations") ? "mode" : "set_bot_mode.mode")} where ${cv("id")} = v_conv.${cv("id")} returning * into v_conv;
  if v_before is distinct from mode then
    ${log("handoff", "jsonb_build_object('from', v_before, 'to', set_bot_mode.mode, 'reason', set_bot_mode.reason)")}
    if v_before = 'bot' and mode = 'human' then${notify(`jsonb_build_object(
        'type', 'inbox.handoff',
        'tenant', v_conv.${cv("tenant")},
        'actor', (select auth.uid()),
        'subject_type', 'conversation',
        'subject_id', v_conv.${cv("id")}::text,
        'summary', coalesce(set_bot_mode.reason, ${or("conversations", "v_conv", "preview")}),
        'recipients', ${audience},
        'key', 'inbox.handoff:' || v_conv.${cv("id")}::text || ':' || extract(epoch from now())::text,
        'data', jsonb_build_object('conversationId', v_conv.${cv("id")}, 'reason', set_bot_mode.reason)
      )`)}
      null;
    end if;
  end if;
  return ${conversationJson}(v_conv.${cv("id")});
end;
$$;
${authed(`${fn("set_bot_mode")}(uuid, text, text)`)}

-- Claims or releases the stream a bot is writing into the conversation, so
-- staff and the contact see it live. A claim while another stream is active
-- fails; the same id claims again; a null stream_id releases. The change is
-- broadcast as 'stream' on the conversation's own topic. Without the table's
-- active_stream_id column it refuses.
create or replace function ${fn("set_active_stream")}(conversation uuid, stream_id text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv ${T("conversations")}%rowtype;
begin
  ${getConversation("set_active_stream.conversation")}
  if not (${service} or ${command("set_bot_mode", "reply")}) then
    ${forbidden("not allowed to change this conversation")}
  end if;${
    has("conversations", "activeStreamId")
      ? `
  if set_active_stream.stream_id is not null
    and v_conv.${cv("activeStreamId")} is not null
    and v_conv.${cv("activeStreamId")} is distinct from set_active_stream.stream_id then
    ${fail("INBOX_STREAM_ACTIVE", "another stream is active in this conversation", "55006")}
  end if;
  update ${T("conversations")} set ${cv("activeStreamId")} = set_active_stream.stream_id where ${cv("id")} = v_conv.${cv("id")};`
      : `
  ${fail("INBOX_STREAM_UNSUPPORTED", "the conversations table has no active_stream_id column", "0A000")}`
  }
  if ${ready} then
    perform realtime.send(jsonb_build_object('conversation_id', v_conv.${cv("id")}, 'stream_id', set_active_stream.stream_id), 'stream', ${core.topic(`v_conv.${cv("id")}`)}, true);
  end if;
  return ${conversationJson}(v_conv.${cv("id")});
end;
$$;
${authed(`${fn("set_active_stream")}(uuid, text)`)}

-- Marks the conversation read for the caller on their core member row. A
-- contact's read pings the conversation topic, for staff read receipts.
create or replace function ${fn("mark_conversation_read")}(conversation uuid)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_at timestamptz := clock_timestamp();
  v_conv ${T("conversations")}%rowtype;
begin
  if (select auth.uid()) is null or not ${fn("inbox_conversation_allowed")}(conversation::text) then
    ${forbidden("not allowed to read this conversation")}
  end if;
  select * into v_conv from ${T("conversations")} v where v.${cv("id")} = mark_conversation_read.conversation;
  insert into ${core.t("members")} as k (${ck("conversation")}, ${ck("tenant")}, ${ck("user")}, ${ck("lastReadAt")})
  values (v_conv.${cv("id")}, v_conv.${cv("tenant")}, (select auth.uid()), v_at)
  on conflict (${ck("conversation")}, ${ck("user")}) do update set ${ck("lastReadAt")} = greatest(coalesce(k.${ck("lastReadAt")}, excluded.${ck("lastReadAt")}), excluded.${ck("lastReadAt")});
  if ${ready} and ${ownContact} then
    perform realtime.send(jsonb_build_object('conversation_id', v_conv.${cv("id")}), 'read', ${core.topic(`v_conv.${cv("id")}`)}, true);
  end if;
  return v_at;
end;
$$;
${authed(`${fn("mark_conversation_read")}(uuid)`)}

${inboxReactFunction(q)}

-- The author (or the service) edits a message's body, or deletes it: the
-- message stays as a tombstone with an empty body and its files go.
create or replace function ${fn("edit_inbox_message")}(message uuid, body text default null, remove boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  -- A record, not the core table's row type: messaging renders after this
  -- block.
  v_msg record;
begin
  ${loadRecord(
    `select m.* into v_msg from ${core.t("messages")} m
  join ${T("details")} d on d.${dt("message")} = m.${cm("id")}
  where m.${cm("id")} = edit_inbox_message.message
  for update of m;`,
    missing("message", "MESSAGE_NOT_FOUND"),
    `if not ${messageSeen(q)} then
    ${missing("message", "MESSAGE_NOT_FOUND")}
  end if;`,
  )}
  if not (${service} or (v_msg.${cm("author")} is not null and coalesce(v_msg.${cm("author")} = (select auth.uid()), false))) then
    ${forbidden("only the author edits a message")}
  end if;
  if v_msg.${cm("deletedAt")} is not null then
    ${fail("MESSAGE_DELETED", "message is deleted", "22023")}
  end if;
  ${tooLong("coalesce(edit_inbox_message.body, '')")}
  update ${core.t("messages")} set
    ${cm("body")} = case when coalesce(remove, false) then '' else coalesce(edit_inbox_message.body, ${cm("body")}) end,
    ${cm("deletedAt")} = case when coalesce(remove, false) then now() end,
    ${cm("editedAt")} = case when coalesce(remove, false) then ${cm("editedAt")} else now() end
  where ${cm("id")} = v_msg.${cm("id")};
  perform ${core.fn("index_record_mentions")}(v_msg.${cm("id")});
  if coalesce(remove, false) then
    delete from ${at.table("attachments")} x where x.${a("subjectType")} = ${core.message} and x.${a("subjectId")} = v_msg.${cm("id")}::text;
  end if;
  return ${messagesJson}(array[v_msg.${cm("id")}]) -> 0;
end;
$$;
${authed(`${fn("edit_inbox_message")}(uuid, text, boolean)`)}`;
}
