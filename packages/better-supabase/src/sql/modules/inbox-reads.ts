import type { BlockSqlContext } from "../context.ts";
import type { InboxSql } from "./inbox-names.ts";

import {
  filterAny,
  filterFirst,
  filterHasInvalid,
  filterSet,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { fail, pageSize } from "../shared.ts";
import { forbidden, messageSeen, missing } from "./inbox-names.ts";
import { inboxCatalogPages } from "./inbox-pages.ts";
import { keysetAfter, keysetBefore } from "./keyset.ts";

const PRIORITIES = ["low", "normal", "high", "urgent"] as const;
const SLA_STATES = ["ok", "due", "breached", "met"] as const;

/** The reads: conversation and message pages, one of each, events and counts. */
export function inboxReadFunctions(q: InboxSql): string {
  const { id, fn } = q;
  const cv = q.cols("conversations");
  const ev = q.cols("events");
  const T = (name: string): string => q.t(name);
  const core = q.core;
  const cm = core.cols("messages");
  const ck = core.cols("members");
  const ib = q.cols("inboxes");
  const conversationJson = fn("inbox_conversation_json");
  const messagesJson = fn("inbox_messages_json");

  const authed = (signature: string): string =>
    `revoke execute on function ${signature} from public, anon;
grant execute on function ${signature} to authenticated, service_role;`;

  // The contact's name and email come through inbox_contacts_json: the person
  // table asks for the contacts read key, which an agent need not hold. One
  // call finds the matching people, so a search never asks per conversation.
  const searched = [
    ...(["subject", "preview"] as const)
      .filter((column) => q.has("conversations", column))
      .map(
        (column) => `v.${cv(column)} ilike '%' || (filter ->> 'search') || '%'`,
      ),
    ...((["name", "email"] as const).some((column) => q.people.has(column))
      ? [
          `v.${cv("id")} in (select m.conversation from ${fn("inbox_contacts_json")}(null, list_inbox_conversations.tenant, filter ->> 'search') m)`,
        ]
      : []),
  ];

  const conversationIdKey = {
    expr: `x.${cv("id")}`,
    dir: "desc",
    type: "uuid",
  } as const;

  const searchedPage = [
    ...(["subject", "preview"] as const)
      .filter((column) => q.has("conversations", column))
      .map((column) => `x.${cv(column)} ilike v_search`),
    ...((["name", "email"] as const).some((column) => q.people.has(column))
      ? [
          `x.${cv("id")} in (select m.conversation from ${fn("inbox_contacts_json")}(null, page_inbox_conversations.tenant, v_filters ->> 'search') m)`,
        ]
      : []),
  ];

  const status = q.text("conversations", `x.${cv("status")}`);

  const hasPriority = q.has("conversations", "priority");

  const priority = hasPriority
    ? q.text("conversations", `x.${cv("priority")}`)
    : "null::text";

  // The first response state the queue shows, from the conversation's own
  // timestamps: met (answered, nothing inbound or resolved), breached (waited
  // slaMinutes), due (waited half of it) or ok.
  const hasSla =
    q.has("conversations", "firstResponseAt") &&
    q.has("conversations", "lastInboundAt");

  const sla = hasSla
    ? `(case when x.${cv("firstResponseAt")} is not null or x.${cv("lastInboundAt")} is null or ${status} = 'resolved' then 'met'
      when now() - x.${cv("lastInboundAt")} >= make_interval(mins => v_sla_minutes) then 'breached'
      when now() - x.${cv("lastInboundAt")} >= make_interval(secs => v_sla_minutes * 30) then 'due'
      else 'ok' end)`
    : "null::text";

  const tags = q.ctx.installed("tags") ? q.ctx.of("tags") : undefined;

  const tagged =
    tags !== undefined && tags.mode !== "custom" && tags.hasTable("taggings")
      ? tags
      : undefined;

  const tagFilter =
    tagged === undefined
      ? "true"
      : `(v_tags is null or ${fn("inbox_conversation_tagged")}(x.${cv("id")}, v_tags))`;

  const conversationPage = {
    name: "page_inbox_conversations",
    from: T("conversations"),
    alias: "x",
    where: [
      `(page_inbox_conversations.tenant is null or x.${cv("tenant")} = page_inbox_conversations.tenant)`,
      filterAny("inboxId", `x.${cv("inbox")}`, "uuid"),
      filterAny("teamId", `x.${cv("team")}`, "uuid"),
      filterAny("contactId", `x.${cv("contact")}`, "uuid"),
      `(case when not ${filterSet("status")} then ${status} = 'open' when v_filters -> 'status' ? 'all' then true else ${filterAny("status", status)} end)`,
      `(case v_assignee when 'me' then x.${cv("assignee")} = (select auth.uid()) when 'unassigned' then x.${cv("assignee")} is null else v_assignee is null or x.${cv("assignee")} = v_assignee::uuid end)`,
      `(v_search is null${searchedPage.map((column) => ` or ${column}`).join("")})`,
      filterAny("priority", priority),
      filterAny("sla", sla),
      tagFilter,
    ],
    keys: [
      { expr: `x.${cv("lastMessageAt")}`, dir: "desc", type: "timestamptz" },
      conversationIdKey,
    ],
    sorts: {
      lastMessageAt: [
        { expr: `x.${cv("lastMessageAt")}`, dir: "desc", type: "timestamptz" },
        conversationIdKey,
      ],
      createdAt: [
        { expr: `x.${cv("createdAt")}`, dir: "desc", type: "timestamptz" },
        conversationIdKey,
      ],
    },
    facets: { status, inboxId: `x.${cv("inbox")}`, priority, sla },
    rowJson: `${conversationJson}(x.${cv("id")}) || jsonb_build_object('unread', x.${cv("lastMessageAt")} > coalesce((select k.${ck("lastReadAt")} from ${core.t("members")} k where k.${ck("conversation")} = x.${cv("id")} and k.${ck("user")} = (select auth.uid())), '-infinity'::timestamptz))`,
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("INBOX_INVALID", message, "22023"),
  } as const;

  return `${inboxContactsFunctions(q)}

-- Conversations the caller reads (staff of the tenant, or a contact's own),
-- newest activity first. filter: inbox_id, status ('all' for every status),
-- assignee ('me', 'unassigned' or an id), team_id, contact_id, search,
-- before ({ last_message_at, id } of the previous page's last item), limit.
-- The page is cut first, then the inbox, the caller's read time and the
-- contacts join it in one pass (the contacts through inbox_contacts_json, which
-- asks the permission once per tenant), not one lookup per conversation.
create or replace function ${fn("list_inbox_conversations")}(tenant ${id} default null, filter jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  return (
    with page as materialized (
      select v.${cv("id")} as id, v.${cv("inbox")} as inbox, v.${cv("lastMessageAt")} as last_message_at, ${q.json("conversations", "v")} as body
      from ${T("conversations")} v
      where (list_inbox_conversations.tenant is null or v.${cv("tenant")} = list_inbox_conversations.tenant)
        and (filter ->> 'inbox_id' is null or v.${cv("inbox")} = (filter ->> 'inbox_id')::uuid)
        and (coalesce(filter ->> 'status', 'open') = 'all' or ${q.text("conversations", `v.${cv("status")}`)} = coalesce(filter ->> 'status', 'open'))
        and (case filter ->> 'assignee'
          when 'me' then v.${cv("assignee")} = (select auth.uid())
          when 'unassigned' then v.${cv("assignee")} is null
          else filter ->> 'assignee' is null or v.${cv("assignee")} = (filter ->> 'assignee')::uuid end)
        and (filter ->> 'team_id' is null or v.${cv("team")} = (filter ->> 'team_id')::uuid)
        and (filter ->> 'contact_id' is null or v.${cv("contact")} = (filter ->> 'contact_id')::uuid)
        and (nullif(filter ->> 'search', '') is null${searched
          .map(
            (column) => `
          or ${column}`,
          )
          .join("")})
        and (filter -> 'before' is null
          or (v.${cv("lastMessageAt")}, v.${cv("id")}) < ((filter -> 'before' ->> 'last_message_at')::timestamptz, (filter -> 'before' ->> 'id')::uuid))
      order by v.${cv("lastMessageAt")} desc, v.${cv("id")} desc
      limit ${pageSize("(filter ->> 'limit')::integer", 50, 200)}
    ), contacts as materialized (
      select c.conversation, c.contact, c.contact_read_at
      from ${fn("inbox_contacts_json")}((select coalesce(array_agg(page.id), '{}') from page)) c
    )
    select coalesce(jsonb_agg(
      page.body || jsonb_build_object(
        'contact', contacts.contact,
        'inbox', box.item,
        'last_read_at', seen.at,
        'contact_read_at', contacts.contact_read_at,
        'unread', page.last_message_at > coalesce(seen.at, '-infinity'::timestamptz))
      order by page.last_message_at desc, page.id desc), '[]'::jsonb)
    from page
    left join contacts on contacts.conversation = page.id
    left join lateral (
      select jsonb_build_object('id', i.${ib("id")}, 'name', i.${ib("name")}, 'channel', i.${ib("channel")}) as item
      from ${T("inboxes")} i where i.${ib("id")} = page.inbox
    ) box on true
    left join lateral (
      select k.${ck("lastReadAt")} as at
      from ${core.t("members")} k
      where k.${ck("conversation")} = page.id and k.${ck("user")} = (select auth.uid())
    ) seen on true
  );
end;
$$;
${authed(`${fn("list_inbox_conversations")}(${id}, jsonb)`)}

-- The conversations the caller reads as a keyset page (ADR 1077), newest
-- activity first. filters is { inboxId, teamId, contactId (each a value or a
-- list of uuids), status (a value or a list; 'all' reads every status, open
-- by default), assignee ('me', 'unassigned' or an id), search (subject,
-- preview, contact name and email), priority (low, normal, high, urgent),
-- sla (ok, due, breached, met: the first response state, with slaMinutes the
-- target, 60 by default), tagId (conversations tagged with any of the tags,
-- through the tags block), sort (lastMessageAt, createdAt), direction, facet
-- (status, inboxId, priority, sla), count, limit, after, paged, total,
-- totalCap }.
create or replace function ${fn("page_inbox_conversations")}(tenant ${id} default null, filters jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_inbox_conversations.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  v_assignee text := ${filterFirst("assignee")};
  v_sla_minutes integer;
  v_tags uuid[];
  ${listDeclare(conversationPage)}
begin
  if ${filterSet("priority")} and ${hasPriority ? filterHasInvalid("priority", PRIORITIES) : "true"} then
    ${fail("INBOX_INVALID", hasPriority ? "priority is low, normal, high or urgent" : "this conversations table has no priority column", "22023")}
  end if;
  if ${filterSet("sla")} and ${hasSla ? filterHasInvalid("sla", SLA_STATES) : "true"} then
    ${fail("INBOX_INVALID", hasSla ? "sla is ok, due, breached or met" : "this conversations table has no first response or last inbound column", "22023")}
  end if;
  ${
    tagged === undefined
      ? `if ${filterSet("tagId")} then
    ${fail("INBOX_INVALID", "install the tags block to filter conversations by tag", "22023")}
  end if;`
      : `if ${filterHasInvalid("tagId")} then
    ${fail("INBOX_INVALID", "tagId is a uuid", "22023")}
  end if;
  if ${filterSet("tagId")} then
    v_tags := array(select jsonb_array_elements_text(case when jsonb_typeof(v_filters -> 'tagId') = 'array' then v_filters -> 'tagId' else jsonb_build_array(v_filters -> 'tagId') end))::uuid[];
  end if;`
  }
  v_sla_minutes := 60;
  if ${filterFirst("slaMinutes")} is not null then
    if ${filterFirst("slaMinutes")} !~ '^[1-9][0-9]{0,5}$' then
      ${fail("INBOX_INVALID", "slaMinutes is a whole number of minutes, at least 1", "22023")}
    end if;
    v_sla_minutes := ${filterFirst("slaMinutes")}::integer;
  end if;
  if ${filterHasInvalid("inboxId")} or ${filterHasInvalid("teamId")} or ${filterHasInvalid("contactId")} then
    ${fail("INBOX_INVALID", "inboxId, teamId and contactId are uuids", "22023")}
  end if;
  if v_assignee is not null and v_assignee not in ('me', 'unassigned') and v_assignee !~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    ${fail("INBOX_INVALID", "assignee is me, unassigned or an id", "22023")}
  end if;
  ${listBody(conversationPage)}
end;
$$;
${authed(`${fn("page_inbox_conversations")}(${id}, jsonb)`)}

create or replace function ${fn("get_conversation")}(conversation uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select ${conversationJson}(v.${cv("id")}) from ${T("conversations")} v where v.${cv("id")} = ${q.ctx.owns("conversations") ? "conversation" : "get_conversation.conversation"};
$$;
${authed(`${fn("get_conversation")}(uuid)`)}

${inboxCatalogPages(q)}
${tagged === undefined ? "" : inboxTaggedFunction(q, tagged)}

-- A page of messages, oldest first: the newest before the cursor before and
-- before_id (the first message's sentAt and id), or with after and after_id
-- (the last message's) the oldest after it. Staff also get notes and each
-- outbound message's delivery.
drop function if exists ${fn("list_inbox_messages")}(uuid, timestamptz, integer, timestamptz);
create or replace function ${fn("list_inbox_messages")}(conversation uuid, before timestamptz default null, before_id uuid default null, max integer default 50, after timestamptz default null, after_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${fn("inbox_conversation_allowed")}(list_inbox_messages.conversation::text) then
    return '[]'::jsonb;
  end if;
  return ${messagesJson}(array(
    select m.${cm("id")} from ${core.t("messages")} m
    where m.${cm("conversation")} = list_inbox_messages.conversation
      and m.${cm("sentAt")} is not null
      and ${keysetBefore(`m.${cm("sentAt")}`, `m.${cm("id")}`, "list_inbox_messages.before", "list_inbox_messages.before_id")}
      and ${keysetAfter(`m.${cm("sentAt")}`, `m.${cm("id")}`, "list_inbox_messages.after", "list_inbox_messages.after_id")}
      and (m.${cm("kind")} = 'message' or ${fn("inbox_note_readable")}(list_inbox_messages.conversation))
    order by
      case when list_inbox_messages.after is null then m.${cm("sentAt")} end desc,
      case when list_inbox_messages.after is null then m.${cm("id")} end desc,
      m.${cm("sentAt")}, m.${cm("id")}
    limit ${pageSize("list_inbox_messages.max", 50, 200)}
  ));
end;
$$;
${authed(`${fn("list_inbox_messages")}(uuid, timestamptz, uuid, integer, timestamptz, uuid)`)}

-- One message as list_inbox_messages returns it, for a Realtime ping.
create or replace function ${fn("get_inbox_message")}(message uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select ${messagesJson}(array[get_inbox_message.message]) -> 0;
$$;
${authed(`${fn("get_inbox_message")}(uuid)`)}

-- The conversation's activity log, for staff.
create or replace function ${fn("list_conversation_events")}(conversation uuid)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(${q.json("events", "e")} order by e.${ev("id")}), '[]'::jsonb)
  from ${T("events")} e where e.${ev("conversation")} = list_conversation_events.conversation;
$$;
${authed(`${fn("list_conversation_events")}(uuid)`)}

-- Counts of open conversations for the caller: all, assigned to them,
-- unassigned, and those with activity since they last read them.
create or replace function ${fn("inbox_counts")}(tenant ${id})
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  return (
    select jsonb_build_object(
      'open', count(*),
      'mine', count(*) filter (where v.${cv("assignee")} = (select auth.uid())),
      'unassigned', count(*) filter (where v.${cv("assignee")} is null),
      'unread', count(*) filter (where v.${cv("lastMessageAt")} > coalesce(k.${ck("lastReadAt")}, '-infinity'::timestamptz)
        and (v.${cv("assignee")} is null or v.${cv("assignee")} = (select auth.uid())))
    )
    from ${T("conversations")} v
    left join ${core.t("members")} k on k.${ck("conversation")} = v.${cv("id")} and k.${ck("user")} = (select auth.uid())
    where v.${cv("tenant")} = inbox_counts.tenant and v.${cv("status")} = 'open'
  );
end;
$$;
${authed(`${fn("inbox_counts")}(${id})`)}`;
}

/**
 * `react_to_inbox_message` with the `reactions` module: the caller's reaction
 * on a core message, kept in that module's table, with a ping on the
 * conversation topic. Without the module it refuses.
 */
export function inboxReactFunction(q: InboxSql): string {
  const { fn, core } = q;
  const cm = core.cols("messages");
  const dt = q.cols("details");
  const ctx = q.ctx;
  const signature = `${fn("react_to_inbox_message")}(uuid, text, boolean, text)`;

  const authed = `revoke execute on function ${signature} from public, anon;
grant execute on function ${signature} to authenticated, service_role;`;

  const head = `-- Adds or removes the caller's reaction on a message (staff with the reply
-- key on a note); the service passes actor (a user id, or a name such as the
-- bot's). Returns the message's reactions.
create or replace function ${fn("react_to_inbox_message")}(message uuid, emoji text, present boolean default true, actor text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$`;

  if (!ctx.installed("reactions") || ctx.of("reactions").mode === "custom") {
    return `${head}
begin
  ${fail("INBOX_REACTIONS_MISSING", "install the reactions block to react to messages", "0A000")}
end;
$$;
${authed}`;
  }

  const reactions = ctx.of("reactions");
  const table = reactions.table("reactions");
  const r = (column: string): string => reactions.col("reactions", column);

  return `${head}
declare
  -- A record, not the core table's row type: messaging renders after this
  -- block.
  v_msg record;
  v_conversation uuid;
  v_who text;
begin
  select m.* into v_msg from ${core.t("messages")} m
  join ${q.t("details")} d on d.${dt("message")} = m.${cm("id")}
  where m.${cm("id")} = react_to_inbox_message.message and m.${cm("deletedAt")} is null;
  if not found or not ${messageSeen(q)} then
    ${missing("message", "MESSAGE_NOT_FOUND")}
  end if;
  v_conversation := v_msg.${cm("conversation")};
  if ${q.service} then
    v_who := coalesce(react_to_inbox_message.actor, 'bot');
  elsif v_msg.${cm("kind")} = 'message' and ${fn("inbox_conversation_allowed")}(v_conversation::text, true) then
    v_who := (select auth.uid())::text;
  elsif v_msg.${cm("kind")} = 'note' and ${q.can(`v_msg.${cm("tenant")}`, "reply")} then
    v_who := (select auth.uid())::text;
  else
    ${forbidden("not allowed to react to this message")}
  end if;
  if length(react_to_inbox_message.emoji) not between 1 and 64 then
    ${fail("INBOX_REACTION_INVALID", "emoji must be 1 to 64 characters", "22023")}
  end if;
  if coalesce(react_to_inbox_message.present, true) then
    insert into ${table} (${r("tenant")}, ${r("subjectType")}, ${r("subjectId")}, ${r("actor")}, ${r("user")}, ${r("emoji")})
    values (v_msg.${cm("tenant")}, ${core.message}, v_msg.${cm("id")}::text, v_who, case when v_who ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_who::uuid end, react_to_inbox_message.emoji)
    on conflict do nothing;
  else
    delete from ${table} x
    where x.${r("subjectType")} = ${core.message} and x.${r("subjectId")} = v_msg.${cm("id")}::text
      and x.${r("actor")} = v_who and x.${r("emoji")} = react_to_inbox_message.emoji;
  end if;
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is not null then
    perform realtime.send(
      jsonb_build_object('conversationId', v_conversation, 'messageId', v_msg.${cm("id")}),
      'message_updated',
      ${core.topic("v_conversation")},
      true
    );
  end if;
  return coalesce(${reactions.fn("reaction_summary")}(v_msg.${cm("tenant")}, ${core.message}, array[v_msg.${cm("id")}::text]) -> v_msg.${cm("id")}::text, '[]'::jsonb);
end;
$$;
${authed}`;
}

/** When the contact last read a conversation, for staff read receipts. */
export function inboxContactReadAt(q: InboxSql): string {
  const { fn, people } = q;
  const cv = q.cols("conversations");
  const ck = q.core.cols("members");

  return `-- When the contact last read the conversation, for staff read receipts.
create or replace function ${fn("inbox_contact_read_at")}(conversation uuid)
returns timestamptz
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return (
    select k.${ck("lastReadAt")}
    from ${q.t("conversations")} v
    join ${people.t} p on p.${people.c("id")} = v.${cv("contact")}
    join ${q.core.t("members")} k on k.${ck("conversation")} = v.${cv("id")} and k.${ck("user")} = p.${people.c("user")}
    where v.${cv("id")} = inbox_contact_read_at.conversation
      and (${q.service} or ${q.can(`v.${cv("tenant")}`, "read")})
  );
end;
$$;
revoke execute on function ${fn("inbox_contact_read_at")}(uuid) from public, anon;
grant execute on function ${fn("inbox_contact_read_at")}(uuid) to authenticated, service_role;`;
}

/**
 * The contacts of many conversations in one pass, or the conversations whose
 * contact matches a search term. It runs as its owner, like
 * `inbox_contact_json`, and asks the staff permission once per tenant instead
 * of once per conversation. It is plpgsql, so the contacts and messaging tables
 * bind when it runs, not when the inbox renders.
 */
function inboxContactsFunctions(q: InboxSql): string {
  const { fn, people } = q;
  const cv = q.cols("conversations");
  const ck = q.core.cols("members");
  const pc = people.c;

  const staff = (tenant: string): string =>
    `(${q.service} or coalesce(${q.can(tenant, "read")}, false))`;

  const matches = (["name", "email"] as const)
    .filter((column) => people.has(column))
    .map(
      (column) =>
        `p.${pc(column)} ilike '%' || inbox_contacts_json.term || '%'`,
    );

  return `-- Contact and read time of conversations, as inbox_contact_json and
-- inbox_contact_read_at return them one at a time: the contact for staff of
-- the tenant or the contact's own account, the read time for staff only. ids
-- picks conversations; term (with an optional tenant) picks those whose
-- contact's name or email contains it. The permission is asked once per tenant.
create or replace function ${fn("inbox_contacts_json")}(ids uuid[] default null, tenant ${q.id} default null, term text default null)
returns table (conversation uuid, contact jsonb, contact_read_at timestamptz)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return query
  with c as (
    select v.${cv("id")} as id, v.${cv("tenant")} as scope, v.${cv("contact")} as person
    from ${q.t("conversations")} v
    where (inbox_contacts_json.ids is not null or inbox_contacts_json.term is not null)
      and (inbox_contacts_json.ids is null or v.${cv("id")} = any (inbox_contacts_json.ids))
      and (inbox_contacts_json.tenant is null or v.${cv("tenant")} = inbox_contacts_json.tenant)
  ), staff as (
    select t.scope, ${staff("t.scope")} as ok
    from (select distinct c.scope from c) t
  )
  select c.id,
    case when s.ok or p.${pc("user")} = (select auth.uid()) then
      jsonb_build_object('id', p.${pc("id")}, 'name', ${people.or("p", "name")}, 'email', ${people.or("p", "email")}, 'phone', ${people.or("p", "phone")}, 'avatar_url', ${people.or("p", "avatarUrl")}, 'user_id', ${people.or("p", "user")})
    end,
    case when s.ok then (
      select k.${ck("lastReadAt")} from ${q.core.t("members")} k
      where k.${ck("conversation")} = c.id and k.${ck("user")} = p.${pc("user")}
    ) end
  from c
  join staff s on s.scope = c.scope
  join ${people.t} p on p.${pc("id")} = c.person
  where inbox_contacts_json.term is null
    or ((s.ok or p.${pc("user")} = (select auth.uid())) and (${matches.length > 0 ? matches.join("\n      or ") : "false"}));
end;
$$;
revoke execute on function ${fn("inbox_contacts_json")}(uuid[], ${q.id}, text) from public, anon;
grant execute on function ${fn("inbox_contacts_json")}(uuid[], ${q.id}, text) to authenticated, service_role;`;
}

/**
 * Whether a conversation carries any of the tags, for the `tagId` filter. The
 * tags block's link table has no read policy for members, so this runs as its
 * owner and answers only for staff of the conversation's tenant (or the service
 * role).
 */
function inboxTaggedFunction(q: InboxSql, tagged: BlockSqlContext): string {
  const { fn } = q;
  const cv = q.cols("conversations");
  const tag = (column: string): string => tagged.col("taggings", column);

  return `-- Whether the conversation carries any of the tags, for staff of its
-- tenant. The link table has no member read policy, so it runs as its owner.
create or replace function ${fn("inbox_conversation_tagged")}(conversation uuid, tag_ids uuid[])
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from ${q.t("conversations")} v
    join ${tagged.table("taggings")} g on g.${tag("subjectType")} = ${q.core.conversation} and g.${tag("subjectId")} = v.${cv("id")}::text
    where v.${cv("id")} = inbox_conversation_tagged.conversation
      and g.${tag("tag")} = any (inbox_conversation_tagged.tag_ids)
      and (${q.service} or coalesce(${q.can(`v.${cv("tenant")}`, "read")}, false))
  );
$$;
revoke execute on function ${fn("inbox_conversation_tagged")}(uuid, uuid[]) from public, anon;
grant execute on function ${fn("inbox_conversation_tagged")}(uuid, uuid[]) to authenticated, service_role;`;
}
