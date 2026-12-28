import type { InboxFunctionParts } from "./inbox-function-parts.ts";

import { loadRecordUnguarded, whenAbsent } from "../record-guard.ts";
import { serviceGrant, fail } from "../shared.ts";
import { forbidden, missing } from "./inbox-names.ts";

/**
 * The writes that store a message: a send, a new conversation and an inbound
 * message.
 */
export function inboxMessageFunctions(parts: InboxFunctionParts): string {
  const {
    q,
    fn,
    ib,
    cv,
    people,
    dt,
    dl,
    T,
    service,
    core,
    cm,
    at,
    a,
    authed,
    internal,
    ctx,
    has,
    or,
    columnsOf,
    valuesOf,
    w,
    join,
    notifyOn,
    notify,
    notifyDeclare,
    enqueue,
    conversationEvent,
    received,
    log,
    audience,
    conversationJson,
    messagesJson,
    command,
    getConversation,
    openCore,
    tooLong,
    contactUser,
    ownContact,
  } = parts;

  return `-- Stores a message on a conversation as a core message with its inbox
-- fields, and moves the conversation along: the preview, the first response,
-- a reopen when the contact writes, the files, the bot job, the outbound job
-- and the notifications. input.attachments are ids of the author's uploads
-- to the conversation; input.files ({ url, name, content_type, size }) are a
-- channel's files, stored as pending attachments the service imports.
-- Callers check access. Returns the message id.
create or replace function ${fn("inbox_add_message")}(conversation uuid, input jsonb, author_type text, author uuid, direction text)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  v_conv ${T("conversations")}%rowtype;
  v_inbox ${T("inboxes")}%rowtype;
  v_id uuid;
  v_at timestamptz := clock_timestamp();
  v_kind text := coalesce(input ->> 'kind', 'message');
  v_body text := coalesce(input ->> 'body', '');
  v_mentions uuid[];
  v_uploads uuid[];
  v_file jsonb;
  v_moved integer;
  v_reopened boolean := false;${notifyDeclare}
begin
  select * into v_conv from ${T("conversations")} where ${cv("id")} = inbox_add_message.conversation for update;
  select * into v_inbox from ${T("inboxes")} where ${ib("id")} = v_conv.${cv("inbox")};
  if input ? 'external_id' then
    select d.${dt("message")} into v_id from ${T("details")} d
    where d.${dt("conversation")} = v_conv.${cv("id")} and d.${dt("externalId")} = input ->> 'external_id';
    if found then
      return v_id;
    end if;
  end if;
  if v_kind not in ('message', 'note') then
    ${fail("INBOX_KIND_INVALID", "kind is message or note", "22023")}
  end if;
  v_uploads := array(select distinct x::uuid from jsonb_array_elements_text(coalesce(input -> 'attachments', '[]'::jsonb)) x);
  if length(btrim(v_body)) = 0 and cardinality(v_uploads) = 0 and coalesce(jsonb_array_length(input -> 'files'), 0) = 0 then
    ${fail("INBOX_MESSAGE_EMPTY", "a message needs a body or an attachment", "22023")}
  end if;
  ${tooLong("v_body")}
  select coalesce(array_agg(distinct x), '{}') into v_mentions
  from jsonb_array_elements_text(coalesce(input -> 'mentions', '[]'::jsonb)) e(raw)
  cross join lateral (select e.raw::uuid as x) u
  where ${ctx.scope.canUser("u.x", `v_conv.${cv("tenant")}`, q.key("read"))};
  insert into ${core.t("messages")} (${cm("tenant")}, ${cm("conversation")}, ${cm("author")}, ${cm("kind")}, ${cm("body")}, ${cm("mentions")}, ${cm("sentAt")}, ${cm("createdAt")})
  values (v_conv.${cv("tenant")}, v_conv.${cv("id")}, inbox_add_message.author, v_kind, v_body, v_mentions, v_at, v_at)
  returning ${cm("id")} into v_id;
  perform ${core.fn("index_record_mentions")}(v_id);
  insert into ${T("details")} (${columnsOf("details", [...w.detailsHead, ...w.detailsTail])})
  values (
    ${valuesOf(w.detailsHead)},
    ${valuesOf(w.detailsTail)}
  );
  if cardinality(v_uploads) > 0 then
    update ${at.table("attachments")} x set ${a("subjectType")} = ${core.message}, ${a("subjectId")} = v_id::text
    where x.${a("id")} = any (v_uploads)
      and x.${a("tenant")} = v_conv.${cv("tenant")}
      and x.${a("subjectType")} = ${core.conversation} and x.${a("subjectId")} = v_conv.${cv("id")}::text
      and x.${a("status")} <> 'infected'
      and (inbox_add_message.author is null or x.${a("uploadedBy")} = inbox_add_message.author);
    get diagnostics v_moved = row_count;
    if v_moved <> cardinality(v_uploads) then
      ${fail("INBOX_ATTACHMENT_INVALID", "attachments must be your uploads to this conversation", "22023")}
    end if;
  end if;
  for v_file in select f from jsonb_array_elements(coalesce(input -> 'files', '[]'::jsonb)) f loop
    insert into ${at.table("attachments")} (${a("tenant")}, ${a("subjectType")}, ${a("subjectId")}, ${a("name")}, ${a("mimeType")}, ${a("size")}, ${a("uploadedBy")}, ${a("detail")})
    values (
      v_conv.${cv("tenant")}, ${core.message}, v_id::text,
      left(coalesce(nullif(v_file ->> 'name', ''), 'file'), 255),
      lower(coalesce(nullif(v_file ->> 'content_type', ''), 'application/octet-stream')),
      coalesce((v_file ->> 'size')::bigint, 0),
      null,
      jsonb_build_object('source', v_file)::text
    );
  end loop;
  if inbox_add_message.author is not null then
    ${join(`v_conv.${cv("id")}`, `v_conv.${cv("tenant")}`, "inbox_add_message.author")}
  end if;
  if v_kind = 'message' then
    v_reopened := inbox_add_message.direction = 'inbound' and v_conv.${cv("status")} in ('resolved', 'snoozed');
    update ${T("conversations")} set
      ${cv("lastMessageAt")} = v_at,${
        has("conversations", "lastInboundAt")
          ? `
      ${cv("lastInboundAt")} = case when inbox_add_message.direction = 'inbound' then v_at else ${cv("lastInboundAt")} end,`
          : ""
      }${
        has("conversations", "preview")
          ? `
      ${cv("preview")} = left(v_body, 140),`
          : ""
      }${
        has("conversations", "firstResponseAt")
          ? `
      ${cv("firstResponseAt")} = case
        when ${cv("firstResponseAt")} is null and inbox_add_message.direction = 'outbound' and inbox_add_message.author_type in ('agent', 'bot') then v_at
        else ${cv("firstResponseAt")} end,`
          : ""
      }
      ${cv("status")} = case when v_reopened then 'open' else ${cv("status")} end,
      ${cv("snoozedUntil")} = case when v_reopened then null else ${cv("snoozedUntil")} end${
        has("conversations", "resolvedAt")
          ? `,
      ${cv("resolvedAt")} = case when v_reopened then null else ${cv("resolvedAt")} end`
          : ""
      }
    where ${cv("id")} = v_conv.${cv("id")}
    returning * into v_conv;
    if v_reopened then
      ${log("reopened", "jsonb_build_object('by', 'contact')")}
      ${conversationEvent("inbox_conversation.reopened", "")}
    end if;
  end if;
  if v_kind = 'message' and inbox_add_message.direction = 'inbound' then
    ${received}
    if v_conv.${cv("botMode")} = 'bot' then
      ${enqueue(q.botQueue, `jsonb_build_object('conversation_id', v_conv.${cv("id")}, 'message_id', v_id, 'thread_id', v_conv.${cv("thread")}, 'inbox_id', v_conv.${cv("inbox")})`, `'inbox:' || v_conv.${cv("id")}::text`)}
    end if;${notify(`jsonb_build_object(
      'type', 'inbox.message',
      'tenant', v_conv.${cv("tenant")},
      'subject_type', 'conversation',
      'subject_id', v_conv.${cv("id")}::text,
      'summary', left(v_body, 140),
      'recipients', ${audience},
      'key', 'inbox.message:' || v_id::text,
      'data', jsonb_build_object('conversationId', v_conv.${cv("id")}, 'messageId', v_id)
    )`)}
  end if;
  if v_kind = 'message' and inbox_add_message.direction = 'outbound' and v_inbox.${ib("channel")} <> 'in_app' then
    insert into ${T("deliveries")} (${dl("tenant")}, ${dl("message")}, ${dl("channel")})
    values (v_conv.${cv("tenant")}, v_id, v_inbox.${ib("channel")})
    on conflict do nothing;
    if not coalesce((input ->> 'delivered_by_caller')::boolean, false) then
      ${enqueue(q.outboundQueue, `jsonb_build_object('message_id', v_id, 'conversation_id', v_conv.${cv("id")}, 'inbox_id', v_conv.${cv("inbox")})`, `'inbox-out:' || v_id::text`)}
    end if;
  end if;${
    notifyOn
      ? `
  if cardinality(v_mentions) > 0 then${notify(`jsonb_build_object(
      'type', 'inbox.mention',
      'tenant', v_conv.${cv("tenant")},
      'actor', inbox_add_message.author,
      'subject_type', 'conversation',
      'subject_id', v_conv.${cv("id")}::text,
      'summary', left(v_body, 140),
      'recipients', to_jsonb(v_mentions),
      'key', 'inbox.mention:' || v_id::text,
      'data', jsonb_build_object('conversationId', v_conv.${cv("id")}, 'messageId', v_id)
    )`)}
  end if;`
      : ""
  }
  return v_id;
end;
$$;
${internal(`${fn("inbox_add_message")}(uuid, jsonb, text, uuid, text)`)}

-- Opens a conversation. Staff (the reply key) or the service name the
-- contact in input.contact (a person id, or the fields resolve_person
-- takes); a signed-in visitor of an in-app inbox with settings.widget = true
-- opens one as themselves. input.message adds the first message.
create or replace function ${fn("start_conversation")}(inbox uuid, input jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inbox ${T("inboxes")}%rowtype;
  v_contact uuid;
  v_contact_user uuid;
  v_conv ${T("conversations")}%rowtype;
  v_id uuid;
  v_staff boolean;
  v_contact_input jsonb := coalesce(input -> 'contact', '{}'::jsonb);
begin
  ${loadRecordUnguarded(`select * into v_inbox from ${T("inboxes")} where ${ib("id")} = start_conversation.inbox${has("inboxes", "archivedAt") ? ` and ${ib("archivedAt")} is null` : ""};`, missing("inbox", "INBOX_NOT_FOUND"), "guard in function")}
  -- A signed-in caller who names no contact on a widget inbox is the
  -- visitor, staff included, so they can try their own widget.
  if not ${service} and (select auth.uid()) is not null and not (input ? 'contact')
    and v_inbox.${ib("channel")} = 'in_app' and coalesce((${or("inboxes", "v_inbox", "settings")} ->> 'widget')::boolean, false) then
    v_staff := false;
    v_contact_input := jsonb_build_object(
      'user_id', (select auth.uid()),
      'name', v_contact_input ->> 'name',
      'email', coalesce((select auth.jwt()) ->> 'email', v_contact_input ->> 'email')
    );
  elsif ${service} or ${q.can(`v_inbox.${ib("tenant")}`, "reply")} then
    v_staff := true;
    if jsonb_typeof(input -> 'contact') = 'string' then
      v_contact_input := jsonb_build_object('id', input ->> 'contact');
    end if;
    if v_contact_input = '{}'::jsonb then
      ${fail("CONTACT_REQUIRED", "input.contact is required", "22023")}
    end if;
  else
    ${forbidden("not allowed to open a conversation in this inbox")}
  end if;
  ${ctx.hook("before_inbox_conversation_start", [
    ["uuid", "start_conversation.inbox"],
    ["jsonb", "start_conversation.input"],
  ])}
  v_contact := ${people.resolve}(v_inbox.${ib("tenant")}, v_contact_input);
  ${contactUser}
  ${openCore(`v_inbox.${ib("tenant")}`)}
  insert into ${T("conversations")} (${columnsOf("conversations", [...w.startHead, ...w.startMid, ...w.startTail])})
  values (
    ${valuesOf([...w.startHead, ...w.startMid])},
    ${valuesOf(w.startTail.filter(([column]) => column === "botMode" || column === "thread"))},
    ${valuesOf(w.startTail.filter(([column]) => column === "assignee" || column === "metadata"))}
  )
  returning * into v_conv;
  if v_contact_user is not null then
    ${join("v_id", `v_inbox.${ib("tenant")}`, `v_contact_user`)}
  end if;
  if v_conv.${cv("assignee")} is not null then
    ${join("v_id", `v_inbox.${ib("tenant")}`, `v_conv.${cv("assignee")}`)}
  end if;
  ${log("opened")}
  ${conversationEvent("inbox_conversation.opened", "")}
  if input ? 'message' then
    perform ${fn("inbox_add_message")}(
      v_conv.${cv("id")},
      case when jsonb_typeof(input -> 'message') = 'string' then jsonb_build_object('body', input ->> 'message') else input -> 'message' end,
      case when v_staff then (case when (select auth.uid()) is null then 'bot' else 'agent' end) else 'contact' end,
      (select auth.uid()),
      case when v_staff then 'outbound' else 'inbound' end
    );
  end if;
  ${ctx.hook("after_inbox_conversation_start", [["uuid", `v_conv.${cv("id")}`]])}
  return ${conversationJson}(v_conv.${cv("id")});
end;
$$;
${authed(`${fn("start_conversation")}(uuid, jsonb)`)}

-- Staff reply or add a note (input.kind = 'note'); the contact writes in
-- their own conversation; the service writes as the bot, the system, or the
-- contact (input.author_type). An agent's reply hands a bot conversation
-- over to staff. Returns the message as list_inbox_messages does.
create or replace function ${fn("send_inbox_message")}(conversation uuid, input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv ${T("conversations")}%rowtype;
  v_id uuid;
  v_author_type text;
  v_direction text;
  v_kind text := coalesce(input ->> 'kind', 'message');
begin
  ${getConversation("send_inbox_message.conversation")}
  if ${service} then
    v_author_type := coalesce(input ->> 'author_type', 'bot');
    v_direction := case when v_author_type = 'contact' then 'inbound' else 'outbound' end;
  elsif ${ownContact} then
    -- The conversation's own contact writes as the contact, staff included.
    if v_kind <> 'message' then
      ${forbidden("contacts cannot write notes")}
    end if;
    if input ? 'files' then
      ${forbidden("contacts attach their own uploads")}
    end if;
    v_author_type := 'contact';
    v_direction := 'inbound';
  elsif ${command("reply", "reply")} then
    v_author_type := 'agent';
    v_direction := 'outbound';
  else
    ${forbidden("not allowed to write in this conversation")}
  end if;
  ${ctx.hook("before_inbox_message_send", [
    ["uuid", "send_inbox_message.conversation"],
    ["jsonb", "send_inbox_message.input"],
  ])}
  v_id := ${fn("inbox_add_message")}(v_conv.${cv("id")}, coalesce(input, '{}'::jsonb) - 'author_type', v_author_type, (select auth.uid()), v_direction);
  if v_author_type = 'agent' and v_kind = 'message' and v_conv.${cv("botMode")} = 'bot' then
    update ${T("conversations")} set ${cv("botMode")} = 'human' where ${cv("id")} = v_conv.${cv("id")} returning * into v_conv;
    ${log("handoff", "jsonb_build_object('from', 'bot', 'to', 'human', 'reason', 'agent_reply')")}
  end if;
  ${ctx.hook("after_inbox_message_send", [["uuid", "v_id"]])}
  return ${messagesJson}(array[v_id]) -> 0;
end;
$$;
${authed(`${fn("send_inbox_message")}(uuid, jsonb)`)}

-- A pending attachment on the conversation for the caller to upload to:
-- staff who reply, or the conversation's contact. Upload the file to its
-- bucket and object_path, call confirm_attachment, then pass its id in
-- send_inbox_message's input.attachments.
create or replace function ${fn("create_inbox_attachment")}(conversation uuid, name text, mime_type text, size bigint)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv ${T("conversations")}%rowtype;
  v_row ${at.table("attachments")}%rowtype;
begin
  select * into v_conv from ${T("conversations")} v where v.${cv("id")} = create_inbox_attachment.conversation;
  if not found or (select auth.uid()) is null or not ${fn("inbox_conversation_allowed")}(v_conv.${cv("id")}::text, true) then
    ${forbidden("not allowed to write in this conversation")}
  end if;
  insert into ${at.table("attachments")} (${a("tenant")}, ${a("subjectType")}, ${a("subjectId")}, ${a("name")}, ${a("mimeType")}, ${a("size")}, ${a("uploadedBy")})
  values (v_conv.${cv("tenant")}, ${core.conversation}, v_conv.${cv("id")}::text, create_inbox_attachment.name, lower(create_inbox_attachment.mime_type), create_inbox_attachment.size, (select auth.uid()))
  returning * into v_row;
  return to_jsonb(v_row);
exception when check_violation then
  ${fail("INBOX_ATTACHMENT_INVALID", "the file's name, type or size is not allowed", "22023")}
end;
$$;
${authed(`${fn("create_inbox_attachment")}(uuid, text, text, bigint)`)}

-- A message that arrived on a channel, for the inbound handler: finds the
-- inbox's conversation for the thread (reopening it) or opens one, resolves
-- the contact by its identity on the channel, and stores the message once
-- per external_id. message.files are stored as pending attachments. Returns
-- { conversation_id, message_id, contact_id, created, duplicate }.
create or replace function ${fn("record_inbound")}(input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_inbox ${T("inboxes")}%rowtype;
  v_contact uuid;
  v_contact_user uuid;
  v_conv ${T("conversations")}%rowtype;
  v_id uuid;
  v_message uuid;
  v_created boolean := false;
  v_duplicate boolean := false;
  v_input jsonb := coalesce(input -> 'message', '{}'::jsonb);
  v_contact_input jsonb := coalesce(input -> 'contact', '{}'::jsonb);
begin
  ${loadRecordUnguarded(`select * into v_inbox from ${T("inboxes")} where ${ib("id")} = (input ->> 'inbox_id')::uuid;`, missing("inbox", "INBOX_NOT_FOUND"), "service caller")}
  if v_contact_input ? 'external_id' and not v_contact_input ? 'identity' then
    v_contact_input := v_contact_input || jsonb_build_object('identity', jsonb_build_object('channel', coalesce(v_contact_input ->> 'channel', ${q.text("inboxes", `v_inbox.${ib("channel")}`)}), 'external_id', v_contact_input ->> 'external_id'));
  end if;
  ${whenAbsent(
    `select * into v_conv from ${T("conversations")}
  where ${cv("inbox")} = v_inbox.${ib("id")} and ${cv("thread")} = input ->> 'thread_id'
  for update;`,
    `v_contact := ${people.resolve}(v_inbox.${ib("tenant")}, v_contact_input);
  ${contactUser}
    ${openCore(`v_inbox.${ib("tenant")}`)}
    insert into ${T("conversations")} (${columnsOf("conversations", w.inboundConversation)})
    values (${valuesOf(w.inboundConversation)})
    returning * into v_conv;
    if v_contact_user is not null then
      ${join("v_id", `v_inbox.${ib("tenant")}`, `v_contact_user`)}
    end if;
    v_created := true;
    ${log("opened", "jsonb_build_object('by', 'channel')")}
    ${conversationEvent("inbox_conversation.opened", "")}`,
  )}
  if v_input ? 'external_id' then
    v_duplicate := exists (select 1 from ${T("details")} d where d.${dt("conversation")} = v_conv.${cv("id")} and d.${dt("externalId")} = v_input ->> 'external_id');
  end if;
  v_message := ${fn("inbox_add_message")}(
    v_conv.${cv("id")},
    v_input - 'kind' - 'attachments',
    case when coalesce(input ->> 'direction', 'inbound') = 'inbound' then 'contact' else coalesce(input ->> 'author_type', 'bot') end,
    null,
    coalesce(input ->> 'direction', 'inbound')
  );
  return jsonb_build_object(
    'conversation_id', v_conv.${cv("id")},
    'message_id', v_message,
    'contact_id', v_conv.${cv("contact")},
    'tenant_id', v_conv.${cv("tenant")},
    'created', v_created,
    'duplicate', v_duplicate
  );
end;
$$;
${serviceGrant(`${fn("record_inbound")}(jsonb)`)}`;
}
