import type { MessagingSql } from "./messaging-names.ts";

import { sqlString } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { triggerGrant } from "../shared.ts";
import { appUniqueIndex, lockModuleTable } from "./over-app.ts";

export const MESSAGE_RESERVED = ["fields"] as const;

/** The longest thread summary `upsert_thread_summary` stores. */
export const MAX_SUMMARY_LENGTH = 20_000;

/**
 * Whether the caller may read conversation row `alias`: the tenant's read key
 * (or, for a record's conversation, the key on the record through its subject's
 * scope), then membership, the tenant, or the linked record by `access`. It
 * runs as the caller (policies and `security invoker` functions), so
 * `can_subject` reads the record under its own policies. A policy checks the
 * tenant against the set of tenants where the caller holds the key, once per
 * query.
 */
export function conversationReadable(
  q: MessagingSql,
  alias: string,
  options: {
    readonly policy?: boolean;
    /**
     * SQL that decides the `subject` access branch instead of a `can_subject`
     * call per row, such as membership in a set `can_subjects` returned.
     */
    readonly subjectRead?: string;
  } = {},
): string {
  const cv = q.cols("conversations");
  const tenant = `${alias}.${cv("tenant")}`;

  const inTenant =
    options.policy === true
      ? q.ctx.scope.check(tenant, q.key("read"))
      : q.can(tenant, "read");

  const onRecord = q.onRecord(
    `${alias}.${cv("subjectType")}`,
    `${alias}.${cv("subjectId")}`,
    "read",
  );

  const follows = q.followsRecord(
    `${alias}.${cv("subjectType")}`,
    `${alias}.${cv("subjectId")}`,
  );

  const scopedHeld =
    onRecord === undefined
      ? inTenant
      : `(${inTenant}
    or (${alias}.${cv("access")} = 'subject' and ${onRecord}))`;

  const held =
    follows === undefined
      ? scopedHeld
      : `(${scopedHeld}
    or (${alias}.${cv("access")} = 'subject' and ${follows}))`;

  const readable = `(${held}
    and case ${alias}.${cv("access")}
      when 'tenant' then true
      when 'members' then ${q.fn("is_conversation_member")}(${alias}.${cv("id")})
      when 'subject' then ${options.subjectRead ?? `coalesce(${q.ctx.of("subjects").fn("can_subject")}(${alias}.${cv("subjectType")}, ${alias}.${cv("subjectId")}, 'read'), false)`}
      else false
    end)${guestOnRecord(q, alias, "read")}`;

  if (!q.ctx.installed("inbox")) {
    return readable;
  }

  return `(case when ${alias}.${cv("kind")} = 'inbox'
    then ${q.ctx.of("inbox").fn("inbox_conversation_allowed")}(${alias}.${cv("id")}::text)
    else ${readable} end)`;
}

/**
 * A guest granted `action` on the record of a record conversation (ADR 0070);
 * empty without the guests module.
 */
export function guestOnRecord(
  q: MessagingSql,
  alias: string,
  action: "read" | "comment",
): string {
  const cv = q.cols("conversations");

  const guest = q.ctx.scope.guest(
    `${alias}.${cv("tenant")}`,
    `${alias}.${cv("subjectType")}`,
    `${alias}.${cv("subjectId")}`,
    action,
  );

  return guest === "false"
    ? ""
    : `
    or (${alias}.${cv("kind")} = 'subject' and ${guest})`;
}

/**
 * With the inbox: a note shows to the inbox's staff only. `alias` qualifies the
 * message's columns.
 */
export function noteReadable(q: MessagingSql, alias?: string): string {
  const ms = q.cols("messages");
  const at = alias === undefined ? "" : `${alias}.`;

  return q.ctx.installed("inbox")
    ? `\n  and (${at}${ms("kind")} = 'message' or ${q.ctx.of("inbox").fn("inbox_note_readable")}(${at}${ms("conversation")}))`
    : "";
}

interface TableDdl {
  readonly conversations: string;
  readonly members: string;
  readonly messages: string;
  readonly edits: string;
  readonly reads: string;
  readonly recordMentions: string;
  readonly summaries: string;
}

function tableDdl(q: MessagingSql): TableDdl {
  const { ctx, t, id } = q;
  const cv = q.cols("conversations");
  const mb = q.cols("members");
  const ms = q.cols("messages");
  const ed = q.cols("edits");
  const rd = q.cols("reads");
  const rm = q.cols("recordMentions");
  const su = q.cols("summaries");
  const idx = (name: string): string => ctx.naming.rename(name);

  const lock = (table: string): string =>
    lockModuleTable(ctx, table, { read: true });

  // A column definition, left out when the app maps the column to null.
  const column = (
    table: string,
    logical: string,
    definition: (name: string) => string,
  ): string =>
    ctx.has(table, logical)
      ? `\n  ${definition(ctx.col(table, logical))},`
      : "";

  // The author's kind and name reach a table that already exists, or one the
  // app declares, through the same statement (ADRs 0325 and 1161).
  const actorColumns = (["authorKind", "authorName"] as const)
    .filter((logical) => ctx.has("messages", logical))
    .map(
      (logical) =>
        `\nalter table ${t("messages")} add column if not exists ${ms(logical)} text;`,
    )
    .join("");

  // An `on conflict` target with a nullable thread column.
  const appKey = (table: string, columns: readonly string[]): string =>
    appUniqueIndex(ctx, table, columns).replace(/;$/u, " nulls not distinct;");

  return {
    conversations: `create table if not exists ${t("conversations")} (
  ${cv("id")} uuid primary key default gen_random_uuid(),
  ${cv("tenant")} ${id} not null,
  ${cv("kind")} text not null check (${cv("kind")} in ('channel', 'dm', 'group_dm', 'subject', 'inbox')),
  ${cv("access")} text not null default 'members' check (${cv("access")} in ('members', 'tenant', 'subject')),
  ${cv("subjectType")} text,
  ${cv("subjectId")} text,
  ${cv("title")} text check (${cv("title")} is null or length(${cv("title")}) between 1 and 200),
  ${cv("memberKey")} text,
  ${cv("createdBy")} uuid,
  ${cv("lastMessageAt")} timestamptz,
  ${cv("archivedAt")} timestamptz,
  ${cv("createdAt")} timestamptz not null default now(),
  ${cv("updatedAt")} timestamptz not null default now(),
  check ((${cv("subjectType")} is null) = (${cv("subjectId")} is null)),
  check (${cv("access")} <> 'subject' or ${cv("subjectType")} is not null)
);
create unique index if not exists ${idx("messaging_conversations_subject_idx")} on ${t("conversations")} (${cv("tenant")}, ${cv("subjectType")}, ${cv("subjectId")}) where ${cv("kind")} = 'subject';
create index if not exists ${idx("messaging_conversations_subject_lookup_idx")} on ${t("conversations")} (${cv("subjectType")}, ${cv("subjectId")}) where ${cv("kind")} = 'subject';
create unique index if not exists ${idx("messaging_conversations_member_key_idx")} on ${t("conversations")} (${cv("tenant")}, ${cv("kind")}, ${cv("memberKey")}) where ${cv("memberKey")} is not null;
create index if not exists ${idx("messaging_conversations_list_idx")} on ${t("conversations")} (${cv("tenant")}, ${cv("lastMessageAt")} desc nulls last, ${cv("id")});
${lock("conversations")}`,
    members: `create table if not exists ${t("members")} (
  ${mb("conversation")} uuid not null references ${t("conversations")} (${cv("id")}) on delete cascade,
  ${mb("tenant")} ${id} not null,
  ${mb("user")} uuid not null,
  ${mb("role")} text not null default 'member' check (${mb("role")} in ('owner', 'member')),${column("members", "notify", (name) => `${name} text not null default 'all' check (${name} in ('all', 'mentions', 'none'))`)}
  ${mb("lastReadAt")} timestamptz,${column("members", "joinedAt", (name) => `${name} timestamptz not null default now()`)}
  primary key (${mb("conversation")}, ${mb("user")})
);${appUniqueIndex(ctx, "members", ["conversation", "user"])}
create index if not exists ${idx("messaging_members_user_idx")} on ${t("members")} (${mb("user")}, ${mb("tenant")});
${lock("members")}`,
    messages: `create table if not exists ${t("messages")} (
  ${ms("id")} uuid primary key default gen_random_uuid(),
  ${ms("tenant")} ${id} not null,
  ${ms("conversation")} uuid not null references ${t("conversations")} (${cv("id")}) on delete cascade,
  ${ms("parent")} uuid references ${t("messages")} (${ms("id")}) on delete set null,
  ${ms("thread")} uuid references ${t("messages")} (${ms("id")}) on delete cascade,
  ${ms("author")} uuid,${column("messages", "authorKind", (name) => `${name} text`)}${column("messages", "authorName", (name) => `${name} text`)}
  ${ms("kind")} text not null default 'message' check (${ms("kind")} in ('message', 'note')),
  ${ms("body")} text not null default '' check (length(${ms("body")}) <= ${String(q.maxBody)}),
  ${ms("document")} jsonb,${column("messages", "anchor", (name) => `${name} jsonb`)}
  ${ms("mentions")} uuid[] not null default '{}',
  ${ms("mentionScope")} text check (${ms("mentionScope")} in ('channel', 'here')),
  ${ms("broadcast")} boolean not null default false,
  ${ms("replyCount")} integer not null default 0,
  ${ms("lastReplyAt")} timestamptz,
  ${ms("replyUsers")} uuid[] not null default '{}',
  ${ms("pinnedAt")} timestamptz,
  ${ms("pinnedBy")} uuid,${column("messages", "resolvedAt", (name) => `${name} timestamptz`)}${column("messages", "resolvedBy", (name) => `${name} uuid`)}${column("messages", "scheduledFor", (name) => `${name} timestamptz`)}
  ${ms("sentAt")} timestamptz,
  ${ms("editedAt")} timestamptz,
  ${ms("deletedAt")} timestamptz,
  ${ms("createdAt")} timestamptz not null default now(),
  check ((${ms("thread")} is null) = (${ms("parent")} is null))
);${actorColumns}
create index if not exists ${idx("messaging_messages_conversation_idx")} on ${t("messages")} (${ms("conversation")}, ${ms("sentAt")}, ${ms("id")}) where ${ms("thread")} is null or ${ms("broadcast")};
create index if not exists ${idx("messaging_messages_conversation_all_idx")} on ${t("messages")} (${ms("conversation")});
create index if not exists ${idx("messaging_messages_thread_idx")} on ${t("messages")} (${ms("thread")}, ${ms("sentAt")}, ${ms("id")}) where ${ms("thread")} is not null;
create index if not exists ${idx("messaging_messages_parent_idx")} on ${t("messages")} (${ms("parent")}) where ${ms("parent")} is not null;
create index if not exists ${idx("messaging_messages_author_idx")} on ${t("messages")} (${ms("author")});${
      ctx.has("messages", "scheduledFor")
        ? `\ncreate index if not exists ${idx("messaging_messages_due_idx")} on ${t("messages")} (${ms("scheduledFor")}) where ${ms("sentAt")} is null;`
        : ""
    }${
      ctx.has("messages", "anchor")
        ? `\ncreate index if not exists ${idx("messaging_messages_file_anchor_idx")} on ${t("messages")} ((${ms("anchor")} ->> 'attachmentId')) where ${ms("anchor")} ->> 'kind' = 'file';`
        : ""
    }
create index if not exists ${idx("messaging_messages_pinned_idx")} on ${t("messages")} (${ms("conversation")}, ${ms("pinnedAt")} desc) where ${ms("pinnedAt")} is not null;
${lock("messages")}`,
    edits: `create table if not exists ${t("edits")} (
  ${ed("id")} uuid primary key default gen_random_uuid(),
  ${ed("tenant")} ${id} not null,
  ${ed("message")} uuid not null references ${t("messages")} (${ms("id")}) on delete cascade,
  ${ed("body")} text not null,${column("edits", "document", (name) => `${name} jsonb`)}${column("edits", "editor", (name) => `${name} uuid`)}
  ${ed("editedAt")} timestamptz not null default now()
);
create index if not exists ${idx("messaging_edits_message_idx")} on ${t("edits")} (${ed("message")}, ${ed("editedAt")});
${lock("edits")}`,
    reads: `create table if not exists ${t("reads")} (
  ${rd("tenant")} ${id} not null,
  ${rd("user")} uuid not null,
  ${rd("conversation")} uuid not null references ${t("conversations")} (${cv("id")}) on delete cascade,
  ${rd("thread")} uuid references ${t("messages")} (${ms("id")}) on delete cascade,
  ${rd("lastReadAt")} timestamptz not null default now(),
  unique nulls not distinct (${rd("user")}, ${rd("conversation")}, ${rd("thread")})
);${appKey("reads", ["user", "conversation", "thread"])}
create index if not exists ${idx("messaging_reads_conversation_idx")} on ${t("reads")} (${rd("conversation")});
create index if not exists ${idx("messaging_reads_thread_idx")} on ${t("reads")} (${rd("thread")});
${lock("reads")}`,
    recordMentions: `create table if not exists ${t("recordMentions")} (
  ${rm("tenant")} ${id} not null,
  ${rm("message")} uuid not null references ${t("messages")} (${ms("id")}) on delete cascade,
  ${rm("conversation")} uuid not null references ${t("conversations")} (${cv("id")}) on delete cascade,
  ${rm("subjectType")} text not null,
  ${rm("subjectId")} text not null,
  ${rm("createdAt")} timestamptz not null default now(),
  primary key (${rm("message")}, ${rm("subjectType")}, ${rm("subjectId")})
);${appUniqueIndex(ctx, "recordMentions", ["message", "subjectType", "subjectId"])}
create index if not exists ${idx("messaging_record_mentions_subject_idx")} on ${t("recordMentions")} (${rm("subjectType")}, ${rm("subjectId")}, ${rm("createdAt")} desc, ${rm("message")});
create index if not exists ${idx("messaging_record_mentions_conversation_idx")} on ${t("recordMentions")} (${rm("conversation")});
${lock("recordMentions")}`,
    summaries: `create table if not exists ${t("summaries")} (
  ${su("id")} uuid primary key default gen_random_uuid(),
  ${su("tenant")} ${id} not null,
  ${su("conversation")} uuid not null references ${t("conversations")} (${cv("id")}) on delete cascade,
  ${su("thread")} uuid references ${t("messages")} (${ms("id")}) on delete cascade,
  ${su("summary")} text not null check (char_length(${su("summary")}) between 1 and ${String(MAX_SUMMARY_LENGTH)}),${column("summaries", "model", (name) => `${name} text check (char_length(${name}) <= 200)`)}
  ${su("messageCount")} integer not null default 0 check (${su("messageCount")} >= 0),
  ${su("throughAt")} timestamptz not null,${column("summaries", "createdAt", (name) => `${name} timestamptz not null default now()`)}${column("summaries", "updatedAt", (name) => `${name} timestamptz not null default now()`)}
  unique nulls not distinct (${su("conversation")}, ${su("thread")})
);${appKey("summaries", ["conversation", "thread"])}
create index if not exists ${idx("messaging_thread_summaries_thread_idx")} on ${t("summaries")} (${su("thread")});
${lock("summaries")}`,
  };
}

/**
 * The tables and their indexes, without policies, functions or triggers, for an
 * upgrade step that fills them before the module file runs.
 */
export function messagingTableDdl(q: MessagingSql): string {
  if (!q.ctx.manages) {
    return "";
  }

  const ddl = tableDdl(q);

  return [
    ddl.conversations,
    ddl.members,
    ddl.messages,
    ddl.edits,
    ddl.reads,
    ddl.recordMentions,
    ddl.summaries,
  ].join("\n\n");
}

/** The tables, their policies and the thread and read triggers. */
export function messagingTables(q: MessagingSql): string {
  if (!q.ctx.manages) {
    return "";
  }

  const { ctx, t, fn } = q;
  const ddl = tableDdl(q);
  const cv = q.cols("conversations");
  const mb = q.cols("members");
  const ms = q.cols("messages");
  const ed = q.cols("edits");
  const rd = q.cols("reads");
  const rm = q.cols("recordMentions");
  const su = q.cols("summaries");

  const policy = (table: string, suffix: string): string =>
    `${ctx.tableName(table).name}_${suffix}`;

  return `
${ddl.conversations}

${ddl.members}

-- Membership for the conversation policy. It runs as its owner, because the
-- members policy reads conversations and would call it again.
create or replace function ${fn("is_conversation_member")}(conversation uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from ${t("members")} m
    where m.${mb("conversation")} = is_conversation_member.conversation and m.${mb("user")} = auth.uid()
  )
$$;
revoke execute on function ${fn("is_conversation_member")}(uuid) from public, anon;
grant execute on function ${fn("is_conversation_member")}(uuid) to authenticated, service_role;

drop policy if exists ${policy("conversations", "read")} on ${t("conversations")};
${renderPolicy(makePolicy({ table: t("conversations"), name: policy("conversations", "read"), command: "select", roles: ["authenticated"], using: conversationReadable(q, t("conversations"), { policy: true }) }), { target: t("conversations") })}

drop policy if exists ${policy("members", "read")} on ${t("members")};
${renderPolicy(
  makePolicy({
    table: t("members"),
    name: policy("members", "read"),
    command: "select",
    roles: ["authenticated"],
    using: `${mb("user")} = (select auth.uid())
  or exists (select 1 from ${t("conversations")} c where c.${cv("id")} = ${mb("conversation")})`,
  }),
  { target: t("members") },
)}

${ddl.messages}

-- A message shows to whoever reads its conversation once it is sent; a
-- scheduled one shows to its author only.
drop policy if exists ${policy("messages", "read")} on ${t("messages")};
${renderPolicy(
  makePolicy({
    table: t("messages"),
    name: policy("messages", "read"),
    command: "select",
    roles: ["authenticated"],
    using: `(${ms("sentAt")} is not null or ${ms("author")} = (select auth.uid()))
  and exists (select 1 from ${t("conversations")} c where c.${cv("id")} = ${ms("conversation")})${noteReadable(q)}`,
  }),
  { target: t("messages") },
)}

${ddl.edits}

drop policy if exists ${policy("edits", "read")} on ${t("edits")};
${renderPolicy(makePolicy({ table: t("edits"), name: policy("edits", "read"), command: "select", roles: ["authenticated"], using: `exists (select 1 from ${t("messages")} m where m.${ms("id")} = ${ed("message")})` }), { target: t("edits") })}

-- Where a user has read to, per conversation (thread null) or per thread
-- root. Members keep the conversation marker on their member row too; a
-- record's thread has no members, so its readers keep it here.
${ddl.reads}

drop policy if exists ${policy("reads", "read")} on ${t("reads")};
${renderPolicy(makePolicy({ table: t("reads"), name: policy("reads", "read"), command: "select", roles: ["authenticated"], using: `${rd("user")} = (select auth.uid())` }), { target: t("reads") })}

-- The records a sent message mentions, for a record's backlinks. A row shows
-- with its message; list_record_mentions also asks can_subject on the record.
${ddl.recordMentions}

drop policy if exists ${policy("recordMentions", "read")} on ${t("recordMentions")};
${renderPolicy(makePolicy({ table: t("recordMentions"), name: policy("recordMentions", "read"), command: "select", roles: ["authenticated"], using: `exists (select 1 from ${t("messages")} m where m.${ms("id")} = ${rm("message")})` }), { target: t("recordMentions") })}

-- A thread's or a conversation's summary, which the service role writes
-- through upsert_thread_summary. It shows to whoever reads the conversation.
${ddl.summaries}

drop policy if exists ${policy("summaries", "read")} on ${t("summaries")};
${renderPolicy(makePolicy({ table: t("summaries"), name: policy("summaries", "read"), command: "select", roles: ["authenticated"], using: `exists (select 1 from ${t("conversations")} c where c.${cv("id")} = ${su("conversation")})` }), { target: t("summaries") })}

-- Keeps the thread root's reply count, last reply and first three repliers,
-- and the conversation's last message time, as a reply is sent or deleted.
create or replace function ${fn("messaging_message_written")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.${ms("sentAt")} is null then
    return null;
  end if;
  if tg_op = 'INSERT' or old.${ms("sentAt")} is null then
    update ${t("conversations")} c set ${cv("lastMessageAt")} = greatest(coalesce(c.${cv("lastMessageAt")}, new.${ms("sentAt")}), new.${ms("sentAt")}), ${cv("updatedAt")} = now()
    where c.${cv("id")} = new.${ms("conversation")};
  end if;
  if new.${ms("thread")} is not null and (tg_op = 'INSERT' or old.${ms("sentAt")} is null or new.${ms("deletedAt")} is distinct from old.${ms("deletedAt")}) then
    -- A reply that is sent live and not deleted adds to the root's rollup in
    -- place. A delete, a restore or a reply that is not newer than the rollup's
    -- newest (a copied thread carries its counts, replies of one transaction share
    -- a time) asks the replies again (ADR 0644).
    if new.${ms("deletedAt")} is null and (tg_op = 'INSERT' or old.${ms("sentAt")} is null) then
      update ${t("messages")} r set
        ${ms("replyCount")} = r.${ms("replyCount")} + 1,
        ${ms("lastReplyAt")} = greatest(r.${ms("lastReplyAt")}, new.${ms("sentAt")}),
        ${ms("replyUsers")} = case
          when new.${ms("author")} is null or new.${ms("author")} = any (r.${ms("replyUsers")}) or cardinality(r.${ms("replyUsers")}) >= 3 then r.${ms("replyUsers")}
          else r.${ms("replyUsers")} || new.${ms("author")}
        end
      where r.${ms("id")} = new.${ms("thread")}
        and (r.${ms("lastReplyAt")} is null or r.${ms("lastReplyAt")} < new.${ms("sentAt")});
      if found then
        return null;
      end if;
    end if;
    update ${t("messages")} r set
      ${ms("replyCount")} = (select count(*) from ${t("messages")} x where x.${ms("thread")} = r.${ms("id")} and x.${ms("sentAt")} is not null and x.${ms("deletedAt")} is null),
      ${ms("lastReplyAt")} = (select max(x.${ms("sentAt")}) from ${t("messages")} x where x.${ms("thread")} = r.${ms("id")} and x.${ms("deletedAt")} is null),
      ${ms("replyUsers")} = array(
        select y.u from (
          select x.${ms("author")} as u, min(x.${ms("sentAt")}) as first
          from ${t("messages")} x
          where x.${ms("thread")} = r.${ms("id")} and x.${ms("sentAt")} is not null and x.${ms("deletedAt")} is null and x.${ms("author")} is not null
          group by x.${ms("author")}
        ) y order by y.first limit 3
      )
    where r.${ms("id")} = new.${ms("thread")};
  end if;
  return null;
end;
$$;
${triggerGrant(`${fn("messaging_message_written")}()`)}
drop trigger if exists ${ctx.trigger("messaging_message_written")} on ${t("messages")};
create trigger ${ctx.trigger("messaging_message_written")} after insert or update of ${ms("sentAt")}, ${ms("deletedAt")} on ${t("messages")}
  for each row execute function ${fn("messaging_message_written")}();
`;
}

/**
 * Realtime: a ping with ids only on \`<topic>:<conversation>\` for each sent,
 * edited or deleted message, and the policies that let a reader of the
 * conversation join that private topic and send typing broadcasts and presence
 * on it.
 */
export function messagingRealtime(q: MessagingSql): string {
  const { ctx, t, fn } = q;
  const ms = q.cols("messages");
  const cv = q.cols("conversations");
  const ready = `to_regprocedure('realtime.send(jsonb, text, text, boolean)') is not null`;
  const receive = ctx.trigger("messaging_receive");
  const broadcast = ctx.trigger("messaging_broadcast");
  const prefix = sqlString(`${q.topic}:`);
  const start = String(q.topic.length + 2);

  return `
-- Whether the caller reads conversation \`id\` (text, from a topic name).
create or replace function ${fn("conversation_topic_allowed")}(id text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when conversation_topic_allowed.id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then exists (select 1 from ${t("conversations")} c where c.${cv("id")} = conversation_topic_allowed.id::uuid)
    else false
  end
$$;
revoke execute on function ${fn("conversation_topic_allowed")}(text) from public, anon;
grant execute on function ${fn("conversation_topic_allowed")}(text) to authenticated, service_role;

create or replace function ${fn("messaging_message_broadcast")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if ${ready} and new.${ms("sentAt")} is not null then
    perform realtime.send(
      jsonb_build_object(${sqlString(q.e("conversationId"))}, new.${ms("conversation")}, ${sqlString(q.e("messageId"))}, new.${ms("id")}, 'threadId', new.${ms("thread")}),
      case when tg_op = 'INSERT' or old.${ms("sentAt")} is null then 'message' when new.${ms("deletedAt")} is not null then 'message_deleted' else 'message_updated' end,
      ${prefix} || new.${ms("conversation")}::text,
      true
    );
  end if;
  return null;
end;
$$;
${triggerGrant(`${fn("messaging_message_broadcast")}()`)}
drop trigger if exists ${ctx.trigger("messaging_message_broadcast")} on ${t("messages")};
create trigger ${ctx.trigger("messaging_message_broadcast")} after insert or update on ${t("messages")}
  for each row execute function ${fn("messaging_message_broadcast")}();

do $$
begin
  if to_regclass('realtime.messages') is not null then
        ${renderPolicy(
          makePolicy({
            table: "realtime.messages",
            name: receive,
            command: "select",
            roles: ["authenticated"],
            using: `realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like ${prefix} || '%'
        and ${fn("conversation_topic_allowed")}(substr((select realtime.topic()), ${start}))`,
          }),
          { target: "realtime.messages" },
        )}
        ${renderPolicy(
          makePolicy({
            table: "realtime.messages",
            name: broadcast,
            command: "insert",
            roles: ["authenticated"],
            check: `realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like ${prefix} || '%'
        and ${fn("conversation_topic_allowed")}(substr((select realtime.topic()), ${start}))`,
          }),
          { target: "realtime.messages" },
        )}
  end if;
end;
$$;
`;
}
