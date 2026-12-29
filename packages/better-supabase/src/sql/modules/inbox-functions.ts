import type { InboxSql } from "./inbox-names.ts";

import { sqlString } from "../../core/template.ts";
import { loadRecord } from "../record-guard.ts";
import { fail } from "../shared.ts";
import { inboxConversationFunctions } from "./inbox-conversation-functions.ts";
import { inboxFunctionParts } from "./inbox-function-parts.ts";
import { inboxMessageFunctions } from "./inbox-message-functions.ts";
import { forbidden, hidden, missing } from "./inbox-names.ts";
import { inboxContactReadAt, inboxReadFunctions } from "./inbox-reads.ts";

/** The SQL functions: the writes and the reads with joined rows. */
export function inboxFunctions(
  q: InboxSql,
  teamFns?: {
    readonly create: string;
    readonly add: string;
    readonly remove: string;
  },
): string {
  const parts = inboxFunctionParts(q);

  const {
    id,
    fn,
    ib,
    mb,
    tm,
    tmm,
    cv,
    people,
    pc,
    dt,
    dl,
    T,
    service,
    core,
    cm,
    ck,
    authed,
    ctx,
    or,
    columnsOf,
    valuesOf,
    w,
    conversationJson,
    messagesJson,
  } = parts;

  return `${inboxContactReadAt(q)}

-- The contact of a conversation the caller reads: the person, in the shape
-- the inbox has always returned. The person table's own policies ask for the
-- contacts read key, which agents and the contact need not hold.
create or replace function ${fn("inbox_contact_json")}(conversation uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not ${fn("inbox_conversation_allowed")}(conversation::text) then
    return null;
  end if;
  return (
    select jsonb_build_object('id', p.${pc("id")}, 'name', ${people.or("p", "name")}, 'email', ${people.or("p", "email")}, 'phone', ${people.or("p", "phone")}, 'avatar_url', ${people.or("p", "avatarUrl")}, 'user_id', ${people.or("p", "user")})
    from ${T("conversations")} v
    join ${people.t} p on p.${pc("id")} = v.${cv("contact")}
    where v.${cv("id")} = inbox_contact_json.conversation
  );
end;
$$;
${authed(`${fn("inbox_contact_json")}(uuid)`)}

-- A conversation with its contact and inbox, as the reads return it.
create or replace function ${conversationJson}(conversation uuid)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
begin
  return (
    select ${q.json("conversations", "v")} || jsonb_build_object(
      'contact', ${fn("inbox_contact_json")}(v.${cv("id")}),
      'inbox', (select jsonb_build_object('id', i.${ib("id")}, 'name', i.${ib("name")}, 'channel', i.${ib("channel")}) from ${T("inboxes")} i where i.${ib("id")} = v.${cv("inbox")}),
      'last_read_at', (select k.${ck("lastReadAt")} from ${core.t("members")} k where k.${ck("conversation")} = v.${cv("id")} and k.${ck("user")} = (select auth.uid())),
      'contact_read_at', ${fn("inbox_contact_read_at")}(v.${cv("id")})
    )
    from ${T("conversations")} v
    where v.${cv("id")} = inbox_conversation_json.conversation
  );
end;
$$;
${authed(`${conversationJson}(uuid)`)}

-- Messages of ids the caller reads, oldest first, as the messaging core
-- returns them (author, files and reactions included) with the inbox's own
-- fields. Staff also get notes and each outbound message's delivery. It runs
-- as its owner so a contact sees the files and reactions of their messages.
create or replace function ${messagesJson}(ids uuid[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_ids uuid[];
begin
  select array_agg(m.${cm("id")}) into v_ids
  from ${core.t("messages")} m
  join ${T("details")} d on d.${dt("message")} = m.${cm("id")}
  where m.${cm("id")} = any (inbox_messages_json.ids)
    and m.${cm("sentAt")} is not null
    and ${fn("inbox_conversation_allowed")}(d.${dt("conversation")}::text)
    and (m.${cm("kind")} = 'message' or ${fn("inbox_note_readable")}(d.${dt("conversation")}));
  if v_ids is null then
    return '[]'::jsonb;
  end if;
  return (
    select coalesce(jsonb_agg(x.item || ${q.json("details", "d")} || jsonb_build_object('delivery', case when ${fn("inbox_note_readable")}(d.${dt("conversation")}) then (
      select jsonb_build_object('status', l.${dl("status")}, 'channel', l.${dl("channel")}, 'error', ${or("deliveries", "l", "error")}, 'updated_at', l.${dl("updatedAt")}, 'delivered_at', ${or("deliveries", "l", "deliveredAt")}, 'read_at', ${or("deliveries", "l", "readAt")}, 'failed_at', ${or("deliveries", "l", "failedAt")})
      from ${T("deliveries")} l where l.${dl("message")} = d.${dt("message")}
      order by l.${dl("createdAt")} limit 1
    ) end) order by x.n), '[]'::jsonb)
    from jsonb_array_elements(${core.fn("messaging_messages_json")}(v_ids)) with ordinality as x (item, n)
    join ${T("details")} d on d.${dt("message")} = (x.item ->> ${sqlString(cm("id").replaceAll('"', ""))})::uuid
  );
end;
$$;
${authed(`${messagesJson}(uuid[])`)}

create or replace function ${fn("create_inbox")}(tenant ${id}, name text, channel text default 'in_app', settings jsonb default '{}'::jsonb, bot_mode text default 'human', address text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${T("inboxes")}%rowtype;
begin
  if not (${service} or ${q.can("create_inbox.tenant", "manage")}) then
    ${forbidden("not allowed to manage inboxes")}
  end if;
  insert into ${T("inboxes")} (${columnsOf("inboxes", w.newInbox)})
  values (${valuesOf(w.newInbox)})
  returning * into v_row;
  return ${q.json("inboxes", "v_row")};
end;
$$;
${authed(`${fn("create_inbox")}(${id}, text, text, jsonb, text, text)`)}

-- patch keys: name, settings (merged), bot_mode, address, installation_id,
-- archived (true archives, false restores).
create or replace function ${fn("update_inbox")}(inbox uuid, patch jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${T("inboxes")}%rowtype;
begin
  ${loadRecord(`select * into v_row from ${T("inboxes")} where ${ib("id")} = update_inbox.inbox for update;`, missing("inbox", "INBOX_NOT_FOUND"), hidden(q, `v_row.${ib("tenant")}`, missing("inbox", "INBOX_NOT_FOUND")))}
  if not (${service} or ${q.can(`v_row.${ib("tenant")}`, "manage")}) then
    ${forbidden("not allowed to manage inboxes")}
  end if;
  update ${T("inboxes")} set
    ${w.inboxPatch.map(([column, value]) => `${ib(column)} = ${value}`).join(",\n    ")}
  where ${ib("id")} = update_inbox.inbox
  returning * into v_row;
  return ${q.json("inboxes", "v_row")};
end;
$$;
${authed(`${fn("update_inbox")}(uuid, jsonb)`)}

-- Adds or updates a member; a null role removes them.
create or replace function ${fn("set_inbox_member")}(inbox uuid, member uuid, role text default 'agent')
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${id};
begin
  ${loadRecord(`select ${ib("tenant")} into v_tenant from ${T("inboxes")} where ${ib("id")} = set_inbox_member.inbox;`, missing("inbox", "INBOX_NOT_FOUND"), hidden(q, "v_tenant", missing("inbox", "INBOX_NOT_FOUND")))}
  if not (${service} or ${q.can("v_tenant", "manage")}) then
    ${forbidden("not allowed to manage inboxes")}
  end if;
  if role is null then
    delete from ${T("members")} m where m.${mb("inbox")} = set_inbox_member.inbox and m.${mb("user")} = ${ctx.owns("members") ? "member" : "set_inbox_member.member"};
    return found;
  end if;
  if not ${ctx.scope.canUser("member", "v_tenant", q.key("read"))} then
    ${fail("INBOX_MEMBER_INVALID", "user cannot read this inbox", "22023")}
  end if;
  insert into ${T("members")} (${mb("inbox")}, ${mb("user")}, ${mb("role")}) values (set_inbox_member.inbox, member, ${q.cast("members", "role", "role")})
  on conflict (${mb("inbox")}, ${mb("user")}) do update set ${mb("role")} = excluded.${mb("role")};
  return true;
end;
$$;
${authed(`${fn("set_inbox_member")}(uuid, uuid, text)`)}

create or replace function ${fn("create_inbox_team")}(tenant ${id}, name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (${service} or ${q.can("create_inbox_team.tenant", "manage")}) then
    ${forbidden("not allowed to manage inboxes")}
  end if;
  ${
    teamFns
      ? `return ${teamFns.create}(create_inbox_team.tenant, create_inbox_team.name, null);`
      : `declare
    v_row ${T("teams")}%rowtype;
  begin
    insert into ${T("teams")} (${tm("tenant")}, ${tm("name")}) values (create_inbox_team.tenant, create_inbox_team.name)
    returning * into v_row;
    return ${q.json("teams", "v_row")};
  end;`
  }
end;
$$;
${authed(`${fn("create_inbox_team")}(${id}, text)`)}

create or replace function ${fn("set_inbox_team_member")}(team uuid, member uuid, present boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
${
  teamFns
    ? `begin
  if not coalesce(present, true) then
    return ${teamFns.remove}(set_inbox_team_member.team, member);
  end if;
  return ${teamFns.add}(set_inbox_team_member.team, member);
end;`
    : `declare
  v_tenant ${id};
begin
  ${loadRecord(
    `select ${tm("tenant")} into v_tenant from ${T("teams")} where ${tm("id")} = set_inbox_team_member.team;`,
    missing("team", "INBOX_TEAM_NOT_FOUND"),
    `if not (${service} or ${q.can("v_tenant", "manage")}) then
    ${forbidden("not allowed to manage inboxes")}
  end if;`,
  )}
  if not coalesce(present, true) then
    delete from ${T("teamMembers")} t where t.${tmm("team")} = set_inbox_team_member.team and t.${tmm("user")} = ${ctx.owns("teamMembers") ? "member" : "set_inbox_team_member.member"};
    return found;
  end if;
  insert into ${T("teamMembers")} (${tmm("team")}, ${tmm("user")}) values (set_inbox_team_member.team, member)
  on conflict do nothing;
  return true;
end;`
}
$$;
${authed(`${fn("set_inbox_team_member")}(uuid, uuid, boolean)`)}

${inboxMessageFunctions(parts)}

${inboxConversationFunctions(parts)}

${inboxReadFunctions(q)}`;
}
