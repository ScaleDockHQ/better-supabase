-- ==== alone: schema supabase/schemas/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block messaging@2 managed
-- @bsb-hash sha256:40610b752fee815b86fd6d203535314ed460a498e199b268e7399e930782e427
-- Conversations and messages shared by channels, record discussions and the inbox: channels, direct and group messages, one conversation per record, members with read markers and notification levels, threads, mentions, edits with history, pins, resolved threads, scheduled sends, files and reactions. Members, the tenant or the record's readers read a conversation; Realtime pings carry ids only.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Messaging: conversations (channels, direct and group messages, one per
-- record, the inbox's) with members, messages with threads, mentions, edits,
-- pins and resolution, scheduled sends and read markers. Writes go through
-- the functions; Realtime pings carry ids only.

create table "better_supabase"."conversations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_conversations_kind_check check ("kind" in ('channel', 'dm', 'group_dm', 'subject', 'inbox')),
  "access" text not null default 'members' constraint bsb_conversations_access_check check ("access" in ('members', 'tenant', 'subject')),
  "subject_type" text,
  "subject_id" text,
  "title" text constraint bsb_conversations_title_check check ("title" is null or length("title") >= 1 and length("title") <= 200),
  "member_key" text,
  "created_by" uuid,
  "last_message_at" timestamptz,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_conversations_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_conversations_check1 check ("access" <> 'subject' or "subject_type" is not null)
);
create unique index messaging_conversations_subject_idx on "better_supabase"."conversations" ("tenant_id", "subject_type", "subject_id") where "kind" = 'subject';
create index messaging_conversations_subject_lookup_idx on "better_supabase"."conversations" ("subject_type", "subject_id") where "kind" = 'subject';
create unique index messaging_conversations_member_key_idx on "better_supabase"."conversations" ("tenant_id", "kind", "member_key") where "member_key" is not null;
create index messaging_conversations_list_idx on "better_supabase"."conversations" ("tenant_id", "last_message_at" desc nulls last, "id");
alter table "better_supabase"."conversations" enable row level security;
revoke all on "better_supabase"."conversations" from public, anon, authenticated;
grant select on "better_supabase"."conversations" to authenticated;
grant all on "better_supabase"."conversations" to service_role;

create table "better_supabase"."conversation_members" (
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "role" text not null default 'member' constraint bsb_conversation_members_role_check check ("role" in ('owner', 'member')),
  "notify" text not null default 'all' constraint bsb_conversation_members_notify_check check ("notify" in ('all', 'mentions', 'none')),
  "last_read_at" timestamptz,
  "joined_at" timestamptz not null default now(),
  primary key ("conversation_id", "user_id")
);
create index messaging_members_user_idx on "better_supabase"."conversation_members" ("user_id", "tenant_id");
alter table "better_supabase"."conversation_members" enable row level security;
revoke all on "better_supabase"."conversation_members" from public, anon, authenticated;
grant select on "better_supabase"."conversation_members" to authenticated;
grant all on "better_supabase"."conversation_members" to service_role;

-- Membership for the conversation policy. It runs as its owner, because the
-- members policy reads conversations and would call it again.
create or replace function "better_supabase"."is_conversation_member"(conversation uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."conversation_members" m
    where m."conversation_id" = is_conversation_member.conversation and m."user_id" = auth.uid()
  )
$$;
revoke execute on function "better_supabase"."is_conversation_member"(uuid) from public, anon;
grant execute on function "better_supabase"."is_conversation_member"(uuid) to authenticated, service_role;
create policy bsb_conversations_read on "better_supabase"."conversations"
  for select to authenticated
  using (("better_supabase"."conversations"."tenant_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "better_supabase"."conversations"."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"("better_supabase"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("better_supabase"."conversations"."subject_type", "better_supabase"."conversations"."subject_id", 'read'), false)
      else false
    end));
create policy bsb_conversation_members_read on "better_supabase"."conversation_members"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  or exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

create table "better_supabase"."messages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "parent_id" uuid references "better_supabase"."messages" ("id") on delete set null,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "author_id" uuid,
  "author_kind" text,
  "author_name" text,
  "kind" text not null default 'message' constraint bsb_messages_kind_check check ("kind" in ('message', 'note')),
  "body" text not null default '' constraint bsb_messages_body_check check (length("body") <= 40000),
  "document" jsonb,
  "anchor" jsonb,
  "mentions" uuid[] not null default '{}',
  "mention_scope" text constraint bsb_messages_mention_scope_check check ("mention_scope" in ('channel', 'here')),
  "broadcast" boolean not null default false,
  "reply_count" integer not null default 0,
  "last_reply_at" timestamptz,
  "reply_user_ids" uuid[] not null default '{}',
  "pinned_at" timestamptz,
  "pinned_by" uuid,
  "resolved_at" timestamptz,
  "resolved_by" uuid,
  "scheduled_at" timestamptz,
  "sent_at" timestamptz,
  "edited_at" timestamptz,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_messages_check check (("thread_id" is null) = ("parent_id" is null))
);
create index messaging_messages_conversation_idx on "better_supabase"."messages" ("conversation_id", "sent_at", "id") where "thread_id" is null or "broadcast";
create index messaging_messages_conversation_all_idx on "better_supabase"."messages" ("conversation_id");
create index messaging_messages_thread_idx on "better_supabase"."messages" ("thread_id", "sent_at", "id") where "thread_id" is not null;
create index messaging_messages_parent_idx on "better_supabase"."messages" ("parent_id") where "parent_id" is not null;
create index messaging_messages_author_idx on "better_supabase"."messages" ("author_id");
create index messaging_messages_due_idx on "better_supabase"."messages" ("scheduled_at") where "sent_at" is null;
create index messaging_messages_file_anchor_idx on "better_supabase"."messages" (("anchor" ->> 'attachmentId')) where "anchor" ->> 'kind' = 'file';
create index messaging_messages_pinned_idx on "better_supabase"."messages" ("conversation_id", "pinned_at" desc) where "pinned_at" is not null;
alter table "better_supabase"."messages" enable row level security;
revoke all on "better_supabase"."messages" from public, anon, authenticated;
grant select on "better_supabase"."messages" to authenticated;
grant all on "better_supabase"."messages" to service_role;

-- A message shows to whoever reads its conversation once it is sent; a
-- scheduled one shows to its author only.

create policy bsb_messages_read on "better_supabase"."messages"
  for select to authenticated
  using (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

create table "better_supabase"."message_edits" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."messages" ("id") on delete cascade,
  "body" text not null,
  "document" jsonb,
  "edited_by" uuid,
  "edited_at" timestamptz not null default now()
);
create index messaging_edits_message_idx on "better_supabase"."message_edits" ("message_id", "edited_at");
alter table "better_supabase"."message_edits" enable row level security;
revoke all on "better_supabase"."message_edits" from public, anon, authenticated;
grant select on "better_supabase"."message_edits" to authenticated;
grant all on "better_supabase"."message_edits" to service_role;
create policy bsb_message_edits_read on "better_supabase"."message_edits"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"));

-- Where a user has read to, per conversation (thread null) or per thread
-- root. Members keep the conversation marker on their member row too; a
-- record's thread has no members, so its readers keep it here.
create table "better_supabase"."thread_reads" (
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "last_read_at" timestamptz not null default now(),
  unique nulls not distinct ("user_id", "conversation_id", "thread_id")
);
create index messaging_reads_conversation_idx on "better_supabase"."thread_reads" ("conversation_id");
create index messaging_reads_thread_idx on "better_supabase"."thread_reads" ("thread_id");
alter table "better_supabase"."thread_reads" enable row level security;
revoke all on "better_supabase"."thread_reads" from public, anon, authenticated;
grant select on "better_supabase"."thread_reads" to authenticated;
grant all on "better_supabase"."thread_reads" to service_role;
create policy bsb_thread_reads_read on "better_supabase"."thread_reads"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The records a sent message mentions, for a record's backlinks. A row shows
-- with its message; list_record_mentions also asks can_subject on the record.
create table "better_supabase"."message_record_mentions" (
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."messages" ("id") on delete cascade,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "created_at" timestamptz not null default now(),
  primary key ("message_id", "subject_type", "subject_id")
);
create index messaging_record_mentions_subject_idx on "better_supabase"."message_record_mentions" ("subject_type", "subject_id", "created_at" desc, "message_id");
create index messaging_record_mentions_conversation_idx on "better_supabase"."message_record_mentions" ("conversation_id");
alter table "better_supabase"."message_record_mentions" enable row level security;
revoke all on "better_supabase"."message_record_mentions" from public, anon, authenticated;
grant select on "better_supabase"."message_record_mentions" to authenticated;
grant all on "better_supabase"."message_record_mentions" to service_role;
create policy bsb_message_record_mentions_read on "better_supabase"."message_record_mentions"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"));

-- A thread's or a conversation's summary, which the service role writes
-- through upsert_thread_summary. It shows to whoever reads the conversation.
create table "better_supabase"."thread_summaries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "summary" text not null constraint bsb_thread_summaries_summary_check check (char_length("summary") >= 1 and char_length("summary") <= 20000),
  "model" text constraint bsb_thread_summaries_model_check check (char_length("model") <= 200),
  "message_count" integer not null default 0 constraint bsb_thread_summaries_message_count_check check ("message_count" >= 0),
  "through_at" timestamptz not null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("conversation_id", "thread_id")
);
create index messaging_thread_summaries_thread_idx on "better_supabase"."thread_summaries" ("thread_id");
alter table "better_supabase"."thread_summaries" enable row level security;
revoke all on "better_supabase"."thread_summaries" from public, anon, authenticated;
grant select on "better_supabase"."thread_summaries" to authenticated;
grant all on "better_supabase"."thread_summaries" to service_role;
create policy bsb_thread_summaries_read on "better_supabase"."thread_summaries"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

-- Keeps the thread root's reply count, last reply and first three repliers,
-- and the conversation's last message time, as a reply is sent or deleted.
create or replace function "better_supabase"."messaging_message_written"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new."sent_at" is null then
    return null;
  end if;
  if tg_op = 'INSERT' or old."sent_at" is null then
    update "better_supabase"."conversations" c set "last_message_at" = greatest(coalesce(c."last_message_at", new."sent_at"), new."sent_at"), "updated_at" = now()
    where c."id" = new."conversation_id";
  end if;
  if new."thread_id" is not null and (tg_op = 'INSERT' or old."sent_at" is null or new."archived_at" is distinct from old."archived_at") then
    -- A reply that is sent live and not deleted adds to the root's rollup in
    -- place. A delete, a restore or a reply that is not newer than the rollup's
    -- newest (a copied thread carries its counts, replies of one transaction share
    -- a time) asks the replies again (ADR 0644).
    if new."archived_at" is null and (tg_op = 'INSERT' or old."sent_at" is null) then
      update "better_supabase"."messages" r set
        "reply_count" = r."reply_count" + 1,
        "last_reply_at" = greatest(r."last_reply_at", new."sent_at"),
        "reply_user_ids" = case
          when new."author_id" is null or new."author_id" = any (r."reply_user_ids") or cardinality(r."reply_user_ids") >= 3 then r."reply_user_ids"
          else r."reply_user_ids" || new."author_id"
        end
      where r."id" = new."thread_id"
        and (r."last_reply_at" is null or r."last_reply_at" < new."sent_at");
      if found then
        return null;
      end if;
    end if;
    update "better_supabase"."messages" r set
      "reply_count" = (select count(*) from "better_supabase"."messages" x where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null),
      "last_reply_at" = (select max(x."sent_at") from "better_supabase"."messages" x where x."thread_id" = r."id" and x."archived_at" is null),
      "reply_user_ids" = array(
        select y.u from (
          select x."author_id" as u, min(x."sent_at") as first
          from "better_supabase"."messages" x
          where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null and x."author_id" is not null
          group by x."author_id"
        ) y order by y.first limit 3
      )
    where r."id" = new."thread_id";
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_written"() from public, anon, authenticated;
create trigger "bsb_messaging_message_written" after insert or update of "sent_at", "archived_at" on "better_supabase"."messages"
  for each row execute function "better_supabase"."messaging_message_written"();




-- The messages of ids the caller may read, as their owner: each distinct
-- conversation of ids is checked once, so a read never weighs every
-- conversation the caller can see. A sent message shows to the
-- conversation's readers, an unsent one to its author.
create or replace function "better_supabase"."messaging_message_rows"(ids uuid[])
returns setof "better_supabase"."messages"
language sql
stable
security definer
set search_path = ''
as $$
  select m.* from "better_supabase"."messages" m
  where m."id" = any (messaging_message_rows.ids)
    and m."conversation_id" = any (array(
      select c."id" from "better_supabase"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from "better_supabase"."messages" v where v."id" = any (messaging_message_rows.ids)))
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end))
    ))
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or ((m."sent_at" is not null or m."author_id" = (select auth.uid()))))
$$;
revoke execute on function "better_supabase"."messaging_message_rows"(uuid[]) from public, anon;
grant execute on function "better_supabase"."messaging_message_rows"(uuid[]) to authenticated, service_role;

-- The messages of ids the caller may read, oldest first, each with its
-- author, files and reactions when those modules are installed. The rows
-- come from messaging_message_rows, and the conversations they belong to
-- are read once more under the caller's policies.
create or replace function "better_supabase"."messaging_messages_json"(ids uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with checked as materialized (
    select m.* from "better_supabase"."messaging_message_rows"(messaging_messages_json.ids) m
  ),
  page_rows as (
    select k.* from checked k
    where k."conversation_id" = any (array(
      select c."id" from "better_supabase"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from checked v))
    ))
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x
$$;
revoke execute on function "better_supabase"."messaging_messages_json"(uuid[]) from public, anon;
grant execute on function "better_supabase"."messaging_messages_json"(uuid[]) to authenticated, service_role;

-- messaging_messages_json without any access check, for a security definer
-- function that has already checked the caller reads every conversation of
-- ids. Never grant it to anon or authenticated: it returns any message,
-- sent or not, with its files and reactions.
create or replace function "better_supabase"."messaging_messages_json_unchecked"(ids uuid[])
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with page_rows as (
    select m.* from "better_supabase"."messages" m where m."id" = any (messaging_messages_json_unchecked.ids)
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x
$$;
revoke execute on function "better_supabase"."messaging_messages_json_unchecked"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."messaging_messages_json_unchecked"(uuid[]) to service_role;

-- Runs once a message is sent (now or when its schedule comes due): the
-- event, the notifications and the after hook.
create or replace function "better_supabase"."messaging_message_sent"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
  v_conv "better_supabase"."conversations";
begin
  select * into v_msg from "better_supabase"."messages" m where m."id" = messaging_message_sent.message;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = v_msg."conversation_id";
  perform "better_supabase"."index_record_mentions"(v_msg."id");
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_send"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_sent"(uuid) from public, anon, authenticated;

-- Whether the caller may act on a conversation: read it, send to it (the send
-- key, and membership unless anyone in the tenant may post), or moderate it.
create or replace function "better_supabase"."can_conversation"(conversation uuid, action text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
begin
  select * into v_conv from "better_supabase"."conversations" c
  where c."id" = can_conversation.conversation
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end));
  if not found then
    return false;
  end if;
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    return true;
  end if;
  case can_conversation.action
    when 'read' then
      return true;
    when 'send' then
      return v_conv."archived_at" is null
        and ((coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.send'), false)
        and (v_conv."access" <> 'members' or "better_supabase"."is_conversation_member"(v_conv."id"))));
    when 'moderate' then
      return coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.moderate'), false);
    else
      return false;
  end case;
end;
$$;
revoke execute on function "better_supabase"."can_conversation"(uuid, text) from public, anon;
grant execute on function "better_supabase"."can_conversation"(uuid, text) to authenticated, service_role;

-- Opens a conversation. kind channel: attrs.title, attrs.access ('members'
-- for a private one, 'tenant' for one anyone in the tenant reads). kind dm or
-- group_dm: the caller and members, one conversation per member set. kind
-- subject: attrs.subjectType and attrs.subjectId, one conversation per
-- record, read by whoever reads the record. Returns the conversation.
create or replace function "better_supabase"."open_conversation"(tenant uuid, kind text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_users uuid[];
  v_key text;
  v_id uuid;
  v_access text;
  v_conv "better_supabase"."conversations";
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_conversation.tenant, 'messages.send'), false)) then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  v_users := array(
    select distinct x from unnest(coalesce(open_conversation.members, '{}') || case when auth.uid() is null then '{}'::uuid[] else array[auth.uid()] end) x
    where x is not null order by 1
  );
  if exists (
    select 1 from unnest(v_users) x
    where not coalesce(better_supabase.can_user(x, 'tenant', open_conversation.tenant, 'messages.read'), false)
  ) then
    raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
  end if;
  case open_conversation.kind
    when 'dm', 'group_dm' then
      if open_conversation.kind = 'dm' and cardinality(v_users) not in (1, 2) then
        raise exception 'a direct message has one or two people' using errcode = '22023', hint = 'MESSAGING_DM_MEMBERS';
      end if;
      if open_conversation.kind = 'group_dm' and cardinality(v_users) not between 3 and 9 then
        raise exception 'a group message has three to nine people' using errcode = '22023', hint = 'MESSAGING_GROUP_MEMBERS';
      end if;
      v_key := array_to_string(v_users, ',');
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = open_conversation.kind and c."member_key" = v_key;
      v_access := 'members';
    when 'subject' then
      if nullif(open_conversation.attrs ->> 'subjectType', '') is null or nullif(open_conversation.attrs ->> 'subjectId', '') is null then
        raise exception 'a record conversation needs attrs.subjectType and attrs.subjectId' using errcode = '22023', hint = 'MESSAGING_SUBJECT_REQUIRED';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(open_conversation.attrs ->> 'subjectType', open_conversation.attrs ->> 'subjectId', 'read'), false)) then
        raise exception 'no such record you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      -- A record with a tenant column takes conversations in its own tenant only.
      if coalesce(null::text <> open_conversation.tenant::text, false) then
        raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = 'subject'
        and c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId';
      v_access := 'subject';
      v_users := '{}';
    when 'channel' then
      v_access := coalesce(open_conversation.attrs ->> 'access', 'members');
      if v_access not in ('members', 'tenant') then
        raise exception 'a channel''s access is members or tenant' using errcode = '22023', hint = 'MESSAGING_ACCESS_INVALID';
      end if;
    when 'inbox' then
      if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
        raise exception 'the inbox opens its own conversations' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
      end if;
      v_access := 'members';
    else
      raise exception 'kind is channel, dm, group_dm, subject or inbox' using errcode = '22023', hint = 'MESSAGING_KIND_INVALID';
  end case;
  if v_id is null then
    begin
      insert into "better_supabase"."conversations" ("tenant_id", "kind", "access", "subject_type", "subject_id", "title", "member_key", "created_by")
      values (open_conversation.tenant, open_conversation.kind, v_access,
        nullif(open_conversation.attrs ->> 'subjectType', ''), nullif(open_conversation.attrs ->> 'subjectId', ''),
        nullif(trim(open_conversation.attrs ->> 'title'), ''), v_key, auth.uid())
      returning "id" into v_id;
      v_created := true;
    exception when unique_violation then
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = open_conversation.kind
        and (c."member_key" = v_key or (c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId'));
    when check_violation then
      raise exception 'a conversation field has an invalid value' using errcode = '22023', hint = 'MESSAGING_CONVERSATION_INVALID';
    end;
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = v_id;
  if v_created then
    insert into "better_supabase"."conversation_members" ("conversation_id", "tenant_id", "user_id", "role")
    select v_id, open_conversation.tenant, x, case when x = auth.uid() then 'owner' else 'member' end from unnest(v_users) x
    on conflict do nothing;
    null;
  end if;
  return to_jsonb(v_conv);
end;
$$;
revoke execute on function "better_supabase"."open_conversation"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."open_conversation"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Adds members. A member adds others to a members-only conversation, anyone
-- who reads a tenant one joins it (users is the caller), and a moderator adds
-- anyone. Direct messages keep their members. Returns how many joined.
create or replace function "better_supabase"."create_conversation_members"(conversation uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_user uuid;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = create_conversation_members.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm', 'subject') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or ("better_supabase"."can_conversation"(v_conv."id", 'send') and (v_conv."access" = 'members' or coalesce(create_conversation_members.users <@ array[auth.uid()], false)))
    or (v_conv."access" = 'tenant' and v_conv."archived_at" is null and coalesce(create_conversation_members.users <@ array[auth.uid()], false))) then
    raise exception 'not allowed to add members here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_user in select distinct x from unnest(create_conversation_members.users) x where x is not null loop
    if not coalesce(better_supabase.can_user(v_user, 'tenant', v_conv."tenant_id", 'messages.read'), false) then
      raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
    end if;
    insert into "better_supabase"."conversation_members" ("conversation_id", "tenant_id", "user_id")
    values (v_conv."id", v_conv."tenant_id", v_user)
    on conflict do nothing;
    if found then
      v_added := v_added + 1;
      null;
    end if;
  end loop;
  return v_added;
end;
$$;
revoke execute on function "better_supabase"."create_conversation_members"(uuid, uuid[]) from public, anon;
grant execute on function "better_supabase"."create_conversation_members"(uuid, uuid[]) to authenticated, service_role;

-- Removes a member: the member leaves, or a moderator or the conversation's
-- owner removes them.
create or replace function "better_supabase"."delete_conversation_member"(conversation uuid, member uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = delete_conversation_member.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or coalesce(delete_conversation_member.member = auth.uid(), false)
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to remove this member' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  delete from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = delete_conversation_member.member;
  if not found then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_conversation_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."delete_conversation_member"(uuid, uuid) to authenticated, service_role;

-- Archives a conversation (read-only from then on) or restores it: its owner
-- or a moderator.
create or replace function "better_supabase"."archive_conversation"(conversation uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_was timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = archive_conversation.conversation;
  v_was := v_conv."archived_at";
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or coalesce(v_conv."created_by" = auth.uid(), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to archive this conversation' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "better_supabase"."conversations" c
  set "archived_at" = case when archive_conversation.archived then coalesce(c."archived_at", now()) end, "updated_at" = now()
  where c."id" = v_conv."id"
  returning * into v_conv;
  if archive_conversation.archived then
    null;
  elsif v_was is not null then
    null;
  end if;
  return archive_conversation.archived;
end;
$$;
revoke execute on function "better_supabase"."archive_conversation"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_conversation"(uuid, boolean) to authenticated, service_role;

-- The caller's conversations, latest message first: those they are a member
-- of, with kinds when given. Each has unread, the caller's unread top-level
-- messages, and mentions, how many of those mention them.
create or replace function "better_supabase"."list_conversations"(tenant uuid, kinds text[] default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(
    to_jsonb(c) || jsonb_build_object(
      'unread', u.unread,
      'mentions', u.mentions,
      'lastReadAt', k."last_read_at",
      'notify', k."notify"
    ) order by c."last_message_at" desc nulls last, c."id"), '[]'::jsonb)
  from (
    select c.* from "better_supabase"."conversations" c
    join "better_supabase"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
    where c."tenant_id" = list_conversations.tenant
      and (list_conversations.kinds is null or c."kind" = any (list_conversations.kinds))
    order by c."last_message_at" desc nulls last, c."id"
    limit least(greatest(coalesce(list_conversations.max_rows, 100), 1), 500)
  ) c
  join "better_supabase"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "better_supabase"."messages" m
    where m."conversation_id" = c."id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
$$;
revoke execute on function "better_supabase"."list_conversations"(uuid, text[], integer) from public, anon;
grant execute on function "better_supabase"."list_conversations"(uuid, text[], integer) to authenticated, service_role;

-- The caller's conversations as a keyset page (ADR 1077), latest message
-- first. filters is { kind (a value or a list; every kind but inbox when
-- left out), search (title), sort (lastMessageAt, createdAt, title),
-- direction, facet (kind), count, limit, after, paged, total,
-- totalCap }. Each row carries unread and mentions as list_conversations does.
create or replace function "better_supabase"."page_conversations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_conversations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'MESSAGING_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'createdAt', 'title') then
    raise exception 'sort is one of lastMessageAt, createdAt, title' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(coalesce(x."title", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."title", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."title", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."title", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."title", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."title", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_conversations"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_conversations"(uuid, jsonb) to authenticated, service_role;

-- One conversation the caller is a member of, as list_conversations returns it, or null.
create or replace function "better_supabase"."get_conversation_summary"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(c) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
    )
  from "better_supabase"."conversations" c
  where c."id" = get_conversation_summary.conversation
    and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
$$;
revoke execute on function "better_supabase"."get_conversation_summary"(uuid) from public, anon;
grant execute on function "better_supabase"."get_conversation_summary"(uuid) to authenticated, service_role;

-- Unread top-level messages and mentions per member conversation of the
-- caller in a tenant: { conversationId: { unread, mentions } }, for badges.
create or replace function "better_supabase"."unread_counts"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(k."conversation_id"::text, jsonb_build_object('unread', u.unread, 'mentions', u.mentions)), '{}'::jsonb)
  from "better_supabase"."conversation_members" k
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "better_supabase"."messages" m
    where m."conversation_id" = k."conversation_id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
  where k."user_id" = auth.uid()
    and k."tenant_id" = unread_counts.tenant
    and u.unread > 0
$$;
revoke execute on function "better_supabase"."unread_counts"(uuid) from public, anon;
grant execute on function "better_supabase"."unread_counts"(uuid) to authenticated, service_role;

-- Marks a conversation (thread null) or a thread read up to read_at, default
-- now. A member's conversation marker lives on their member row; everyone
-- else's, and every thread marker, in thread_reads. Markers only move forward.
create or replace function "better_supabase"."mark_read"(conversation uuid, thread uuid default null, read_at timestamptz default null)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_at timestamptz := least(coalesce(mark_read.read_at, now()), now());
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'sign in to mark messages read' using errcode = '42501', hint = 'MESSAGING_SIGNED_OUT';
  end if;
  select c."tenant_id" into v_tenant from "better_supabase"."conversations" c where c."id" = mark_read.conversation;
  if v_tenant is null or not "better_supabase"."can_conversation"(mark_read.conversation, 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if mark_read.thread is null then
    update "better_supabase"."conversation_members" k set "last_read_at" = greatest(coalesce(k."last_read_at", v_at), v_at)
    where k."conversation_id" = mark_read.conversation and k."user_id" = auth.uid();
    if found then
      return v_at;
    end if;
  elsif not exists (select 1 from "better_supabase"."messages" m where m."id" = mark_read.thread and m."conversation_id" = mark_read.conversation and m."thread_id" is null) then
    raise exception 'no such thread in this conversation' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  insert into "better_supabase"."thread_reads" ("tenant_id", "user_id", "conversation_id", "thread_id", "last_read_at")
  values (v_tenant, auth.uid(), mark_read.conversation, mark_read.thread, v_at)
  on conflict ("user_id", "conversation_id", "thread_id")
  do update set "last_read_at" = greatest("better_supabase"."thread_reads"."last_read_at", excluded."last_read_at");
  return v_at;
end;
$$;
revoke execute on function "better_supabase"."mark_read"(uuid, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."mark_read"(uuid, uuid, timestamptz) to authenticated, service_role;

-- Where user (default the caller) has read a conversation to: the member
-- marker, else the thread_reads one. For counters such as record_summary.
create or replace function "better_supabase"."conversation_read_at"(conversation uuid, member uuid default null)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = conversation_read_at.conversation and k."user_id" = coalesce(conversation_read_at.member, auth.uid())),
    (select r."last_read_at" from "better_supabase"."thread_reads" r where r."conversation_id" = conversation_read_at.conversation and r."user_id" = coalesce(conversation_read_at.member, auth.uid()) and r."thread_id" is null)
  )
$$;
revoke execute on function "better_supabase"."conversation_read_at"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."conversation_read_at"(uuid, uuid) to authenticated, service_role;

-- Sets how a member hears of a conversation: all, mentions or none.
create or replace function "better_supabase"."set_conversation_notify"(conversation uuid, level text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if set_conversation_notify.level not in ('all', 'mentions', 'none') then
    raise exception 'level is all, mentions or none' using errcode = '22023', hint = 'MESSAGING_NOTIFY_INVALID';
  end if;
  update "better_supabase"."conversation_members" k set "notify" = set_conversation_notify.level
  where k."conversation_id" = set_conversation_notify.conversation and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."set_conversation_notify"(uuid, text) from public, anon;
grant execute on function "better_supabase"."set_conversation_notify"(uuid, text) to authenticated, service_role;

-- Broadcasts that the caller is typing (or stopped) on the conversation's
-- private topic, for clients that don't send the broadcast themselves. The
-- service names who types in actor (a bot's name), default 'bot'.

create or replace function "better_supabase"."set_typing"(conversation uuid, typing boolean default true, actor text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_who text;
begin
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_who := coalesce(set_typing.actor, 'bot');
  elsif auth.uid() is null or not "better_supabase"."can_conversation"(set_typing.conversation, 'send') then
    return false;
  else
    v_who := auth.uid()::text;
  end if;
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is null then
    return false;
  end if;
  perform realtime.send(
    jsonb_build_object('conversationId', set_typing.conversation, 'userId', v_who, 'typing', coalesce(set_typing.typing, true)),
    'typing',
    'messages:' || set_typing.conversation::text,
    true
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."set_typing"(uuid, boolean, text) from public, anon;
grant execute on function "better_supabase"."set_typing"(uuid, boolean, text) to authenticated, service_role;


-- The mentions in a body: @[Name](user:<id>) or @[Name](<id>) users,
-- @[Name](subject:<type>/<id>) records, and @channel or @here.
create or replace function "better_supabase"."parse_mentions"(body text)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object(
    'users', coalesce((
      select jsonb_agg(distinct lower(m[1]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\((?:user:)?([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\)', 'gi') m
    ), '[]'::jsonb),
    'subjects', coalesce((
      select jsonb_agg(distinct jsonb_build_object('type', m[1], 'id', m[2]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\(subject:([a-z][a-z0-9_-]{0,62})/([^)\s]{1,200})\)', 'g') m
    ), '[]'::jsonb),
    'scope', case
      when parse_mentions.body ~ '(^|[^\w@])@channel\M' then 'channel'
      when parse_mentions.body ~ '(^|[^\w@])@here\M' then 'here'
    end
  )
$$;
revoke execute on function "better_supabase"."parse_mentions"(text) from public, anon;
grant execute on function "better_supabase"."parse_mentions"(text) to authenticated, service_role;

-- Whether a file anchor has a valid shape: an attachmentId, and optionally a
-- page from 1, a region as fractions of the page or frame (x, y, width,
-- height, inside 0 to 1), and a time span in seconds (start from 0, end
-- after start).
create or replace function "better_supabase"."messaging_file_anchor_valid"(anchor jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    jsonb_typeof(anchor) = 'object'
    and anchor ->> 'kind' = 'file'
    and coalesce(anchor ->> 'attachmentId', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    and (anchor -> 'page' is null
      or (jsonb_typeof(anchor -> 'page') = 'number' and (anchor ->> 'page')::numeric >= 1
        and (anchor ->> 'page')::numeric = trunc((anchor ->> 'page')::numeric)))
    and (anchor -> 'region' is null
      or (jsonb_typeof(anchor -> 'region') = 'object'
        and jsonb_typeof(anchor -> 'region' -> 'x') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'y') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'width') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'height') = 'number'
        and (anchor -> 'region' ->> 'x')::numeric >= 0
        and (anchor -> 'region' ->> 'y')::numeric >= 0
        and (anchor -> 'region' ->> 'width')::numeric > 0
        and (anchor -> 'region' ->> 'height')::numeric > 0
        and (anchor -> 'region' ->> 'x')::numeric + (anchor -> 'region' ->> 'width')::numeric <= 1
        and (anchor -> 'region' ->> 'y')::numeric + (anchor -> 'region' ->> 'height')::numeric <= 1))
    and (anchor -> 'start' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and (anchor ->> 'start')::numeric >= 0))
    and (anchor -> 'end' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and jsonb_typeof(anchor -> 'end') = 'number'
        and (anchor ->> 'end')::numeric > (anchor ->> 'start')::numeric)),
    false)
$$;
revoke execute on function "better_supabase"."messaging_file_anchor_valid"(jsonb) from public, anon;
grant execute on function "better_supabase"."messaging_file_anchor_valid"(jsonb) to authenticated, service_role;

-- Stores the records a sent message mentions, at most 20 of registered
-- subject types, in place of the ones stored before. A deleted or unsent
-- message keeps none.
create or replace function "better_supabase"."index_record_mentions"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "better_supabase"."message_record_mentions" x where x."message_id" = index_record_mentions.message;
  insert into "better_supabase"."message_record_mentions" ("tenant_id", "message_id", "conversation_id", "subject_type", "subject_id", "created_at")
  select m."tenant_id", m."id", m."conversation_id", r.subject_type, r.subject_id, m."sent_at"
  from "better_supabase"."messages" m
  cross join lateral (
    select s ->> 'type' as subject_type, s ->> 'id' as subject_id
    from jsonb_array_elements("better_supabase"."parse_mentions"(m."body") -> 'subjects') s
    where s ->> 'type' = any ("better_supabase"."subject_types"())
    limit 20
  ) r
  where m."id" = index_record_mentions.message
    and m."sent_at" is not null and m."archived_at" is null
  on conflict do nothing;
end;
$$;
revoke execute on function "better_supabase"."index_record_mentions"(uuid) from public, anon, authenticated;

-- The sent messages that mention a record, newest first: before
-- (before, before_id) when given. Each item has the message and its
-- conversation's id, kind, title and record. Runs as the caller, so it lists
-- the messages they read, and nothing when they can't read the record.
create or replace function "better_supabase"."list_record_mentions"(subject_type text, subject_id text, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select case when not coalesce("better_supabase"."can_subject"(list_record_mentions.subject_type, list_record_mentions.subject_id, 'read'), false)
    then '[]'::jsonb
    else coalesce((
      with p as materialized (
        select x."message_id" as message, x."conversation_id" as conversation, x."created_at" as created_at
        from "better_supabase"."message_record_mentions" x
        where x."subject_type" = list_record_mentions.subject_type and x."subject_id" = list_record_mentions.subject_id
          and (list_record_mentions.before is null
            or (x."created_at", x."message_id") < (list_record_mentions.before, coalesce(list_record_mentions.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
        order by x."created_at" desc, x."message_id" desc
        limit least(greatest(coalesce(list_record_mentions.max_rows, 20), 1), 100)
      ),
      j as materialized (
        select e.row from jsonb_array_elements("better_supabase"."messaging_messages_json"(array(select p.message from p))) e(row)
      )
      select jsonb_agg(jsonb_build_object(
        'message', j.row,
        'conversation', jsonb_build_object('id', c."id", 'kind', c."kind", 'title', c."title", 'subject_type', c."subject_type", 'subject_id', c."subject_id")
      ) order by p.created_at desc, p.message desc)
      from p
      join "better_supabase"."conversations" c on c."id" = p.conversation
      left join j on (j.row ->> 'id')::uuid = p.message
    ), '[]'::jsonb)
  end
$$;
revoke execute on function "better_supabase"."list_record_mentions"(text, text, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_record_mentions"(text, text, timestamptz, uuid, integer) to authenticated, service_role;

-- Sends a message. attrs: parentId (a reply), document (rich text next to
-- body as plain text), anchor (where on the record a top-level message
-- points, such as a text range), mentions (user ids, merged with the body's
-- markup), broadcast (a reply also shown in the conversation), scheduledFor (sends
-- later) and fields (the extra columns). attachments: ids of files the caller
-- uploaded to the conversation. Returns the message.
create or replace function "better_supabase"."send_message"(conversation uuid, body text, attrs jsonb default '{}', attachments uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_id uuid;
  v_parent uuid := nullif(send_message.attrs ->> 'parentId', '')::uuid;
  v_root uuid;
  v_parsed jsonb := "better_supabase"."parse_mentions"(send_message.body);
  v_mentions uuid[];
  v_scheduled timestamptz := nullif(send_message.attrs ->> 'scheduledFor', '')::timestamptz;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = send_message.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."access" = 'tenant' and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and v_conv."archived_at" is null
    and coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.send'), false) then
    perform "better_supabase"."create_conversation_members"(v_conv."id", array[auth.uid()]);
  end if;
  if not "better_supabase"."can_conversation"(v_conv."id", 'send') then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if nullif(trim(coalesce(send_message.body, '')), '') is null and cardinality(coalesce(send_message.attachments, '{}')) = 0 then
    raise exception 'a message needs a body or a file' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  if v_parent is not null then
    select m."thread_id" into v_root from "better_supabase"."messages" m
    where m."id" = v_parent and m."conversation_id" = v_conv."id"
      and m."sent_at" is not null and m."archived_at" is null;
    if not found then
      raise exception 'reply to a sent message in the same conversation' using errcode = '22023', hint = 'MESSAGING_PARENT_INVALID';
    end if;
    -- One level of threads: a reply to a reply joins the root's thread.
    v_parent := coalesce(v_root, v_parent);
  end if;
  if v_parent is null and send_message.attrs -> 'anchor' ->> 'kind' = 'file' then
    if not "better_supabase"."messaging_file_anchor_valid"(send_message.attrs -> 'anchor') then
      raise exception 'a file anchor needs an attachmentId, a page from 1, a region inside 0 to 1 and a time span from 0' using errcode = '22023', hint = 'MESSAGING_ANCHOR_INVALID';
    end if;
    raise exception 'install the attachments block to anchor a message to a file' using errcode = '22023', hint = 'MESSAGING_ATTACHMENTS_UNAVAILABLE';
  end if;
  if v_scheduled is not null and v_scheduled <= now() then
    v_scheduled := null;
  end if;
  v_mentions := array(
    select distinct x from (
      select (jsonb_array_elements_text(coalesce(send_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
      union
      select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
    ) s
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_send"(uuid, text, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::jsonb)', v_hook::oid::regproc)
        using send_message.conversation, send_message.body, send_message.attrs;
    end if;
  end;
  begin
    insert into "better_supabase"."messages" ("tenant_id", "conversation_id", "parent_id", "thread_id", "author_id", "author_kind", "author_name", "body", "document", "anchor",
      "mentions", "mention_scope", "broadcast", "scheduled_at", "sent_at")
    values (v_conv."tenant_id", v_conv."id", v_parent, case when v_parent is null then null else coalesce(v_root, v_parent) end,
      auth.uid(), case
      when send_message.attrs -> 'actor' ->> 'kind' ~ '^[a-z][a-z_-]{0,31}$' then send_message.attrs -> 'actor' ->> 'kind'
      when auth.jwt() -> 'act' ->> 'kind' = 'agent' then 'agent'
      when auth.role() = 'service_role' then 'service'
      when auth.uid() is null then 'system'
      else 'user' end, left(coalesce(nullif(send_message.attrs -> 'actor' ->> 'name', ''), auth.jwt() -> 'act' ->> 'name'), 120), coalesce(send_message.body, ''), send_message.attrs -> 'document',
      case when v_parent is null then send_message.attrs -> 'anchor' end, v_mentions,
      case when v_conv."access" = 'subject' then null else v_parsed ->> 'scope' end,
      v_parent is not null and coalesce((send_message.attrs ->> 'broadcast')::boolean, false),
      v_scheduled, case when v_scheduled is null then now() end)
    returning "id" into v_id;
  exception when check_violation or invalid_text_representation or datetime_field_overflow then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if cardinality(coalesce(send_message.attachments, '{}')) > 0 then
    raise exception 'install the attachments block to send files' using errcode = '22023', hint = 'MESSAGING_ATTACHMENTS_UNAVAILABLE';
  end if;
  if v_scheduled is null then
    perform "better_supabase"."messaging_message_sent"(v_id);
  else
    null;
  end if;
  return "better_supabase"."messaging_messages_json"(array[v_id]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."send_message"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."send_message"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Sends the scheduled messages that are due, oldest first, at most max_rows.
-- The jobs queue (options.scheduleQueue) or a cron calls it as the service
-- role. Returns how many it sent.
create or replace function "better_supabase"."publish_due_messages"(max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_sent integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'publish_due_messages runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_id in
    select m."id" from "better_supabase"."messages" m
    where m."sent_at" is null and m."archived_at" is null and m."scheduled_at" <= now()
    order by m."scheduled_at", m."id"
    limit least(greatest(coalesce(publish_due_messages.max_rows, 100), 1), 1000)
    for update skip locked
  loop
    update "better_supabase"."messages" m set "sent_at" = now() where m."id" = v_id;
    perform "better_supabase"."messaging_message_sent"(v_id);
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
end;
$$;
revoke execute on function "better_supabase"."publish_due_messages"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."publish_due_messages"(integer) to service_role;

-- Edits the caller's own message; the old body goes to
-- message_edits. attrs: document (null removes it), mentions, fields.
create or replace function "better_supabase"."edit_message"(message uuid, body text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
  v_parsed jsonb := "better_supabase"."parse_mentions"(edit_message.body);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = edit_message.message and m."author_id" = auth.uid() and m."archived_at" is null
    and "better_supabase"."can_conversation"(m."conversation_id", 'read');
  if not found then
    raise exception 'no message of yours has this id' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_msg."sent_at" is not null and not (true) then
    raise exception 'this message can no longer be edited' using errcode = '55000', hint = 'MESSAGING_EDIT_CLOSED';
  end if;
  if nullif(trim(coalesce(edit_message.body, '')), '') is null then
    raise exception 'a message needs a body' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_edit"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using edit_message.message, edit_message.body;
    end if;
  end;
  insert into "better_supabase"."message_edits" ("tenant_id", "message_id", "body", "document", "edited_by")
  values (v_msg."tenant_id", v_msg."id", v_msg."body", v_msg."document", auth.uid());
  begin
    update "better_supabase"."messages" m set
      "body" = edit_message.body,
      "document" = case when edit_message.attrs ? 'document' then edit_message.attrs -> 'document' else m."document" end,
      "mentions" = array(
        select distinct x from (
          select (jsonb_array_elements_text(coalesce(edit_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
          union
          select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
        ) s
      ),
      "edited_at" = now()
    where m."id" = v_msg."id"
    returning * into v_msg;
  exception when check_violation or invalid_text_representation then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if v_msg."sent_at" is not null then
    perform "better_supabase"."index_record_mentions"(v_msg."id");
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_edit"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."edit_message"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."edit_message"(uuid, text, jsonb) to authenticated, service_role;

-- Deletes a message: its author or a moderator. It stays as a placeholder
-- (empty body, archived_at) so its thread keeps its place, and its files go.
create or replace function "better_supabase"."delete_message"(message uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = delete_message.message and m."archived_at" is null
    and "better_supabase"."can_conversation"(m."conversation_id", 'read');
  if not found then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_msg."author_id" = auth.uid(), false) or "better_supabase"."can_conversation"(v_msg."conversation_id", 'moderate')) then
    raise exception 'not allowed to delete this message' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "better_supabase"."messages" m set "body" = '', "document" = null, "mentions" = '{}', "mention_scope" = null,
    "pinned_at" = null, "pinned_by" = null, "archived_at" = now()
  where m."id" = v_msg."id"
  returning * into v_msg;
  delete from "better_supabase"."message_edits" x where x."message_id" = v_msg."id";
  delete from "better_supabase"."message_record_mentions" x where x."message_id" = v_msg."id";
  if v_msg."sent_at" is not null then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_message"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_message"(uuid) to authenticated, service_role;

-- Pins or unpins a message: anyone who may send to the conversation.
create or replace function "better_supabase"."pin_message"(message uuid, pinned boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = pin_message.message and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "better_supabase"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such message you can pin' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "better_supabase"."messages" m
  set "pinned_at" = case when pin_message.pinned then coalesce(m."pinned_at", now()) end,
    "pinned_by" = case when pin_message.pinned then coalesce(m."pinned_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  null;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."pin_message"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."pin_message"(uuid, boolean) to authenticated, service_role;

-- Resolves a thread (its root message) or opens it again: the root's author,
-- or anyone who may send to the conversation.
create or replace function "better_supabase"."resolve_message"(message uuid, resolved boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = resolve_message.message and m."thread_id" is null and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "better_supabase"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such thread you can resolve' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "better_supabase"."messages" m
  set "resolved_at" = case when resolve_message.resolved then coalesce(m."resolved_at", now()) end,
    "resolved_by" = case when resolve_message.resolved then coalesce(m."resolved_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  null;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."resolve_message"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."resolve_message"(uuid, boolean) to authenticated, service_role;

-- A page of a conversation's top-level messages (and replies sent to it too),
-- oldest first: the newest max_rows before (before, before_id), or with
-- after, the oldest after (after, after_id). Scheduled messages show to their
-- author only, after the sent ones.
create or replace function "better_supabase"."list_messages"(conversation uuid, after timestamptz default null, after_id uuid default null, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select p."id" from (
      select m."id" from "better_supabase"."messages" m
      where m."conversation_id" = list_messages.conversation
        and (m."thread_id" is null or m."broadcast")
        and m."sent_at" is not null
        and (list_messages.after is null
          or (m."sent_at", m."id") > (list_messages.after, coalesce(list_messages.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
        and (list_messages.before is null
          or (m."sent_at", m."id") < (list_messages.before, coalesce(list_messages.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
      order by
        case when list_messages.after is null then m."sent_at" end desc,
        case when list_messages.after is null then m."id" end desc,
        m."sent_at", m."id"
      limit least(greatest(coalesce(list_messages.max_rows, 50), 1), 200)
    ) p
    union all
    select m."id" from "better_supabase"."messages" m
    where m."conversation_id" = list_messages.conversation
      and m."sent_at" is null and m."archived_at" is null
      and m."author_id" = auth.uid()
      and list_messages.after is null and list_messages.before is null
  ))
$$;
revoke execute on function "better_supabase"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- A thread's replies, oldest first, after (after, after_id) when given.
create or replace function "better_supabase"."list_replies"(message uuid, after timestamptz default null, after_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."thread_id" = list_replies.message
      and (m."sent_at" is not null or m."author_id" = auth.uid())
      and (list_replies.after is null
        or (m."sent_at", m."id") > (list_replies.after, coalesce(list_replies.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by m."sent_at" nulls last, m."id"
    limit least(greatest(coalesce(list_replies.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "better_supabase"."list_replies"(uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_replies"(uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The top-level messages anchored to a file, oldest first: the comments on
-- its pages, regions and moments. Only the conversations the caller can read.
create or replace function "better_supabase"."list_file_anchors"(attachment uuid, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."anchor" ->> 'kind' = 'file'
      and m."anchor" ->> 'attachmentId' = list_file_anchors.attachment::text
      and m."sent_at" is not null and m."archived_at" is null
    order by m."sent_at", m."id"
    limit least(greatest(coalesce(list_file_anchors.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "better_supabase"."list_file_anchors"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_file_anchors"(uuid, integer) to authenticated, service_role;

-- One message the caller can read, or null: for a Realtime ping's id.
create or replace function "better_supabase"."get_message"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array[get_message.message]) -> 0
$$;
revoke execute on function "better_supabase"."get_message"(uuid) from public, anon;
grant execute on function "better_supabase"."get_message"(uuid) to authenticated, service_role;

-- A message's earlier versions, newest first.
create or replace function "better_supabase"."list_message_edits"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x."edited_at" desc), '[]'::jsonb)
  from "better_supabase"."message_edits" x where x."message_id" = list_message_edits.message
$$;
revoke execute on function "better_supabase"."list_message_edits"(uuid) from public, anon;
grant execute on function "better_supabase"."list_message_edits"(uuid) to authenticated, service_role;

-- Pinned messages of a conversation, latest pin first.
create or replace function "better_supabase"."list_pinned_messages"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."conversation_id" = list_pinned_messages.conversation and m."pinned_at" is not null
    order by m."pinned_at" desc limit 100
  ))
$$;
revoke execute on function "better_supabase"."list_pinned_messages"(uuid) from public, anon;
grant execute on function "better_supabase"."list_pinned_messages"(uuid) to authenticated, service_role;


-- The summary of a thread (by its root message) or of a conversation's
-- top-level messages (thread null), or null. stale is true once a message in
-- scope was sent after through_at, or edited or deleted after the summary was
-- saved. Notes never count. Runs as the caller, so it shows only summaries of
-- conversations they read.
create or replace function "better_supabase"."thread_summary"(conversation uuid default null, thread uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(s) || jsonb_build_object(
    'stale', exists (
      select 1 from "better_supabase"."messages" m
      where m."conversation_id" = s."conversation_id"
        and m."kind" = 'message' and m."sent_at" is not null
        and case when s."thread_id" is null then m."thread_id" is null
          else m."id" = s."thread_id" or m."thread_id" = s."thread_id" end
        and (m."sent_at" > s."through_at"
          or m."edited_at" > s."updated_at"
          or m."archived_at" > s."updated_at")
    )
  )
  from "better_supabase"."thread_summaries" s
  where s."conversation_id" = coalesce(thread_summary.conversation,
      (select m."conversation_id" from "better_supabase"."messages" m where m."id" = thread_summary.thread))
    and s."thread_id" is not distinct from thread_summary.thread
$$;
revoke execute on function "better_supabase"."thread_summary"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."thread_summary"(uuid, uuid) to authenticated, service_role;

-- Saves the summary of a thread (by its sent root message) or of a
-- conversation (thread null), in place of the one saved before. attrs: model,
-- messageCount and throughAt (when the newest summarized message was sent).
-- The service role calls it after the app read the messages as the user.
-- Returns the summary as thread_summary does.
create or replace function "better_supabase"."upsert_thread_summary"(conversation uuid, thread uuid, summary text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conversation uuid;
  v_tenant uuid;
  v_count integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'upsert_thread_summary runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if upsert_thread_summary.thread is null then
    select c."id", c."tenant_id" into v_conversation, v_tenant
    from "better_supabase"."conversations" c where c."id" = upsert_thread_summary.conversation;
  else
    select m."conversation_id", m."tenant_id" into v_conversation, v_tenant
    from "better_supabase"."messages" m
    where m."id" = upsert_thread_summary.thread and m."thread_id" is null and m."sent_at" is not null
      and (upsert_thread_summary.conversation is null or m."conversation_id" = upsert_thread_summary.conversation);
  end if;
  if v_conversation is null then
    raise exception 'no such conversation or thread root' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  begin
    v_count := coalesce((upsert_thread_summary.attrs ->> 'messageCount')::integer, 0);
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_count := -1;
  end;
  if char_length(btrim(coalesce(upsert_thread_summary.summary, ''))) not between 1 and 20000
    or char_length(upsert_thread_summary.attrs ->> 'model') > 200
    or v_count < 0
    or upsert_thread_summary.attrs ->> 'throughAt' is null then
    raise exception 'a summary needs 1 to 20000 characters, a message count and throughAt' using errcode = '22023', hint = 'MESSAGING_SUMMARY_INVALID';
  end if;
  insert into "better_supabase"."thread_summaries" ("tenant_id", "conversation_id", "thread_id", "summary", "model", "message_count", "through_at")
  values (v_tenant, v_conversation, upsert_thread_summary.thread, btrim(upsert_thread_summary.summary),
    upsert_thread_summary.attrs ->> 'model', v_count, (upsert_thread_summary.attrs ->> 'throughAt')::timestamptz)
  on conflict ("conversation_id", "thread_id") do update
  set "summary" = excluded."summary",
    "model" = excluded."model",
    "message_count" = excluded."message_count",
    "through_at" = excluded."through_at",
    "updated_at" = now();
  return "better_supabase"."thread_summary"(v_conversation, upsert_thread_summary.thread);
end;
$$;
revoke execute on function "better_supabase"."upsert_thread_summary"(uuid, uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_thread_summary"(uuid, uuid, text, jsonb) to service_role;



-- Whether the caller reads conversation `id` (text, from a topic name).
create or replace function "better_supabase"."conversation_topic_allowed"(id text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when conversation_topic_allowed.id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then exists (select 1 from "better_supabase"."conversations" c where c."id" = conversation_topic_allowed.id::uuid)
    else false
  end
$$;
revoke execute on function "better_supabase"."conversation_topic_allowed"(text) from public, anon;
grant execute on function "better_supabase"."conversation_topic_allowed"(text) to authenticated, service_role;

create or replace function "better_supabase"."messaging_message_broadcast"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is not null and new."sent_at" is not null then
    perform realtime.send(
      jsonb_build_object('conversationId', new."conversation_id", 'messageId', new."id", 'threadId', new."thread_id"),
      case when tg_op = 'INSERT' or old."sent_at" is null then 'message' when new."archived_at" is not null then 'message_deleted' else 'message_updated' end,
      'messages:' || new."conversation_id"::text,
      true
    );
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_broadcast"() from public, anon, authenticated;
create trigger "bsb_messaging_message_broadcast" after insert or update on "better_supabase"."messages"
  for each row execute function "better_supabase"."messaging_message_broadcast"();

create policy bsb_messaging_receive on realtime.messages
  for select to authenticated
  using (realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "better_supabase"."conversation_topic_allowed"(substr((select realtime.topic()), 10)));
create policy bsb_messaging_broadcast on realtime.messages
  for insert to authenticated
  with check ((realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "better_supabase"."conversation_topic_allowed"(substr((select realtime.topic()), 10))) and (select better_supabase.actor_may_write()));

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."conversations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("better_supabase"."conversations"."tenant_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "better_supabase"."conversations"."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"("better_supabase"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("better_supabase"."conversations"."subject_type", "better_supabase"."conversations"."subject_id", 'read'), false)
      else false
    end))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."conversations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."conversations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."conversations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."conversation_members" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid())
  or exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."conversation_members" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."conversation_members" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."conversation_members" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."messages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."messages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."messages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."messages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."message_edits" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."message_edits" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."message_edits" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."message_edits" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."thread_reads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."thread_reads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."thread_reads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."thread_reads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."message_record_mentions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."message_record_mentions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."message_record_mentions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."message_record_mentions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."thread_summaries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."thread_summaries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."thread_summaries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."thread_summaries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "conversation_members_tenant_idx" on "better_supabase"."conversation_members" ("tenant_id");
create index "messages_tenant_idx" on "better_supabase"."messages" ("tenant_id");
create index "message_edits_tenant_idx" on "better_supabase"."message_edits" ("tenant_id");
create index "thread_reads_tenant_idx" on "better_supabase"."thread_reads" ("tenant_id");
create index "message_record_mentions_tenant_idx" on "better_supabase"."message_record_mentions" ("tenant_id");
create index "thread_summaries_tenant_idx" on "better_supabase"."thread_summaries" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."conversations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."thread_summaries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block-data messaging
-- @bsb-hash sha256:0e83164dcae527ea8ccd68b098e66804716ec959ac685c126b9100c721b4a768
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('messaging', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block messaging@2 managed
-- @bsb-hash sha256:e6166a2ed34e4ecbb93af61d4cc4aad8c85caec79044460919380410430c23e1
-- Conversations and messages shared by channels, record discussions and the inbox: channels, direct and group messages, one conversation per record, members with read markers and notification levels, threads, mentions, edits with history, pins, resolved threads, scheduled sends, files and reactions. Members, the tenant or the record's readers read a conversation; Realtime pings carry ids only.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Messaging: conversations (channels, direct and group messages, one per
-- record, the inbox's) with members, messages with threads, mentions, edits,
-- pins and resolution, scheduled sends and read markers. Writes go through
-- the functions; Realtime pings carry ids only.

create table "better_supabase"."conversations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_conversations_kind_check check ("kind" in ('channel', 'dm', 'group_dm', 'subject', 'inbox')),
  "access" text not null default 'members' constraint bsb_conversations_access_check check ("access" in ('members', 'tenant', 'subject')),
  "subject_type" text,
  "subject_id" text,
  "title" text constraint bsb_conversations_title_check check ("title" is null or length("title") >= 1 and length("title") <= 200),
  "member_key" text,
  "created_by" uuid,
  "last_message_at" timestamptz,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_conversations_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_conversations_check1 check ("access" <> 'subject' or "subject_type" is not null)
);
create unique index messaging_conversations_subject_idx on "better_supabase"."conversations" ("tenant_id", "subject_type", "subject_id") where "kind" = 'subject';
create index messaging_conversations_subject_lookup_idx on "better_supabase"."conversations" ("subject_type", "subject_id") where "kind" = 'subject';
create unique index messaging_conversations_member_key_idx on "better_supabase"."conversations" ("tenant_id", "kind", "member_key") where "member_key" is not null;
create index messaging_conversations_list_idx on "better_supabase"."conversations" ("tenant_id", "last_message_at" desc nulls last, "id");
alter table "better_supabase"."conversations" enable row level security;
revoke all on "better_supabase"."conversations" from public, anon, authenticated;
grant select on "better_supabase"."conversations" to authenticated;
grant all on "better_supabase"."conversations" to service_role;

create table "better_supabase"."conversation_members" (
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "role" text not null default 'member' constraint bsb_conversation_members_role_check check ("role" in ('owner', 'member')),
  "notify" text not null default 'all' constraint bsb_conversation_members_notify_check check ("notify" in ('all', 'mentions', 'none')),
  "last_read_at" timestamptz,
  "joined_at" timestamptz not null default now(),
  primary key ("conversation_id", "user_id")
);
create index messaging_members_user_idx on "better_supabase"."conversation_members" ("user_id", "tenant_id");
alter table "better_supabase"."conversation_members" enable row level security;
revoke all on "better_supabase"."conversation_members" from public, anon, authenticated;
grant select on "better_supabase"."conversation_members" to authenticated;
grant all on "better_supabase"."conversation_members" to service_role;

-- Membership for the conversation policy. It runs as its owner, because the
-- members policy reads conversations and would call it again.
create or replace function "better_supabase"."is_conversation_member"(conversation uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."conversation_members" m
    where m."conversation_id" = is_conversation_member.conversation and m."user_id" = auth.uid()
  )
$$;
revoke execute on function "better_supabase"."is_conversation_member"(uuid) from public, anon;
grant execute on function "better_supabase"."is_conversation_member"(uuid) to authenticated, service_role;
create policy bsb_conversations_read on "better_supabase"."conversations"
  for select to authenticated
  using ((case when "better_supabase"."conversations"."kind" = 'inbox'
    then "better_supabase"."inbox_conversation_allowed"("better_supabase"."conversations"."id"::text)
    else ("better_supabase"."conversations"."tenant_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "better_supabase"."conversations"."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"("better_supabase"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("better_supabase"."conversations"."subject_type", "better_supabase"."conversations"."subject_id", 'read'), false)
      else false
    end)
    or ("better_supabase"."conversations"."kind" = 'subject' and (("better_supabase"."conversations"."tenant_id")::text, ("better_supabase"."conversations"."subject_type")::text, ("better_supabase"."conversations"."subject_id")::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)) end));
create policy bsb_conversation_members_read on "better_supabase"."conversation_members"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  or exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

create table "better_supabase"."messages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "parent_id" uuid references "better_supabase"."messages" ("id") on delete set null,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "author_id" uuid,
  "author_kind" text,
  "author_name" text,
  "kind" text not null default 'message' constraint bsb_messages_kind_check check ("kind" in ('message', 'note')),
  "body" text not null default '' constraint bsb_messages_body_check check (length("body") <= 40000),
  "document" jsonb,
  "anchor" jsonb,
  "mentions" uuid[] not null default '{}',
  "mention_scope" text constraint bsb_messages_mention_scope_check check ("mention_scope" in ('channel', 'here')),
  "broadcast" boolean not null default false,
  "reply_count" integer not null default 0,
  "last_reply_at" timestamptz,
  "reply_user_ids" uuid[] not null default '{}',
  "pinned_at" timestamptz,
  "pinned_by" uuid,
  "resolved_at" timestamptz,
  "resolved_by" uuid,
  "scheduled_at" timestamptz,
  "sent_at" timestamptz,
  "edited_at" timestamptz,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_messages_check check (("thread_id" is null) = ("parent_id" is null))
);
create index messaging_messages_conversation_idx on "better_supabase"."messages" ("conversation_id", "sent_at", "id") where "thread_id" is null or "broadcast";
create index messaging_messages_conversation_all_idx on "better_supabase"."messages" ("conversation_id");
create index messaging_messages_thread_idx on "better_supabase"."messages" ("thread_id", "sent_at", "id") where "thread_id" is not null;
create index messaging_messages_parent_idx on "better_supabase"."messages" ("parent_id") where "parent_id" is not null;
create index messaging_messages_author_idx on "better_supabase"."messages" ("author_id");
create index messaging_messages_due_idx on "better_supabase"."messages" ("scheduled_at") where "sent_at" is null;
create index messaging_messages_file_anchor_idx on "better_supabase"."messages" (("anchor" ->> 'attachmentId')) where "anchor" ->> 'kind' = 'file';
create index messaging_messages_pinned_idx on "better_supabase"."messages" ("conversation_id", "pinned_at" desc) where "pinned_at" is not null;
alter table "better_supabase"."messages" enable row level security;
revoke all on "better_supabase"."messages" from public, anon, authenticated;
grant select on "better_supabase"."messages" to authenticated;
grant all on "better_supabase"."messages" to service_role;

-- A message shows to whoever reads its conversation once it is sent; a
-- scheduled one shows to its author only.

create policy bsb_messages_read on "better_supabase"."messages"
  for select to authenticated
  using (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id")
  and ("kind" = 'message' or "better_supabase"."inbox_note_readable"("conversation_id")));

create table "better_supabase"."message_edits" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."messages" ("id") on delete cascade,
  "body" text not null,
  "document" jsonb,
  "edited_by" uuid,
  "edited_at" timestamptz not null default now()
);
create index messaging_edits_message_idx on "better_supabase"."message_edits" ("message_id", "edited_at");
alter table "better_supabase"."message_edits" enable row level security;
revoke all on "better_supabase"."message_edits" from public, anon, authenticated;
grant select on "better_supabase"."message_edits" to authenticated;
grant all on "better_supabase"."message_edits" to service_role;
create policy bsb_message_edits_read on "better_supabase"."message_edits"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"));

-- Where a user has read to, per conversation (thread null) or per thread
-- root. Members keep the conversation marker on their member row too; a
-- record's thread has no members, so its readers keep it here.
create table "better_supabase"."thread_reads" (
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "last_read_at" timestamptz not null default now(),
  unique nulls not distinct ("user_id", "conversation_id", "thread_id")
);
create index messaging_reads_conversation_idx on "better_supabase"."thread_reads" ("conversation_id");
create index messaging_reads_thread_idx on "better_supabase"."thread_reads" ("thread_id");
alter table "better_supabase"."thread_reads" enable row level security;
revoke all on "better_supabase"."thread_reads" from public, anon, authenticated;
grant select on "better_supabase"."thread_reads" to authenticated;
grant all on "better_supabase"."thread_reads" to service_role;
create policy bsb_thread_reads_read on "better_supabase"."thread_reads"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The records a sent message mentions, for a record's backlinks. A row shows
-- with its message; list_record_mentions also asks can_subject on the record.
create table "better_supabase"."message_record_mentions" (
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."messages" ("id") on delete cascade,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "created_at" timestamptz not null default now(),
  primary key ("message_id", "subject_type", "subject_id")
);
create index messaging_record_mentions_subject_idx on "better_supabase"."message_record_mentions" ("subject_type", "subject_id", "created_at" desc, "message_id");
create index messaging_record_mentions_conversation_idx on "better_supabase"."message_record_mentions" ("conversation_id");
alter table "better_supabase"."message_record_mentions" enable row level security;
revoke all on "better_supabase"."message_record_mentions" from public, anon, authenticated;
grant select on "better_supabase"."message_record_mentions" to authenticated;
grant all on "better_supabase"."message_record_mentions" to service_role;
create policy bsb_message_record_mentions_read on "better_supabase"."message_record_mentions"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"));

-- A thread's or a conversation's summary, which the service role writes
-- through upsert_thread_summary. It shows to whoever reads the conversation.
create table "better_supabase"."thread_summaries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "summary" text not null constraint bsb_thread_summaries_summary_check check (char_length("summary") >= 1 and char_length("summary") <= 20000),
  "model" text constraint bsb_thread_summaries_model_check check (char_length("model") <= 200),
  "message_count" integer not null default 0 constraint bsb_thread_summaries_message_count_check check ("message_count" >= 0),
  "through_at" timestamptz not null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("conversation_id", "thread_id")
);
create index messaging_thread_summaries_thread_idx on "better_supabase"."thread_summaries" ("thread_id");
alter table "better_supabase"."thread_summaries" enable row level security;
revoke all on "better_supabase"."thread_summaries" from public, anon, authenticated;
grant select on "better_supabase"."thread_summaries" to authenticated;
grant all on "better_supabase"."thread_summaries" to service_role;
create policy bsb_thread_summaries_read on "better_supabase"."thread_summaries"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

-- Keeps the thread root's reply count, last reply and first three repliers,
-- and the conversation's last message time, as a reply is sent or deleted.
create or replace function "better_supabase"."messaging_message_written"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new."sent_at" is null then
    return null;
  end if;
  if tg_op = 'INSERT' or old."sent_at" is null then
    update "better_supabase"."conversations" c set "last_message_at" = greatest(coalesce(c."last_message_at", new."sent_at"), new."sent_at"), "updated_at" = now()
    where c."id" = new."conversation_id";
  end if;
  if new."thread_id" is not null and (tg_op = 'INSERT' or old."sent_at" is null or new."archived_at" is distinct from old."archived_at") then
    -- A reply that is sent live and not deleted adds to the root's rollup in
    -- place. A delete, a restore or a reply that is not newer than the rollup's
    -- newest (a copied thread carries its counts, replies of one transaction share
    -- a time) asks the replies again (ADR 0644).
    if new."archived_at" is null and (tg_op = 'INSERT' or old."sent_at" is null) then
      update "better_supabase"."messages" r set
        "reply_count" = r."reply_count" + 1,
        "last_reply_at" = greatest(r."last_reply_at", new."sent_at"),
        "reply_user_ids" = case
          when new."author_id" is null or new."author_id" = any (r."reply_user_ids") or cardinality(r."reply_user_ids") >= 3 then r."reply_user_ids"
          else r."reply_user_ids" || new."author_id"
        end
      where r."id" = new."thread_id"
        and (r."last_reply_at" is null or r."last_reply_at" < new."sent_at");
      if found then
        return null;
      end if;
    end if;
    update "better_supabase"."messages" r set
      "reply_count" = (select count(*) from "better_supabase"."messages" x where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null),
      "last_reply_at" = (select max(x."sent_at") from "better_supabase"."messages" x where x."thread_id" = r."id" and x."archived_at" is null),
      "reply_user_ids" = array(
        select y.u from (
          select x."author_id" as u, min(x."sent_at") as first
          from "better_supabase"."messages" x
          where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null and x."author_id" is not null
          group by x."author_id"
        ) y order by y.first limit 3
      )
    where r."id" = new."thread_id";
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_written"() from public, anon, authenticated;
create trigger "bsb_messaging_message_written" after insert or update of "sent_at", "archived_at" on "better_supabase"."messages"
  for each row execute function "better_supabase"."messaging_message_written"();




-- The name and avatar of each message's author, keyed by message id,
-- for the messages of ids the caller may read.
create or replace function "better_supabase"."message_authors"(ids uuid[])
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(y."id"::text, jsonb_build_object('id', pr."id", 'name', coalesce(nullif(pr."full_name", ''), nullif(trim(concat_ws(' ', pr."first_name", pr."last_name")), ''), pr."username"), 'avatarUrl', pr."avatar_url")), '{}'::jsonb)
  from "better_supabase"."messages" y
  join "better_supabase"."profiles" pr on pr."id" = y."author_id"
  where y."id" = any ($1)
    and y."conversation_id" = any (array(select c."id" from "better_supabase"."conversations" c where c."id" = any (array(select distinct v."conversation_id" from "better_supabase"."messages" v where v."id" = any ($1))) and (case when c."kind" = 'inbox'
    then "better_supabase"."inbox_conversation_allowed"(c."id"::text)
    else (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end)
    or (c."kind" = 'subject' and ((c."tenant_id")::text, (c."subject_type")::text, (c."subject_id")::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)) end)))
$$;
revoke execute on function "better_supabase"."message_authors"(uuid[]) from public, anon;
grant execute on function "better_supabase"."message_authors"(uuid[]) to authenticated, service_role;

-- The messages of ids the caller may read, as their owner: each distinct
-- conversation of ids is checked once, so a read never weighs every
-- conversation the caller can see. A sent message shows to the
-- conversation's readers, an unsent one to its author.
create or replace function "better_supabase"."messaging_message_rows"(ids uuid[])
returns setof "better_supabase"."messages"
language sql
stable
security definer
set search_path = ''
as $$
  select m.* from "better_supabase"."messages" m
  where m."id" = any (messaging_message_rows.ids)
    and m."conversation_id" = any (array(
      select c."id" from "better_supabase"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from "better_supabase"."messages" v where v."id" = any (messaging_message_rows.ids)))
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (case when c."kind" = 'inbox'
    then "better_supabase"."inbox_conversation_allowed"(c."id"::text)
    else (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end)
    or (c."kind" = 'subject' and ((c."tenant_id")::text, (c."subject_type")::text, (c."subject_id")::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)) end))
    ))
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or ((m."sent_at" is not null or m."author_id" = (select auth.uid()))
  and (m."kind" = 'message' or "better_supabase"."inbox_note_readable"(m."conversation_id"))))
$$;
revoke execute on function "better_supabase"."messaging_message_rows"(uuid[]) from public, anon;
grant execute on function "better_supabase"."messaging_message_rows"(uuid[]) to authenticated, service_role;

-- The messages of ids the caller may read, oldest first, each with its
-- author, files and reactions when those modules are installed. The rows
-- come from messaging_message_rows, and the conversations they belong to
-- are read once more under the caller's policies.
create or replace function "better_supabase"."messaging_messages_json"(ids uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with checked as materialized (
    select m.* from "better_supabase"."messaging_message_rows"(messaging_messages_json.ids) m
  ),
  page_rows as (
    select k.* from checked k
    where k."conversation_id" = any (array(
      select c."id" from "better_supabase"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from checked v))
    ))
  ),
  a as materialized (select "better_supabase"."message_authors"(messaging_messages_json.ids) as authors),
  f as materialized (
    select coalesce(jsonb_object_agg(g.id, g.files), '{}'::jsonb) as files
    from (
      select a."subject_id" as id, jsonb_agg(jsonb_build_object('id', a."id", 'name', a."name", 'mimeType', a."mime_type", 'size', a."size", 'status', a."status") order by a."created_at", a."id") as files
      from "better_supabase"."attachments" a
      where a."subject_type" = 'message'
        and a."subject_id" = any (array(select x."id"::text from page_rows x))
        and a."status" <> 'infected'
      group by a."subject_id"
    ) g
  ),
  r as materialized (
    select coalesce(jsonb_object_agg(g.tenant, "better_supabase"."reaction_summary"(g.tenant, 'message', g.ids)), '{}'::jsonb) as reactions
    from (
      select m."tenant_id" as tenant, array_agg(m."id"::text) as ids from page_rows m group by m."tenant_id"
    ) g
  )
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object('author', a.authors -> x.id::text) || jsonb_build_object('attachments', coalesce(f.files -> x.id::text, '[]'::jsonb)) || jsonb_build_object('reactions', coalesce(r.reactions -> x."tenant_id"::text -> x.id::text, '[]'::jsonb)) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x, a, f, r
$$;
revoke execute on function "better_supabase"."messaging_messages_json"(uuid[]) from public, anon;
grant execute on function "better_supabase"."messaging_messages_json"(uuid[]) to authenticated, service_role;

-- messaging_messages_json without any access check, for a security definer
-- function that has already checked the caller reads every conversation of
-- ids. Never grant it to anon or authenticated: it returns any message,
-- sent or not, with its files and reactions.
create or replace function "better_supabase"."messaging_messages_json_unchecked"(ids uuid[])
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with page_rows as (
    select m.* from "better_supabase"."messages" m where m."id" = any (messaging_messages_json_unchecked.ids)
  ),
  a as materialized (select "better_supabase"."message_authors"(messaging_messages_json_unchecked.ids) as authors),
  f as materialized (
    select coalesce(jsonb_object_agg(g.id, g.files), '{}'::jsonb) as files
    from (
      select a."subject_id" as id, jsonb_agg(jsonb_build_object('id', a."id", 'name', a."name", 'mimeType', a."mime_type", 'size', a."size", 'status', a."status") order by a."created_at", a."id") as files
      from "better_supabase"."attachments" a
      where a."subject_type" = 'message'
        and a."subject_id" = any (array(select x."id"::text from page_rows x))
        and a."status" <> 'infected'
      group by a."subject_id"
    ) g
  ),
  r as materialized (
    select coalesce(jsonb_object_agg(g.tenant, "better_supabase"."reaction_summary"(g.tenant, 'message', g.ids)), '{}'::jsonb) as reactions
    from (
      select m."tenant_id" as tenant, array_agg(m."id"::text) as ids from page_rows m group by m."tenant_id"
    ) g
  )
  select coalesce(jsonb_agg(to_jsonb(x) || jsonb_build_object('author', a.authors -> x.id::text) || jsonb_build_object('attachments', coalesce(f.files -> x.id::text, '[]'::jsonb)) || jsonb_build_object('reactions', coalesce(r.reactions -> x."tenant_id"::text -> x.id::text, '[]'::jsonb)) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x, a, f, r
$$;
revoke execute on function "better_supabase"."messaging_messages_json_unchecked"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."messaging_messages_json_unchecked"(uuid[]) to service_role;

-- Runs once a message is sent (now or when its schedule comes due): the
-- event, the notifications and the after hook.
create or replace function "better_supabase"."messaging_message_sent"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
  v_conv "better_supabase"."conversations";
  v_mentioned uuid[];
  v_direct uuid[];
  v_claims text;
begin
  select * into v_msg from "better_supabase"."messages" m where m."id" = messaging_message_sent.message;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = v_msg."conversation_id";
  perform "better_supabase"."index_record_mentions"(v_msg."id");
  perform "better_supabase".emit_event(
    'message.sent',
    jsonb_build_object('organizationId', v_msg."tenant_id"::text, 'conversationId', v_msg."conversation_id", 'messageId', v_msg."id", 'authorId', v_msg."author_id", 'actorKind', v_msg."author_kind", 'actorName', v_msg."author_name", 'threadId', v_msg."thread_id", 'subjectType', 'message', 'subjectId', v_msg."id"::text, 'mentionIds', to_jsonb(v_msg."mentions"), 'recordMentions', (select coalesce(jsonb_agg(jsonb_build_object('type', x."subject_type", 'id', x."subject_id") order by x."subject_type", x."subject_id"), '[]'::jsonb) from "better_supabase"."message_record_mentions" x where x."message_id" = v_msg."id"))
      || coalesce((select jsonb_build_object('conversationKind', c."kind", 'recordType', c."subject_type", 'recordId', c."subject_id") from "better_supabase"."conversations" c where c."id" = v_msg."conversation_id"), '{}'::jsonb),
    'messages/' || v_msg."id"::text,
    (v_msg."tenant_id"::text)::text,
    null,
    'better-supabase/messaging'
  );
  -- Mentioned users who can read the conversation.
  v_mentioned := array(
    select distinct x from unnest(v_msg."mentions") x
    where x is distinct from v_msg."author_id"
      and coalesce(better_supabase.can_user(x, 'tenant', v_msg."tenant_id", 'messages.read'), false)
        and (v_conv."access" <> 'members' or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = x))
  );
  if v_msg."mention_scope" is not null then
    v_mentioned := v_mentioned || array(
      select k."user_id" from "better_supabase"."conversation_members" k
      where k."conversation_id" = v_conv."id" and k."notify" <> 'none'
        and k."user_id" is distinct from v_msg."author_id"
    );
  end if;
  v_mentioned := array(
    select distinct x from unnest(v_mentioned) x
    where not exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = x and k."notify" = 'none')
  );
  if cardinality(v_mentioned) > 0 then
    if better_supabase.import_run() is null then
      v_claims := current_setting('request.jwt.claims', true);
      perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
      perform "better_supabase"."notify"(jsonb_build_object(
      'type', 'message.mentioned',
      'tenant', v_msg."tenant_id",
      'actor', v_msg."author_id",
      'subject_type', 'message',
      'subject_id', coalesce(v_msg."thread_id", v_msg."id")::text,
      'subject_label', coalesce(case when v_conv."kind" = 'subject' then "better_supabase"."subject_title"(v_conv."subject_type", v_conv."subject_id") end, v_conv."title"),
      'summary', left(v_msg."body", 140),
      'data', jsonb_build_object('messageId', v_msg."id", 'conversationId', v_msg."conversation_id"),
      'recipients', to_jsonb(v_mentioned),
      'watchers', false,
      'key', 'message.mentioned:' || v_msg."id"::text
    ));
      perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    end if;
  end if;
  if v_conv."kind" in ('dm', 'group_dm') and v_msg."thread_id" is null then
    v_direct := array(
      select k."user_id" from "better_supabase"."conversation_members" k
      where k."conversation_id" = v_conv."id" and k."notify" = 'all'
        and k."user_id" is distinct from v_msg."author_id"
        and not k."user_id" = any (v_mentioned)
    );
    if cardinality(v_direct) > 0 then
      if better_supabase.import_run() is null then
      v_claims := current_setting('request.jwt.claims', true);
      perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
      perform "better_supabase"."notify"(jsonb_build_object(
      'type', 'message.direct',
      'tenant', v_msg."tenant_id",
      'actor', v_msg."author_id",
      'subject_type', 'message',
      'subject_id', coalesce(v_msg."thread_id", v_msg."id")::text,
      'subject_label', coalesce(case when v_conv."kind" = 'subject' then "better_supabase"."subject_title"(v_conv."subject_type", v_conv."subject_id") end, v_conv."title"),
      'summary', left(v_msg."body", 140),
      'data', jsonb_build_object('messageId', v_msg."id", 'conversationId', v_msg."conversation_id"),
      'recipients', to_jsonb(v_direct),
      'watchers', false,
      'key', 'message.direct:' || v_msg."id"::text
    ));
      perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    end if;
    end if;
  end if;
  if v_msg."thread_id" is not null then
    -- The replier and the root's author follow the thread.
    insert into "better_supabase"."notification_subscriptions" ("tenant_id", "user_id", "subject_type", "subject_id", "level")
    values (v_msg."tenant_id", v_msg."author_id", 'message', v_msg."thread_id"::text, 'participating')
    on conflict do nothing;
    insert into "better_supabase"."notification_subscriptions" ("tenant_id", "user_id", "subject_type", "subject_id", "level")
    values (v_msg."tenant_id", (select r."author_id" from "better_supabase"."messages" r where r."id" = v_msg."thread_id"), 'message', v_msg."thread_id"::text, 'participating')
    on conflict do nothing;
  end if;
  -- The thread's followers hear of a reply, less the members already told
  -- above; nothing is sent when no one follows it.
  if v_msg."thread_id" is not null and (exists (
      select 1 from "better_supabase"."notification_subscriptions" s
      where s."subject_type" = 'message' and s."subject_id" = v_msg."thread_id"::text and s."tenant_id" = v_msg."tenant_id"
        and s."level" in ('all', 'participating')
        and not s."user_id" = any (array[v_msg."author_id"] || v_mentioned)
    ) or to_regprocedure('"public"."notification_audience"(jsonb)') is not null) then
    if better_supabase.import_run() is null then
      v_claims := current_setting('request.jwt.claims', true);
      perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
      perform "better_supabase"."notify"(jsonb_build_object(
      'type', 'message.replied',
      'tenant', v_msg."tenant_id",
      'actor', v_msg."author_id",
      'subject_type', 'message',
      'subject_id', coalesce(v_msg."thread_id", v_msg."id")::text,
      'subject_label', coalesce(case when v_conv."kind" = 'subject' then "better_supabase"."subject_title"(v_conv."subject_type", v_conv."subject_id") end, v_conv."title"),
      'summary', left(v_msg."body", 140),
      'data', jsonb_build_object('messageId', v_msg."id", 'conversationId', v_msg."conversation_id"),
      'recipients', '[]'::jsonb,
      'exclude', to_jsonb(v_mentioned),
      'key', 'message.replied:' || v_msg."id"::text
    ));
      perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_send"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_sent"(uuid) from public, anon, authenticated;

-- Whether the caller may act on a conversation: read it, send to it (the send
-- key, and membership unless anyone in the tenant may post), or moderate it.
create or replace function "better_supabase"."can_conversation"(conversation uuid, action text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
begin
  select * into v_conv from "better_supabase"."conversations" c
  where c."id" = can_conversation.conversation
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (case when c."kind" = 'inbox'
    then "better_supabase"."inbox_conversation_allowed"(c."id"::text)
    else (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end)
    or (c."kind" = 'subject' and ((c."tenant_id")::text, (c."subject_type")::text, (c."subject_id")::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)) end));
  if not found then
    return false;
  end if;
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    return true;
  end if;
  if v_conv."kind" = 'inbox' then
    return "better_supabase"."inbox_can_conversation"(v_conv."id", can_conversation.action);
  end if;
  case can_conversation.action
    when 'read' then
      return true;
    when 'send' then
      return v_conv."archived_at" is null
        and ((coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.send'), false)
        and (v_conv."access" <> 'members' or "better_supabase"."is_conversation_member"(v_conv."id")))
    or (v_conv."kind" = 'subject' and ((v_conv."tenant_id")::text, (v_conv."subject_type")::text, (v_conv."subject_id")::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('comment') g)));
    when 'moderate' then
      return coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.moderate'), false);
    else
      return false;
  end case;
end;
$$;
revoke execute on function "better_supabase"."can_conversation"(uuid, text) from public, anon;
grant execute on function "better_supabase"."can_conversation"(uuid, text) to authenticated, service_role;

-- Opens a conversation. kind channel: attrs.title, attrs.access ('members'
-- for a private one, 'tenant' for one anyone in the tenant reads). kind dm or
-- group_dm: the caller and members, one conversation per member set. kind
-- subject: attrs.subjectType and attrs.subjectId, one conversation per
-- record, read by whoever reads the record. Returns the conversation.
create or replace function "better_supabase"."open_conversation"(tenant uuid, kind text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_users uuid[];
  v_key text;
  v_id uuid;
  v_access text;
  v_conv "better_supabase"."conversations";
  v_created boolean := false;
  v_guest boolean := open_conversation.kind = 'subject' and coalesce(((open_conversation.tenant)::text, (open_conversation.attrs ->> 'subjectType')::text, (open_conversation.attrs ->> 'subjectId')::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g), false);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_conversation.tenant, 'messages.send'), false) or v_guest) then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  v_users := array(
    select distinct x from unnest(coalesce(open_conversation.members, '{}') || case when auth.uid() is null then '{}'::uuid[] else array[auth.uid()] end) x
    where x is not null order by 1
  );
  if not v_guest and exists (
    select 1 from unnest(v_users) x
    where not coalesce(better_supabase.can_user(x, 'tenant', open_conversation.tenant, 'messages.read'), false)
  ) then
    raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
  end if;
  case open_conversation.kind
    when 'dm', 'group_dm' then
      if open_conversation.kind = 'dm' and cardinality(v_users) not in (1, 2) then
        raise exception 'a direct message has one or two people' using errcode = '22023', hint = 'MESSAGING_DM_MEMBERS';
      end if;
      if open_conversation.kind = 'group_dm' and cardinality(v_users) not between 3 and 9 then
        raise exception 'a group message has three to nine people' using errcode = '22023', hint = 'MESSAGING_GROUP_MEMBERS';
      end if;
      v_key := array_to_string(v_users, ',');
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = open_conversation.kind and c."member_key" = v_key;
      v_access := 'members';
    when 'subject' then
      if nullif(open_conversation.attrs ->> 'subjectType', '') is null or nullif(open_conversation.attrs ->> 'subjectId', '') is null then
        raise exception 'a record conversation needs attrs.subjectType and attrs.subjectId' using errcode = '22023', hint = 'MESSAGING_SUBJECT_REQUIRED';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or v_guest or coalesce("better_supabase"."can_subject"(open_conversation.attrs ->> 'subjectType', open_conversation.attrs ->> 'subjectId', 'read'), false)) then
        raise exception 'no such record you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      -- A record with a tenant column takes conversations in its own tenant only.
      if coalesce(null::text <> open_conversation.tenant::text, false) then
        raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = 'subject'
        and c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId';
      v_access := 'subject';
      v_users := '{}';
    when 'channel' then
      v_access := coalesce(open_conversation.attrs ->> 'access', 'members');
      if v_access not in ('members', 'tenant') then
        raise exception 'a channel''s access is members or tenant' using errcode = '22023', hint = 'MESSAGING_ACCESS_INVALID';
      end if;
    when 'inbox' then
      if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
        raise exception 'the inbox opens its own conversations' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
      end if;
      v_access := 'members';
    else
      raise exception 'kind is channel, dm, group_dm, subject or inbox' using errcode = '22023', hint = 'MESSAGING_KIND_INVALID';
  end case;
  if v_id is null then
    begin
      insert into "better_supabase"."conversations" ("tenant_id", "kind", "access", "subject_type", "subject_id", "title", "member_key", "created_by")
      values (open_conversation.tenant, open_conversation.kind, v_access,
        nullif(open_conversation.attrs ->> 'subjectType', ''), nullif(open_conversation.attrs ->> 'subjectId', ''),
        nullif(trim(open_conversation.attrs ->> 'title'), ''), v_key, auth.uid())
      returning "id" into v_id;
      v_created := true;
    exception when unique_violation then
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = open_conversation.kind
        and (c."member_key" = v_key or (c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId'));
    when check_violation then
      raise exception 'a conversation field has an invalid value' using errcode = '22023', hint = 'MESSAGING_CONVERSATION_INVALID';
    end;
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = v_id;
  if v_created then
    insert into "better_supabase"."conversation_members" ("conversation_id", "tenant_id", "user_id", "role")
    select v_id, open_conversation.tenant, x, case when x = auth.uid() then 'owner' else 'member' end from unnest(v_users) x
    on conflict do nothing;
    perform "better_supabase".emit_event(
    'conversation.created',
    jsonb_build_object('organizationId', v_conv."tenant_id"::text, 'conversationId', v_conv."id", 'kind', v_conv."kind", 'subjectType', 'conversation', 'subjectId', v_conv."id"::text, 'recordType', v_conv."subject_type", 'recordId', v_conv."subject_id"),
    'conversations/' || v_conv."id"::text,
    (v_conv."tenant_id"::text)::text,
    null,
    'better-supabase/messaging'
  );
  end if;
  return to_jsonb(v_conv);
end;
$$;
revoke execute on function "better_supabase"."open_conversation"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."open_conversation"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Adds members. A member adds others to a members-only conversation, anyone
-- who reads a tenant one joins it (users is the caller), and a moderator adds
-- anyone. Direct messages keep their members. Returns how many joined.
create or replace function "better_supabase"."create_conversation_members"(conversation uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_user uuid;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = create_conversation_members.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm', 'subject') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or ("better_supabase"."can_conversation"(v_conv."id", 'send') and (v_conv."access" = 'members' or coalesce(create_conversation_members.users <@ array[auth.uid()], false)))
    or (v_conv."access" = 'tenant' and v_conv."archived_at" is null and coalesce(create_conversation_members.users <@ array[auth.uid()], false))) then
    raise exception 'not allowed to add members here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_user in select distinct x from unnest(create_conversation_members.users) x where x is not null loop
    if not coalesce(better_supabase.can_user(v_user, 'tenant', v_conv."tenant_id", 'messages.read'), false) then
      raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
    end if;
    insert into "better_supabase"."conversation_members" ("conversation_id", "tenant_id", "user_id")
    values (v_conv."id", v_conv."tenant_id", v_user)
    on conflict do nothing;
    if found then
      v_added := v_added + 1;
      perform "better_supabase".emit_event(
    'conversation.member_added',
    jsonb_build_object('organizationId', v_conv."tenant_id"::text, 'conversationId', v_conv."id", 'kind', v_conv."kind", 'subjectType', 'conversation', 'subjectId', v_conv."id"::text, 'userId', v_user),
    'conversations/' || v_conv."id"::text,
    (v_conv."tenant_id"::text)::text,
    null,
    'better-supabase/messaging'
  );
    end if;
  end loop;
  return v_added;
end;
$$;
revoke execute on function "better_supabase"."create_conversation_members"(uuid, uuid[]) from public, anon;
grant execute on function "better_supabase"."create_conversation_members"(uuid, uuid[]) to authenticated, service_role;

-- Removes a member: the member leaves, or a moderator or the conversation's
-- owner removes them.
create or replace function "better_supabase"."delete_conversation_member"(conversation uuid, member uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = delete_conversation_member.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or coalesce(delete_conversation_member.member = auth.uid(), false)
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to remove this member' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  delete from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = delete_conversation_member.member;
  if not found then
    return false;
  end if;
  perform "better_supabase".emit_event(
    'conversation.member_removed',
    jsonb_build_object('organizationId', v_conv."tenant_id"::text, 'conversationId', v_conv."id", 'kind', v_conv."kind", 'subjectType', 'conversation', 'subjectId', v_conv."id"::text, 'userId', delete_conversation_member.member),
    'conversations/' || v_conv."id"::text,
    (v_conv."tenant_id"::text)::text,
    null,
    'better-supabase/messaging'
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_conversation_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."delete_conversation_member"(uuid, uuid) to authenticated, service_role;

-- Archives a conversation (read-only from then on) or restores it: its owner
-- or a moderator.
create or replace function "better_supabase"."archive_conversation"(conversation uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_was timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = archive_conversation.conversation;
  v_was := v_conv."archived_at";
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or coalesce(v_conv."created_by" = auth.uid(), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to archive this conversation' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "better_supabase"."conversations" c
  set "archived_at" = case when archive_conversation.archived then coalesce(c."archived_at", now()) end, "updated_at" = now()
  where c."id" = v_conv."id"
  returning * into v_conv;
  if archive_conversation.archived then
    perform "better_supabase".emit_event(
    'conversation.archived',
    jsonb_build_object('organizationId', v_conv."tenant_id"::text, 'conversationId', v_conv."id", 'kind', v_conv."kind", 'subjectType', 'conversation', 'subjectId', v_conv."id"::text),
    'conversations/' || v_conv."id"::text,
    (v_conv."tenant_id"::text)::text,
    null,
    'better-supabase/messaging'
  );
  elsif v_was is not null then
    perform "better_supabase".emit_event(
    'conversation.restored',
    jsonb_build_object('organizationId', v_conv."tenant_id"::text, 'conversationId', v_conv."id", 'kind', v_conv."kind", 'subjectType', 'conversation', 'subjectId', v_conv."id"::text),
    'conversations/' || v_conv."id"::text,
    (v_conv."tenant_id"::text)::text,
    null,
    'better-supabase/messaging'
  );
  end if;
  return archive_conversation.archived;
end;
$$;
revoke execute on function "better_supabase"."archive_conversation"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_conversation"(uuid, boolean) to authenticated, service_role;

-- The caller's conversations, latest message first: those they are a member
-- of, with kinds when given. Each has unread, the caller's unread top-level
-- messages, and mentions, how many of those mention them.
create or replace function "better_supabase"."list_conversations"(tenant uuid, kinds text[] default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(
    to_jsonb(c) || jsonb_build_object(
      'unread', u.unread,
      'mentions', u.mentions,
      'lastReadAt', k."last_read_at",
      'notify', k."notify"
    ) order by c."last_message_at" desc nulls last, c."id"), '[]'::jsonb)
  from (
    select c.* from "better_supabase"."conversations" c
    join "better_supabase"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
    where c."tenant_id" = list_conversations.tenant
      and (list_conversations.kinds is null and c."kind" <> 'inbox' or c."kind" = any (list_conversations.kinds))
    order by c."last_message_at" desc nulls last, c."id"
    limit least(greatest(coalesce(list_conversations.max_rows, 100), 1), 500)
  ) c
  join "better_supabase"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "better_supabase"."messages" m
    where m."conversation_id" = c."id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
$$;
revoke execute on function "better_supabase"."list_conversations"(uuid, text[], integer) from public, anon;
grant execute on function "better_supabase"."list_conversations"(uuid, text[], integer) to authenticated, service_role;

-- The caller's conversations as a keyset page (ADR 1077), latest message
-- first. filters is { kind (a value or a list; every kind but inbox when
-- left out), search (title), sort (lastMessageAt, createdAt, title),
-- direction, facet (kind), count, limit, after, paged, total,
-- totalCap }. Each row carries unread and mentions as list_conversations does.
create or replace function "better_supabase"."page_conversations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_conversations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'MESSAGING_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'createdAt', 'title') then
    raise exception 'sort is one of lastMessageAt, createdAt, title' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(coalesce(x."title", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."title", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."title", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."title", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."title", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."title", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then x."kind" <> 'inbox' else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_conversations"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_conversations"(uuid, jsonb) to authenticated, service_role;

-- One conversation the caller is a member of, as list_conversations returns it, or null.
create or replace function "better_supabase"."get_conversation_summary"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(c) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
    )
  from "better_supabase"."conversations" c
  where c."id" = get_conversation_summary.conversation
    and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
$$;
revoke execute on function "better_supabase"."get_conversation_summary"(uuid) from public, anon;
grant execute on function "better_supabase"."get_conversation_summary"(uuid) to authenticated, service_role;

-- Unread top-level messages and mentions per member conversation of the
-- caller in a tenant: { conversationId: { unread, mentions } }, for badges.
create or replace function "better_supabase"."unread_counts"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(k."conversation_id"::text, jsonb_build_object('unread', u.unread, 'mentions', u.mentions)), '{}'::jsonb)
  from "better_supabase"."conversation_members" k
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "better_supabase"."messages" m
    where m."conversation_id" = k."conversation_id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
  where k."user_id" = auth.uid()
    and k."tenant_id" = unread_counts.tenant
    and not exists (select 1 from "better_supabase"."conversations" c where c."id" = k."conversation_id" and c."kind" = 'inbox')
    and u.unread > 0
$$;
revoke execute on function "better_supabase"."unread_counts"(uuid) from public, anon;
grant execute on function "better_supabase"."unread_counts"(uuid) to authenticated, service_role;

-- Marks a conversation (thread null) or a thread read up to read_at, default
-- now. A member's conversation marker lives on their member row; everyone
-- else's, and every thread marker, in thread_reads. Markers only move forward.
create or replace function "better_supabase"."mark_read"(conversation uuid, thread uuid default null, read_at timestamptz default null)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_at timestamptz := least(coalesce(mark_read.read_at, now()), now());
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'sign in to mark messages read' using errcode = '42501', hint = 'MESSAGING_SIGNED_OUT';
  end if;
  select c."tenant_id" into v_tenant from "better_supabase"."conversations" c where c."id" = mark_read.conversation;
  if v_tenant is null or not "better_supabase"."can_conversation"(mark_read.conversation, 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if mark_read.thread is null then
    update "better_supabase"."conversation_members" k set "last_read_at" = greatest(coalesce(k."last_read_at", v_at), v_at)
    where k."conversation_id" = mark_read.conversation and k."user_id" = auth.uid();
    if found then
      return v_at;
    end if;
  elsif not exists (select 1 from "better_supabase"."messages" m where m."id" = mark_read.thread and m."conversation_id" = mark_read.conversation and m."thread_id" is null) then
    raise exception 'no such thread in this conversation' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  insert into "better_supabase"."thread_reads" ("tenant_id", "user_id", "conversation_id", "thread_id", "last_read_at")
  values (v_tenant, auth.uid(), mark_read.conversation, mark_read.thread, v_at)
  on conflict ("user_id", "conversation_id", "thread_id")
  do update set "last_read_at" = greatest("better_supabase"."thread_reads"."last_read_at", excluded."last_read_at");
  return v_at;
end;
$$;
revoke execute on function "better_supabase"."mark_read"(uuid, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."mark_read"(uuid, uuid, timestamptz) to authenticated, service_role;

-- Where user (default the caller) has read a conversation to: the member
-- marker, else the thread_reads one. For counters such as record_summary.
create or replace function "better_supabase"."conversation_read_at"(conversation uuid, member uuid default null)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = conversation_read_at.conversation and k."user_id" = coalesce(conversation_read_at.member, auth.uid())),
    (select r."last_read_at" from "better_supabase"."thread_reads" r where r."conversation_id" = conversation_read_at.conversation and r."user_id" = coalesce(conversation_read_at.member, auth.uid()) and r."thread_id" is null)
  )
$$;
revoke execute on function "better_supabase"."conversation_read_at"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."conversation_read_at"(uuid, uuid) to authenticated, service_role;

-- Sets how a member hears of a conversation: all, mentions or none.
create or replace function "better_supabase"."set_conversation_notify"(conversation uuid, level text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if set_conversation_notify.level not in ('all', 'mentions', 'none') then
    raise exception 'level is all, mentions or none' using errcode = '22023', hint = 'MESSAGING_NOTIFY_INVALID';
  end if;
  update "better_supabase"."conversation_members" k set "notify" = set_conversation_notify.level
  where k."conversation_id" = set_conversation_notify.conversation and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."set_conversation_notify"(uuid, text) from public, anon;
grant execute on function "better_supabase"."set_conversation_notify"(uuid, text) to authenticated, service_role;

-- Broadcasts that the caller is typing (or stopped) on the conversation's
-- private topic, for clients that don't send the broadcast themselves. The
-- service names who types in actor (a bot's name), default 'bot'.

create or replace function "better_supabase"."set_typing"(conversation uuid, typing boolean default true, actor text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_who text;
begin
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_who := coalesce(set_typing.actor, 'bot');
  elsif auth.uid() is null or not "better_supabase"."can_conversation"(set_typing.conversation, 'send') then
    return false;
  else
    v_who := auth.uid()::text;
  end if;
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is null then
    return false;
  end if;
  perform realtime.send(
    jsonb_build_object('conversationId', set_typing.conversation, 'userId', v_who, 'typing', coalesce(set_typing.typing, true)),
    'typing',
    'messages:' || set_typing.conversation::text,
    true
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."set_typing"(uuid, boolean, text) from public, anon;
grant execute on function "better_supabase"."set_typing"(uuid, boolean, text) to authenticated, service_role;

-- Follows or unfollows a conversation or a thread (its root message) through
-- the notifications module's subscriptions: following hears of every message
-- (level all), unfollowing ignores it.
create or replace function "better_supabase"."follow"(target_type text, target_id uuid, following boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_type text;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if follow.target_type = 'conversation' then
    select c."tenant_id" into v_tenant from "better_supabase"."conversations" c
    where c."id" = follow.target_id and "better_supabase"."can_conversation"(c."id", 'read');
    v_type := 'conversation';
  elsif follow.target_type = 'thread' then
    select m."tenant_id" into v_tenant from "better_supabase"."messages" m
    where m."id" = follow.target_id and m."thread_id" is null and "better_supabase"."can_conversation"(m."conversation_id", 'read');
    v_type := 'message';
  else
    raise exception 'follow a conversation or a thread' using errcode = '22023', hint = 'MESSAGING_FOLLOW_TARGET';
  end if;
  if v_tenant is null then
    raise exception 'no such conversation or thread you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  insert into "better_supabase"."notification_subscriptions" ("tenant_id", "user_id", "subject_type", "subject_id", "level")
  values (v_tenant, auth.uid(), v_type, follow.target_id::text, case when follow.following then 'all' else 'ignore' end)
  on conflict ("tenant_id", "user_id", "subject_type", "subject_id") do update set "level" = excluded."level";
  return follow.following;
end;
$$;
revoke execute on function "better_supabase"."follow"(text, uuid, boolean) from public, anon;
grant execute on function "better_supabase"."follow"(text, uuid, boolean) to authenticated, service_role;


-- The mentions in a body: @[Name](user:<id>) or @[Name](<id>) users,
-- @[Name](subject:<type>/<id>) records, and @channel or @here.
create or replace function "better_supabase"."parse_mentions"(body text)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object(
    'users', coalesce((
      select jsonb_agg(distinct lower(m[1]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\((?:user:)?([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\)', 'gi') m
    ), '[]'::jsonb),
    'subjects', coalesce((
      select jsonb_agg(distinct jsonb_build_object('type', m[1], 'id', m[2]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\(subject:([a-z][a-z0-9_-]{0,62})/([^)\s]{1,200})\)', 'g') m
    ), '[]'::jsonb),
    'scope', case
      when parse_mentions.body ~ '(^|[^\w@])@channel\M' then 'channel'
      when parse_mentions.body ~ '(^|[^\w@])@here\M' then 'here'
    end
  )
$$;
revoke execute on function "better_supabase"."parse_mentions"(text) from public, anon;
grant execute on function "better_supabase"."parse_mentions"(text) to authenticated, service_role;

-- Whether a file anchor has a valid shape: an attachmentId, and optionally a
-- page from 1, a region as fractions of the page or frame (x, y, width,
-- height, inside 0 to 1), and a time span in seconds (start from 0, end
-- after start).
create or replace function "better_supabase"."messaging_file_anchor_valid"(anchor jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    jsonb_typeof(anchor) = 'object'
    and anchor ->> 'kind' = 'file'
    and coalesce(anchor ->> 'attachmentId', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    and (anchor -> 'page' is null
      or (jsonb_typeof(anchor -> 'page') = 'number' and (anchor ->> 'page')::numeric >= 1
        and (anchor ->> 'page')::numeric = trunc((anchor ->> 'page')::numeric)))
    and (anchor -> 'region' is null
      or (jsonb_typeof(anchor -> 'region') = 'object'
        and jsonb_typeof(anchor -> 'region' -> 'x') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'y') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'width') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'height') = 'number'
        and (anchor -> 'region' ->> 'x')::numeric >= 0
        and (anchor -> 'region' ->> 'y')::numeric >= 0
        and (anchor -> 'region' ->> 'width')::numeric > 0
        and (anchor -> 'region' ->> 'height')::numeric > 0
        and (anchor -> 'region' ->> 'x')::numeric + (anchor -> 'region' ->> 'width')::numeric <= 1
        and (anchor -> 'region' ->> 'y')::numeric + (anchor -> 'region' ->> 'height')::numeric <= 1))
    and (anchor -> 'start' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and (anchor ->> 'start')::numeric >= 0))
    and (anchor -> 'end' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and jsonb_typeof(anchor -> 'end') = 'number'
        and (anchor ->> 'end')::numeric > (anchor ->> 'start')::numeric)),
    false)
$$;
revoke execute on function "better_supabase"."messaging_file_anchor_valid"(jsonb) from public, anon;
grant execute on function "better_supabase"."messaging_file_anchor_valid"(jsonb) to authenticated, service_role;

-- Stores the records a sent message mentions, at most 20 of registered
-- subject types, in place of the ones stored before. A deleted or unsent
-- message keeps none.
create or replace function "better_supabase"."index_record_mentions"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "better_supabase"."message_record_mentions" x where x."message_id" = index_record_mentions.message;
  insert into "better_supabase"."message_record_mentions" ("tenant_id", "message_id", "conversation_id", "subject_type", "subject_id", "created_at")
  select m."tenant_id", m."id", m."conversation_id", r.subject_type, r.subject_id, m."sent_at"
  from "better_supabase"."messages" m
  cross join lateral (
    select s ->> 'type' as subject_type, s ->> 'id' as subject_id
    from jsonb_array_elements("better_supabase"."parse_mentions"(m."body") -> 'subjects') s
    where s ->> 'type' = any ("better_supabase"."subject_types"())
    limit 20
  ) r
  where m."id" = index_record_mentions.message
    and m."sent_at" is not null and m."archived_at" is null
  on conflict do nothing;
end;
$$;
revoke execute on function "better_supabase"."index_record_mentions"(uuid) from public, anon, authenticated;

-- The sent messages that mention a record, newest first: before
-- (before, before_id) when given. Each item has the message and its
-- conversation's id, kind, title and record. Runs as the caller, so it lists
-- the messages they read, and nothing when they can't read the record.
create or replace function "better_supabase"."list_record_mentions"(subject_type text, subject_id text, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select case when not coalesce("better_supabase"."can_subject"(list_record_mentions.subject_type, list_record_mentions.subject_id, 'read'), false)
    then '[]'::jsonb
    else coalesce((
      with p as materialized (
        select x."message_id" as message, x."conversation_id" as conversation, x."created_at" as created_at
        from "better_supabase"."message_record_mentions" x
        where x."subject_type" = list_record_mentions.subject_type and x."subject_id" = list_record_mentions.subject_id
          and (list_record_mentions.before is null
            or (x."created_at", x."message_id") < (list_record_mentions.before, coalesce(list_record_mentions.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
        order by x."created_at" desc, x."message_id" desc
        limit least(greatest(coalesce(list_record_mentions.max_rows, 20), 1), 100)
      ),
      j as materialized (
        select e.row from jsonb_array_elements("better_supabase"."messaging_messages_json"(array(select p.message from p))) e(row)
      )
      select jsonb_agg(jsonb_build_object(
        'message', j.row,
        'conversation', jsonb_build_object('id', c."id", 'kind', c."kind", 'title', c."title", 'subject_type', c."subject_type", 'subject_id', c."subject_id")
      ) order by p.created_at desc, p.message desc)
      from p
      join "better_supabase"."conversations" c on c."id" = p.conversation
      left join j on (j.row ->> 'id')::uuid = p.message
    ), '[]'::jsonb)
  end
$$;
revoke execute on function "better_supabase"."list_record_mentions"(text, text, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_record_mentions"(text, text, timestamptz, uuid, integer) to authenticated, service_role;

-- Sends a message. attrs: parentId (a reply), document (rich text next to
-- body as plain text), anchor (where on the record a top-level message
-- points, such as a text range), mentions (user ids, merged with the body's
-- markup), broadcast (a reply also shown in the conversation), scheduledFor (sends
-- later) and fields (the extra columns). attachments: ids of files the caller
-- uploaded to the conversation. Returns the message.
create or replace function "better_supabase"."send_message"(conversation uuid, body text, attrs jsonb default '{}', attachments uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_id uuid;
  v_parent uuid := nullif(send_message.attrs ->> 'parentId', '')::uuid;
  v_root uuid;
  v_parsed jsonb := "better_supabase"."parse_mentions"(send_message.body);
  v_mentions uuid[];
  v_scheduled timestamptz := nullif(send_message.attrs ->> 'scheduledFor', '')::timestamptz;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = send_message.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" = 'inbox' then
    raise exception 'write to an inbox conversation through send_inbox_message' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if v_conv."access" = 'tenant' and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and v_conv."archived_at" is null
    and coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.send'), false) then
    perform "better_supabase"."create_conversation_members"(v_conv."id", array[auth.uid()]);
  end if;
  if not "better_supabase"."can_conversation"(v_conv."id", 'send') then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if nullif(trim(coalesce(send_message.body, '')), '') is null and cardinality(coalesce(send_message.attachments, '{}')) = 0 then
    raise exception 'a message needs a body or a file' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  if v_parent is not null then
    select m."thread_id" into v_root from "better_supabase"."messages" m
    where m."id" = v_parent and m."conversation_id" = v_conv."id"
      and m."sent_at" is not null and m."archived_at" is null;
    if not found then
      raise exception 'reply to a sent message in the same conversation' using errcode = '22023', hint = 'MESSAGING_PARENT_INVALID';
    end if;
    -- One level of threads: a reply to a reply joins the root's thread.
    v_parent := coalesce(v_root, v_parent);
  end if;
  if v_parent is null and send_message.attrs -> 'anchor' ->> 'kind' = 'file' then
    if not "better_supabase"."messaging_file_anchor_valid"(send_message.attrs -> 'anchor') then
      raise exception 'a file anchor needs an attachmentId, a page from 1, a region inside 0 to 1 and a time span from 0' using errcode = '22023', hint = 'MESSAGING_ANCHOR_INVALID';
    end if;
    if not exists (
      select 1 from "better_supabase"."attachments" a
      where a."id" = (send_message.attrs -> 'anchor' ->> 'attachmentId')::uuid
        and a."tenant_id" = v_conv."tenant_id"
        and a."status" <> 'infected'
        and ((a."subject_type" = v_conv."subject_type" and a."subject_id" = v_conv."subject_id")
          or (a."subject_type" = 'message' and exists (
            select 1 from "better_supabase"."messages" m
            where m."id" = better_supabase.try_column_type(a."subject_id", (null::"better_supabase"."messages")."id") and m."conversation_id" = v_conv."id")))
    ) then
      raise exception 'anchor the message to a file on this record or in this conversation' using errcode = '22023', hint = 'MESSAGING_ANCHOR_INVALID';
    end if;
  end if;
  if v_scheduled is not null and v_scheduled <= now() then
    v_scheduled := null;
  end if;
  v_mentions := array(
    select distinct x from (
      select (jsonb_array_elements_text(coalesce(send_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
      union
      select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
    ) s
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_send"(uuid, text, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::jsonb)', v_hook::oid::regproc)
        using send_message.conversation, send_message.body, send_message.attrs;
    end if;
  end;
  begin
    insert into "better_supabase"."messages" ("tenant_id", "conversation_id", "parent_id", "thread_id", "author_id", "author_kind", "author_name", "body", "document", "anchor",
      "mentions", "mention_scope", "broadcast", "scheduled_at", "sent_at")
    values (v_conv."tenant_id", v_conv."id", v_parent, case when v_parent is null then null else coalesce(v_root, v_parent) end,
      auth.uid(), case
      when send_message.attrs -> 'actor' ->> 'kind' ~ '^[a-z][a-z_-]{0,31}$' then send_message.attrs -> 'actor' ->> 'kind'
      when auth.jwt() -> 'act' ->> 'kind' = 'agent' then 'agent'
      when auth.role() = 'service_role' then 'service'
      when auth.uid() is null then 'system'
      else 'user' end, left(coalesce(nullif(send_message.attrs -> 'actor' ->> 'name', ''), auth.jwt() -> 'act' ->> 'name'), 120), coalesce(send_message.body, ''), send_message.attrs -> 'document',
      case when v_parent is null then send_message.attrs -> 'anchor' end, v_mentions,
      case when v_conv."access" = 'subject' then null else v_parsed ->> 'scope' end,
      v_parent is not null and coalesce((send_message.attrs ->> 'broadcast')::boolean, false),
      v_scheduled, case when v_scheduled is null then now() end)
    returning "id" into v_id;
  exception when check_violation or invalid_text_representation or datetime_field_overflow then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  -- Files the caller uploaded to the conversation move onto the message.
  if cardinality(coalesce(send_message.attachments, '{}')) > 0 then
    update "better_supabase"."attachments" a
    set "subject_type" = 'message', "subject_id" = v_id::text
    where a."id" = any (send_message.attachments)
      and a."tenant_id" = v_conv."tenant_id"
      and a."subject_type" = 'conversation' and a."subject_id" = v_conv."id"::text
      and a."uploaded_by" = auth.uid()
      and a."status" <> 'infected';
    get diagnostics v_count = row_count;
    if v_count <> cardinality(array(select distinct x from unnest(send_message.attachments) x)) then
      raise exception 'attach files you uploaded to this conversation' using errcode = '22023', hint = 'MESSAGING_ATTACHMENT_INVALID';
    end if;
  end if;
  if v_scheduled is null then
    perform "better_supabase"."messaging_message_sent"(v_id);
  else
    perform "better_supabase"."enqueue_job"(queue => 'messaging', payload => jsonb_build_object('type', 'message.publish', 'messageId', v_id), delay => greatest(ceil(extract(epoch from (v_scheduled - now())))::integer, 0), dedupe_key => 'message.publish:' || v_id::text, dedupe_running => false);
    null;
  end if;
  return "better_supabase"."messaging_messages_json"(array[v_id]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."send_message"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."send_message"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Sends the scheduled messages that are due, oldest first, at most max_rows.
-- The jobs queue (options.scheduleQueue) or a cron calls it as the service
-- role. Returns how many it sent.
create or replace function "better_supabase"."publish_due_messages"(max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_sent integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'publish_due_messages runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_id in
    select m."id" from "better_supabase"."messages" m
    where m."sent_at" is null and m."archived_at" is null and m."scheduled_at" <= now()
    order by m."scheduled_at", m."id"
    limit least(greatest(coalesce(publish_due_messages.max_rows, 100), 1), 1000)
    for update skip locked
  loop
    update "better_supabase"."messages" m set "sent_at" = now() where m."id" = v_id;
    perform "better_supabase"."messaging_message_sent"(v_id);
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
end;
$$;
revoke execute on function "better_supabase"."publish_due_messages"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."publish_due_messages"(integer) to service_role;

-- Edits the caller's own message; the old body goes to
-- message_edits. attrs: document (null removes it), mentions, fields.
create or replace function "better_supabase"."edit_message"(message uuid, body text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
  v_parsed jsonb := "better_supabase"."parse_mentions"(edit_message.body);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = edit_message.message and m."author_id" = auth.uid() and m."archived_at" is null
    and "better_supabase"."can_conversation"(m."conversation_id", 'read');
  if not found then
    raise exception 'no message of yours has this id' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_msg."sent_at" is not null and not (true) then
    raise exception 'this message can no longer be edited' using errcode = '55000', hint = 'MESSAGING_EDIT_CLOSED';
  end if;
  if nullif(trim(coalesce(edit_message.body, '')), '') is null then
    raise exception 'a message needs a body' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_edit"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using edit_message.message, edit_message.body;
    end if;
  end;
  insert into "better_supabase"."message_edits" ("tenant_id", "message_id", "body", "document", "edited_by")
  values (v_msg."tenant_id", v_msg."id", v_msg."body", v_msg."document", auth.uid());
  begin
    update "better_supabase"."messages" m set
      "body" = edit_message.body,
      "document" = case when edit_message.attrs ? 'document' then edit_message.attrs -> 'document' else m."document" end,
      "mentions" = array(
        select distinct x from (
          select (jsonb_array_elements_text(coalesce(edit_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
          union
          select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
        ) s
      ),
      "edited_at" = now()
    where m."id" = v_msg."id"
    returning * into v_msg;
  exception when check_violation or invalid_text_representation then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if v_msg."sent_at" is not null then
    perform "better_supabase"."index_record_mentions"(v_msg."id");
    perform "better_supabase".emit_event(
    'message.updated',
    jsonb_build_object('organizationId', v_msg."tenant_id"::text, 'conversationId', v_msg."conversation_id", 'messageId', v_msg."id", 'authorId', v_msg."author_id", 'actorKind', v_msg."author_kind", 'actorName', v_msg."author_name", 'threadId', v_msg."thread_id", 'subjectType', 'message', 'subjectId', v_msg."id"::text)
      || coalesce((select jsonb_build_object('conversationKind', c."kind", 'recordType', c."subject_type", 'recordId', c."subject_id") from "better_supabase"."conversations" c where c."id" = v_msg."conversation_id"), '{}'::jsonb),
    'messages/' || v_msg."id"::text,
    (v_msg."tenant_id"::text)::text,
    null,
    'better-supabase/messaging'
  );
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_edit"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."edit_message"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."edit_message"(uuid, text, jsonb) to authenticated, service_role;

-- Deletes a message: its author or a moderator. It stays as a placeholder
-- (empty body, archived_at) so its thread keeps its place, and its files go.
create or replace function "better_supabase"."delete_message"(message uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = delete_message.message and m."archived_at" is null
    and "better_supabase"."can_conversation"(m."conversation_id", 'read');
  if not found then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_msg."author_id" = auth.uid(), false) or "better_supabase"."can_conversation"(v_msg."conversation_id", 'moderate')) then
    raise exception 'not allowed to delete this message' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "better_supabase"."messages" m set "body" = '', "document" = null, "mentions" = '{}', "mention_scope" = null,
    "pinned_at" = null, "pinned_by" = null, "archived_at" = now()
  where m."id" = v_msg."id"
  returning * into v_msg;
  delete from "better_supabase"."message_edits" x where x."message_id" = v_msg."id";
  delete from "better_supabase"."message_record_mentions" x where x."message_id" = v_msg."id";
  delete from "better_supabase"."attachments" a
  where a."subject_type" = 'message' and a."subject_id" = v_msg."id"::text;
  if v_msg."sent_at" is not null then
    perform "better_supabase".emit_event(
    'message.deleted',
    jsonb_build_object('organizationId', v_msg."tenant_id"::text, 'conversationId', v_msg."conversation_id", 'messageId', v_msg."id", 'authorId', v_msg."author_id", 'actorKind', v_msg."author_kind", 'actorName', v_msg."author_name", 'threadId', v_msg."thread_id", 'subjectType', 'message', 'subjectId', v_msg."id"::text)
      || coalesce((select jsonb_build_object('conversationKind', c."kind", 'recordType', c."subject_type", 'recordId', c."subject_id") from "better_supabase"."conversations" c where c."id" = v_msg."conversation_id"), '{}'::jsonb),
    'messages/' || v_msg."id"::text,
    (v_msg."tenant_id"::text)::text,
    null,
    'better-supabase/messaging'
  );
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_message"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_message"(uuid) to authenticated, service_role;

-- Pins or unpins a message: anyone who may send to the conversation.
create or replace function "better_supabase"."pin_message"(message uuid, pinned boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = pin_message.message and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "better_supabase"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such message you can pin' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "better_supabase"."messages" m
  set "pinned_at" = case when pin_message.pinned then coalesce(m."pinned_at", now()) end,
    "pinned_by" = case when pin_message.pinned then coalesce(m."pinned_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  perform "better_supabase".emit_event(
    'message.pinned',
    jsonb_build_object('organizationId', v_msg."tenant_id"::text, 'conversationId', v_msg."conversation_id", 'messageId', v_msg."id", 'authorId', v_msg."author_id", 'actorKind', v_msg."author_kind", 'actorName', v_msg."author_name", 'threadId', v_msg."thread_id", 'subjectType', 'message', 'subjectId', v_msg."id"::text, 'pinned', pin_message.pinned)
      || coalesce((select jsonb_build_object('conversationKind', c."kind", 'recordType', c."subject_type", 'recordId', c."subject_id") from "better_supabase"."conversations" c where c."id" = v_msg."conversation_id"), '{}'::jsonb),
    'messages/' || v_msg."id"::text,
    (v_msg."tenant_id"::text)::text,
    null,
    'better-supabase/messaging'
  );
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."pin_message"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."pin_message"(uuid, boolean) to authenticated, service_role;

-- Resolves a thread (its root message) or opens it again: the root's author,
-- or anyone who may send to the conversation.
create or replace function "better_supabase"."resolve_message"(message uuid, resolved boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = resolve_message.message and m."thread_id" is null and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "better_supabase"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such thread you can resolve' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "better_supabase"."messages" m
  set "resolved_at" = case when resolve_message.resolved then coalesce(m."resolved_at", now()) end,
    "resolved_by" = case when resolve_message.resolved then coalesce(m."resolved_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  perform "better_supabase".emit_event(
    'message.resolved',
    jsonb_build_object('organizationId', v_msg."tenant_id"::text, 'conversationId', v_msg."conversation_id", 'messageId', v_msg."id", 'authorId', v_msg."author_id", 'actorKind', v_msg."author_kind", 'actorName', v_msg."author_name", 'threadId', v_msg."thread_id", 'subjectType', 'message', 'subjectId', v_msg."id"::text, 'resolved', resolve_message.resolved)
      || coalesce((select jsonb_build_object('conversationKind', c."kind", 'recordType', c."subject_type", 'recordId', c."subject_id") from "better_supabase"."conversations" c where c."id" = v_msg."conversation_id"), '{}'::jsonb),
    'messages/' || v_msg."id"::text,
    (v_msg."tenant_id"::text)::text,
    null,
    'better-supabase/messaging'
  );
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."resolve_message"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."resolve_message"(uuid, boolean) to authenticated, service_role;

-- A page of a conversation's top-level messages (and replies sent to it too),
-- oldest first: the newest max_rows before (before, before_id), or with
-- after, the oldest after (after, after_id). Scheduled messages show to their
-- author only, after the sent ones.
create or replace function "better_supabase"."list_messages"(conversation uuid, after timestamptz default null, after_id uuid default null, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select p."id" from (
      select m."id" from "better_supabase"."messages" m
      where m."conversation_id" = list_messages.conversation
        and (m."thread_id" is null or m."broadcast")
        and m."sent_at" is not null
        and (list_messages.after is null
          or (m."sent_at", m."id") > (list_messages.after, coalesce(list_messages.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
        and (list_messages.before is null
          or (m."sent_at", m."id") < (list_messages.before, coalesce(list_messages.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
      order by
        case when list_messages.after is null then m."sent_at" end desc,
        case when list_messages.after is null then m."id" end desc,
        m."sent_at", m."id"
      limit least(greatest(coalesce(list_messages.max_rows, 50), 1), 200)
    ) p
    union all
    select m."id" from "better_supabase"."messages" m
    where m."conversation_id" = list_messages.conversation
      and m."sent_at" is null and m."archived_at" is null
      and m."author_id" = auth.uid()
      and list_messages.after is null and list_messages.before is null
  ))
$$;
revoke execute on function "better_supabase"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- A thread's replies, oldest first, after (after, after_id) when given.
create or replace function "better_supabase"."list_replies"(message uuid, after timestamptz default null, after_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."thread_id" = list_replies.message
      and (m."sent_at" is not null or m."author_id" = auth.uid())
      and (list_replies.after is null
        or (m."sent_at", m."id") > (list_replies.after, coalesce(list_replies.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by m."sent_at" nulls last, m."id"
    limit least(greatest(coalesce(list_replies.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "better_supabase"."list_replies"(uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_replies"(uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The top-level messages anchored to a file, oldest first: the comments on
-- its pages, regions and moments. Only the conversations the caller can read.
create or replace function "better_supabase"."list_file_anchors"(attachment uuid, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."anchor" ->> 'kind' = 'file'
      and m."anchor" ->> 'attachmentId' = list_file_anchors.attachment::text
      and m."sent_at" is not null and m."archived_at" is null
    order by m."sent_at", m."id"
    limit least(greatest(coalesce(list_file_anchors.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "better_supabase"."list_file_anchors"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_file_anchors"(uuid, integer) to authenticated, service_role;

-- One message the caller can read, or null: for a Realtime ping's id.
create or replace function "better_supabase"."get_message"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array[get_message.message]) -> 0
$$;
revoke execute on function "better_supabase"."get_message"(uuid) from public, anon;
grant execute on function "better_supabase"."get_message"(uuid) to authenticated, service_role;

-- A message's earlier versions, newest first.
create or replace function "better_supabase"."list_message_edits"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x."edited_at" desc), '[]'::jsonb)
  from "better_supabase"."message_edits" x where x."message_id" = list_message_edits.message
$$;
revoke execute on function "better_supabase"."list_message_edits"(uuid) from public, anon;
grant execute on function "better_supabase"."list_message_edits"(uuid) to authenticated, service_role;

-- Pinned messages of a conversation, latest pin first.
create or replace function "better_supabase"."list_pinned_messages"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."conversation_id" = list_pinned_messages.conversation and m."pinned_at" is not null
    order by m."pinned_at" desc limit 100
  ))
$$;
revoke execute on function "better_supabase"."list_pinned_messages"(uuid) from public, anon;
grant execute on function "better_supabase"."list_pinned_messages"(uuid) to authenticated, service_role;


-- The summary of a thread (by its root message) or of a conversation's
-- top-level messages (thread null), or null. stale is true once a message in
-- scope was sent after through_at, or edited or deleted after the summary was
-- saved. Notes never count. Runs as the caller, so it shows only summaries of
-- conversations they read.
create or replace function "better_supabase"."thread_summary"(conversation uuid default null, thread uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(s) || jsonb_build_object(
    'stale', exists (
      select 1 from "better_supabase"."messages" m
      where m."conversation_id" = s."conversation_id"
        and m."kind" = 'message' and m."sent_at" is not null
        and case when s."thread_id" is null then m."thread_id" is null
          else m."id" = s."thread_id" or m."thread_id" = s."thread_id" end
        and (m."sent_at" > s."through_at"
          or m."edited_at" > s."updated_at"
          or m."archived_at" > s."updated_at")
    )
  )
  from "better_supabase"."thread_summaries" s
  where s."conversation_id" = coalesce(thread_summary.conversation,
      (select m."conversation_id" from "better_supabase"."messages" m where m."id" = thread_summary.thread))
    and s."thread_id" is not distinct from thread_summary.thread
$$;
revoke execute on function "better_supabase"."thread_summary"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."thread_summary"(uuid, uuid) to authenticated, service_role;

-- Saves the summary of a thread (by its sent root message) or of a
-- conversation (thread null), in place of the one saved before. attrs: model,
-- messageCount and throughAt (when the newest summarized message was sent).
-- The service role calls it after the app read the messages as the user.
-- Returns the summary as thread_summary does.
create or replace function "better_supabase"."upsert_thread_summary"(conversation uuid, thread uuid, summary text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conversation uuid;
  v_tenant uuid;
  v_count integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'upsert_thread_summary runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if upsert_thread_summary.thread is null then
    select c."id", c."tenant_id" into v_conversation, v_tenant
    from "better_supabase"."conversations" c where c."id" = upsert_thread_summary.conversation;
  else
    select m."conversation_id", m."tenant_id" into v_conversation, v_tenant
    from "better_supabase"."messages" m
    where m."id" = upsert_thread_summary.thread and m."thread_id" is null and m."sent_at" is not null
      and (upsert_thread_summary.conversation is null or m."conversation_id" = upsert_thread_summary.conversation);
  end if;
  if v_conversation is null then
    raise exception 'no such conversation or thread root' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  begin
    v_count := coalesce((upsert_thread_summary.attrs ->> 'messageCount')::integer, 0);
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_count := -1;
  end;
  if char_length(btrim(coalesce(upsert_thread_summary.summary, ''))) not between 1 and 20000
    or char_length(upsert_thread_summary.attrs ->> 'model') > 200
    or v_count < 0
    or upsert_thread_summary.attrs ->> 'throughAt' is null then
    raise exception 'a summary needs 1 to 20000 characters, a message count and throughAt' using errcode = '22023', hint = 'MESSAGING_SUMMARY_INVALID';
  end if;
  insert into "better_supabase"."thread_summaries" ("tenant_id", "conversation_id", "thread_id", "summary", "model", "message_count", "through_at")
  values (v_tenant, v_conversation, upsert_thread_summary.thread, btrim(upsert_thread_summary.summary),
    upsert_thread_summary.attrs ->> 'model', v_count, (upsert_thread_summary.attrs ->> 'throughAt')::timestamptz)
  on conflict ("conversation_id", "thread_id") do update
  set "summary" = excluded."summary",
    "model" = excluded."model",
    "message_count" = excluded."message_count",
    "through_at" = excluded."through_at",
    "updated_at" = now();
  return "better_supabase"."thread_summary"(v_conversation, upsert_thread_summary.thread);
end;
$$;
revoke execute on function "better_supabase"."upsert_thread_summary"(uuid, uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_thread_summary"(uuid, uuid, text, jsonb) to service_role;



-- Whether the caller reads conversation `id` (text, from a topic name).
create or replace function "better_supabase"."conversation_topic_allowed"(id text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when conversation_topic_allowed.id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then exists (select 1 from "better_supabase"."conversations" c where c."id" = conversation_topic_allowed.id::uuid)
    else false
  end
$$;
revoke execute on function "better_supabase"."conversation_topic_allowed"(text) from public, anon;
grant execute on function "better_supabase"."conversation_topic_allowed"(text) to authenticated, service_role;

create or replace function "better_supabase"."messaging_message_broadcast"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is not null and new."sent_at" is not null then
    perform realtime.send(
      jsonb_build_object('conversationId', new."conversation_id", 'messageId', new."id", 'threadId', new."thread_id"),
      case when tg_op = 'INSERT' or old."sent_at" is null then 'message' when new."archived_at" is not null then 'message_deleted' else 'message_updated' end,
      'messages:' || new."conversation_id"::text,
      true
    );
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_broadcast"() from public, anon, authenticated;
create trigger "bsb_messaging_message_broadcast" after insert or update on "better_supabase"."messages"
  for each row execute function "better_supabase"."messaging_message_broadcast"();

create policy bsb_messaging_receive on realtime.messages
  for select to authenticated
  using (realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "better_supabase"."conversation_topic_allowed"(substr((select realtime.topic()), 10)));
create policy bsb_messaging_broadcast on realtime.messages
  for insert to authenticated
  with check ((realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "better_supabase"."conversation_topic_allowed"(substr((select realtime.topic()), 10))) and (select better_supabase.actor_may_write()));


-- The inbox's conversations and message details belong to core rows.

alter table "better_supabase"."inbox_conversations" add constraint "inbox_conversations_core_fkey"
  foreign key ("id") references "better_supabase"."conversations" ("id") on delete cascade;
alter table "better_supabase"."inbox_message_details" add constraint "inbox_message_details_core_fkey"
  foreign key ("message_id") references "better_supabase"."messages" ("id") on delete cascade;
create trigger "bsb_messaging_inbox_broadcast" after insert or update on "better_supabase"."messages"
  for each row execute function "better_supabase"."inbox_message_broadcast"();
create policy bsb_messages_moderation on "better_supabase"."messages" as restrictive
  for select to authenticated
  using ("author_id" = (select auth.uid())
    or not "better_supabase"."moderation_hidden"('message', "better_supabase"."messages"."id"::text)
    or "better_supabase"."messages"."tenant_id" = any(array(select better_supabase.tenant_ids_with('moderation.read'))));

-- Refuses messages from members banned in the organization.
create or replace function "better_supabase"."messages_moderation_guard"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if "better_supabase"."moderation_banned"(new."tenant_id", new."author_id") then
    raise exception 'you are banned in this organization' using errcode = '42501', hint = 'MODERATION_BANNED';
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."messages_moderation_guard"() from public, anon, authenticated;
create trigger "bsb_messages_moderation_guard"
  before insert on "better_supabase"."messages"
  for each row execute function "better_supabase"."messages_moderation_guard"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."conversations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ((case when "better_supabase"."conversations"."kind" = 'inbox'
    then "better_supabase"."inbox_conversation_allowed"("better_supabase"."conversations"."id"::text)
    else ("better_supabase"."conversations"."tenant_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "better_supabase"."conversations"."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"("better_supabase"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("better_supabase"."conversations"."subject_type", "better_supabase"."conversations"."subject_id", 'read'), false)
      else false
    end)
    or ("better_supabase"."conversations"."kind" = 'subject' and (("better_supabase"."conversations"."tenant_id")::text, ("better_supabase"."conversations"."subject_type")::text, ("better_supabase"."conversations"."subject_id")::text) in (select g.tenant, g.subject_type, g.subject_id from better_supabase.portal_subjects('read') g)) end))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."conversations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."conversations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."conversations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."conversation_members" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid())
  or exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."conversation_members" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."conversation_members" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."conversation_members" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."messages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id")
  and ("kind" = 'message' or "better_supabase"."inbox_note_readable"("conversation_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."messages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."messages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."messages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."message_edits" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."message_edits" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."message_edits" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."message_edits" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."thread_reads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."thread_reads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."thread_reads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."thread_reads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."message_record_mentions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."message_record_mentions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."message_record_mentions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."message_record_mentions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."thread_summaries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."thread_summaries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."thread_summaries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."thread_summaries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "conversation_members_tenant_idx" on "better_supabase"."conversation_members" ("tenant_id");
create index "messages_tenant_idx" on "better_supabase"."messages" ("tenant_id");
create index "message_edits_tenant_idx" on "better_supabase"."message_edits" ("tenant_id");
create index "thread_reads_tenant_idx" on "better_supabase"."thread_reads" ("tenant_id");
create index "message_record_mentions_tenant_idx" on "better_supabase"."message_record_mentions" ("tenant_id");
create index "thread_summaries_tenant_idx" on "better_supabase"."thread_summaries" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."conversations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."thread_summaries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.messages deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"message","event_prefix":"message"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.conversations deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"conversation","event_prefix":"conversation","archive_column":"archived_at"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block-data messaging
-- @bsb-hash sha256:0e83164dcae527ea8ccd68b098e66804716ec959ac685c126b9100c721b4a768
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('messaging', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block messaging@2 managed
-- @bsb-hash sha256:713360d328dd5c5396c625ac0476b42f1b7cfae5e0e4ca02f68361781ee35628
-- Conversations and messages shared by channels, record discussions and the inbox: channels, direct and group messages, one conversation per record, members with read markers and notification levels, threads, mentions, edits with history, pins, resolved threads, scheduled sends, files and reactions. Members, the tenant or the record's readers read a conversation; Realtime pings carry ids only.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Messaging: conversations (channels, direct and group messages, one per
-- record, the inbox's) with members, messages with threads, mentions, edits,
-- pins and resolution, scheduled sends and read markers. Writes go through
-- the functions; Realtime pings carry ids only.

create table "app_private"."conversations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_conversations_kind_check check ("kind" in ('channel', 'dm', 'group_dm', 'subject', 'inbox')),
  "access" text not null default 'members' constraint bsb_conversations_access_check check ("access" in ('members', 'tenant', 'subject')),
  "subject_type" text,
  "subject_id" text,
  "title" text constraint bsb_conversations_title_check check ("title" is null or length("title") >= 1 and length("title") <= 200),
  "member_key" text,
  "created_by" uuid,
  "last_message_at" timestamptz,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_conversations_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_conversations_check1 check ("access" <> 'subject' or "subject_type" is not null)
);
create unique index messaging_conversations_subject_idx on "app_private"."conversations" ("tenant_id", "subject_type", "subject_id") where "kind" = 'subject';
create index messaging_conversations_subject_lookup_idx on "app_private"."conversations" ("subject_type", "subject_id") where "kind" = 'subject';
create unique index messaging_conversations_member_key_idx on "app_private"."conversations" ("tenant_id", "kind", "member_key") where "member_key" is not null;
create index messaging_conversations_list_idx on "app_private"."conversations" ("tenant_id", "last_message_at" desc nulls last, "id");
alter table "app_private"."conversations" enable row level security;
revoke all on "app_private"."conversations" from public, anon, authenticated;
grant select on "app_private"."conversations" to authenticated;
grant all on "app_private"."conversations" to service_role;

create table "app_private"."conversation_members" (
  "conversation_id" uuid not null references "app_private"."conversations" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "role" text not null default 'member' constraint bsb_conversation_members_role_check check ("role" in ('owner', 'member')),
  "notify" text not null default 'all' constraint bsb_conversation_members_notify_check check ("notify" in ('all', 'mentions', 'none')),
  "last_read_at" timestamptz,
  "joined_at" timestamptz not null default now(),
  primary key ("conversation_id", "user_id")
);
create index messaging_members_user_idx on "app_private"."conversation_members" ("user_id", "tenant_id");
alter table "app_private"."conversation_members" enable row level security;
revoke all on "app_private"."conversation_members" from public, anon, authenticated;
grant select on "app_private"."conversation_members" to authenticated;
grant all on "app_private"."conversation_members" to service_role;

-- Membership for the conversation policy. It runs as its owner, because the
-- members policy reads conversations and would call it again.
create or replace function "app_private"."is_conversation_member"(conversation uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "app_private"."conversation_members" m
    where m."conversation_id" = is_conversation_member.conversation and m."user_id" = auth.uid()
  )
$$;
revoke execute on function "app_private"."is_conversation_member"(uuid) from public, anon;
grant execute on function "app_private"."is_conversation_member"(uuid) to authenticated, service_role;
create policy bsb_conversations_read on "app_private"."conversations"
  for select to authenticated
  using (("app_private"."conversations"."tenant_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "app_private"."conversations"."access"
      when 'tenant' then true
      when 'members' then "app_private"."is_conversation_member"("app_private"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("app_private"."conversations"."subject_type", "app_private"."conversations"."subject_id", 'read'), false)
      else false
    end));
create policy bsb_conversation_members_read on "app_private"."conversation_members"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  or exists (select 1 from "app_private"."conversations" c where c."id" = "conversation_id"));

create table "app_private"."messages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "conversation_id" uuid not null references "app_private"."conversations" ("id") on delete cascade,
  "parent_id" uuid references "app_private"."messages" ("id") on delete set null,
  "thread_id" uuid references "app_private"."messages" ("id") on delete cascade,
  "author_id" uuid,
  "author_kind" text,
  "author_name" text,
  "kind" text not null default 'message' constraint bsb_messages_kind_check check ("kind" in ('message', 'note')),
  "body" text not null default '' constraint bsb_messages_body_check check (length("body") <= 40000),
  "document" jsonb,
  "anchor" jsonb,
  "mentions" uuid[] not null default '{}',
  "mention_scope" text constraint bsb_messages_mention_scope_check check ("mention_scope" in ('channel', 'here')),
  "broadcast" boolean not null default false,
  "reply_count" integer not null default 0,
  "last_reply_at" timestamptz,
  "reply_user_ids" uuid[] not null default '{}',
  "pinned_at" timestamptz,
  "pinned_by" uuid,
  "resolved_at" timestamptz,
  "resolved_by" uuid,
  "scheduled_at" timestamptz,
  "sent_at" timestamptz,
  "edited_at" timestamptz,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_messages_check check (("thread_id" is null) = ("parent_id" is null))
);
create index messaging_messages_conversation_idx on "app_private"."messages" ("conversation_id", "sent_at", "id") where "thread_id" is null or "broadcast";
create index messaging_messages_conversation_all_idx on "app_private"."messages" ("conversation_id");
create index messaging_messages_thread_idx on "app_private"."messages" ("thread_id", "sent_at", "id") where "thread_id" is not null;
create index messaging_messages_parent_idx on "app_private"."messages" ("parent_id") where "parent_id" is not null;
create index messaging_messages_author_idx on "app_private"."messages" ("author_id");
create index messaging_messages_due_idx on "app_private"."messages" ("scheduled_at") where "sent_at" is null;
create index messaging_messages_file_anchor_idx on "app_private"."messages" (("anchor" ->> 'attachmentId')) where "anchor" ->> 'kind' = 'file';
create index messaging_messages_pinned_idx on "app_private"."messages" ("conversation_id", "pinned_at" desc) where "pinned_at" is not null;
alter table "app_private"."messages" enable row level security;
revoke all on "app_private"."messages" from public, anon, authenticated;
grant select on "app_private"."messages" to authenticated;
grant all on "app_private"."messages" to service_role;

-- A message shows to whoever reads its conversation once it is sent; a
-- scheduled one shows to its author only.

create policy bsb_messages_read on "app_private"."messages"
  for select to authenticated
  using (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "app_private"."conversations" c where c."id" = "conversation_id"));

create table "app_private"."message_edits" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "message_id" uuid not null references "app_private"."messages" ("id") on delete cascade,
  "body" text not null,
  "document" jsonb,
  "edited_by" uuid,
  "edited_at" timestamptz not null default now()
);
create index messaging_edits_message_idx on "app_private"."message_edits" ("message_id", "edited_at");
alter table "app_private"."message_edits" enable row level security;
revoke all on "app_private"."message_edits" from public, anon, authenticated;
grant select on "app_private"."message_edits" to authenticated;
grant all on "app_private"."message_edits" to service_role;
create policy bsb_message_edits_read on "app_private"."message_edits"
  for select to authenticated
  using (exists (select 1 from "app_private"."messages" m where m."id" = "message_id"));

-- Where a user has read to, per conversation (thread null) or per thread
-- root. Members keep the conversation marker on their member row too; a
-- record's thread has no members, so its readers keep it here.
create table "app_private"."thread_reads" (
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "conversation_id" uuid not null references "app_private"."conversations" ("id") on delete cascade,
  "thread_id" uuid references "app_private"."messages" ("id") on delete cascade,
  "last_read_at" timestamptz not null default now(),
  unique nulls not distinct ("user_id", "conversation_id", "thread_id")
);
create index messaging_reads_conversation_idx on "app_private"."thread_reads" ("conversation_id");
create index messaging_reads_thread_idx on "app_private"."thread_reads" ("thread_id");
alter table "app_private"."thread_reads" enable row level security;
revoke all on "app_private"."thread_reads" from public, anon, authenticated;
grant select on "app_private"."thread_reads" to authenticated;
grant all on "app_private"."thread_reads" to service_role;
create policy bsb_thread_reads_read on "app_private"."thread_reads"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The records a sent message mentions, for a record's backlinks. A row shows
-- with its message; list_record_mentions also asks can_subject on the record.
create table "app_private"."message_record_mentions" (
  "tenant_id" uuid not null,
  "message_id" uuid not null references "app_private"."messages" ("id") on delete cascade,
  "conversation_id" uuid not null references "app_private"."conversations" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "created_at" timestamptz not null default now(),
  primary key ("message_id", "subject_type", "subject_id")
);
create index messaging_record_mentions_subject_idx on "app_private"."message_record_mentions" ("subject_type", "subject_id", "created_at" desc, "message_id");
create index messaging_record_mentions_conversation_idx on "app_private"."message_record_mentions" ("conversation_id");
alter table "app_private"."message_record_mentions" enable row level security;
revoke all on "app_private"."message_record_mentions" from public, anon, authenticated;
grant select on "app_private"."message_record_mentions" to authenticated;
grant all on "app_private"."message_record_mentions" to service_role;
create policy bsb_message_record_mentions_read on "app_private"."message_record_mentions"
  for select to authenticated
  using (exists (select 1 from "app_private"."messages" m where m."id" = "message_id"));

-- A thread's or a conversation's summary, which the service role writes
-- through upsert_thread_summary. It shows to whoever reads the conversation.
create table "app_private"."thread_summaries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "conversation_id" uuid not null references "app_private"."conversations" ("id") on delete cascade,
  "thread_id" uuid references "app_private"."messages" ("id") on delete cascade,
  "summary" text not null constraint bsb_thread_summaries_summary_check check (char_length("summary") >= 1 and char_length("summary") <= 20000),
  "model" text constraint bsb_thread_summaries_model_check check (char_length("model") <= 200),
  "message_count" integer not null default 0 constraint bsb_thread_summaries_message_count_check check ("message_count" >= 0),
  "through_at" timestamptz not null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("conversation_id", "thread_id")
);
create index messaging_thread_summaries_thread_idx on "app_private"."thread_summaries" ("thread_id");
alter table "app_private"."thread_summaries" enable row level security;
revoke all on "app_private"."thread_summaries" from public, anon, authenticated;
grant select on "app_private"."thread_summaries" to authenticated;
grant all on "app_private"."thread_summaries" to service_role;
create policy bsb_thread_summaries_read on "app_private"."thread_summaries"
  for select to authenticated
  using (exists (select 1 from "app_private"."conversations" c where c."id" = "conversation_id"));

-- Keeps the thread root's reply count, last reply and first three repliers,
-- and the conversation's last message time, as a reply is sent or deleted.
create or replace function "app_private"."messaging_message_written"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new."sent_at" is null then
    return null;
  end if;
  if tg_op = 'INSERT' or old."sent_at" is null then
    update "app_private"."conversations" c set "last_message_at" = greatest(coalesce(c."last_message_at", new."sent_at"), new."sent_at"), "updated_at" = now()
    where c."id" = new."conversation_id";
  end if;
  if new."thread_id" is not null and (tg_op = 'INSERT' or old."sent_at" is null or new."archived_at" is distinct from old."archived_at") then
    -- A reply that is sent live and not deleted adds to the root's rollup in
    -- place. A delete, a restore or a reply that is not newer than the rollup's
    -- newest (a copied thread carries its counts, replies of one transaction share
    -- a time) asks the replies again (ADR 0644).
    if new."archived_at" is null and (tg_op = 'INSERT' or old."sent_at" is null) then
      update "app_private"."messages" r set
        "reply_count" = r."reply_count" + 1,
        "last_reply_at" = greatest(r."last_reply_at", new."sent_at"),
        "reply_user_ids" = case
          when new."author_id" is null or new."author_id" = any (r."reply_user_ids") or cardinality(r."reply_user_ids") >= 3 then r."reply_user_ids"
          else r."reply_user_ids" || new."author_id"
        end
      where r."id" = new."thread_id"
        and (r."last_reply_at" is null or r."last_reply_at" < new."sent_at");
      if found then
        return null;
      end if;
    end if;
    update "app_private"."messages" r set
      "reply_count" = (select count(*) from "app_private"."messages" x where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null),
      "last_reply_at" = (select max(x."sent_at") from "app_private"."messages" x where x."thread_id" = r."id" and x."archived_at" is null),
      "reply_user_ids" = array(
        select y.u from (
          select x."author_id" as u, min(x."sent_at") as first
          from "app_private"."messages" x
          where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null and x."author_id" is not null
          group by x."author_id"
        ) y order by y.first limit 3
      )
    where r."id" = new."thread_id";
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."messaging_message_written"() from public, anon, authenticated;
create trigger "bsb_messaging_message_written" after insert or update of "sent_at", "archived_at" on "app_private"."messages"
  for each row execute function "app_private"."messaging_message_written"();




-- The messages of ids the caller may read, as their owner: each distinct
-- conversation of ids is checked once, so a read never weighs every
-- conversation the caller can see. A sent message shows to the
-- conversation's readers, an unsent one to its author.
create or replace function "app_private"."messaging_message_rows"(ids uuid[])
returns setof "app_private"."messages"
language sql
stable
security definer
set search_path = ''
as $$
  select m.* from "app_private"."messages" m
  where m."id" = any (messaging_message_rows.ids)
    and m."conversation_id" = any (array(
      select c."id" from "app_private"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from "app_private"."messages" v where v."id" = any (messaging_message_rows.ids)))
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "app_private"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end))
    ))
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or ((m."sent_at" is not null or m."author_id" = (select auth.uid()))))
$$;
revoke execute on function "app_private"."messaging_message_rows"(uuid[]) from public, anon;
grant execute on function "app_private"."messaging_message_rows"(uuid[]) to authenticated, service_role;

-- The messages of ids the caller may read, oldest first, each with its
-- author, files and reactions when those modules are installed. The rows
-- come from messaging_message_rows, and the conversations they belong to
-- are read once more under the caller's policies.
create or replace function "app_private"."messaging_messages_json"(ids uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with checked as materialized (
    select m.* from "app_private"."messaging_message_rows"(messaging_messages_json.ids) m
  ),
  page_rows as (
    select k.* from checked k
    where k."conversation_id" = any (array(
      select c."id" from "app_private"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from checked v))
    ))
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x
$$;
revoke execute on function "app_private"."messaging_messages_json"(uuid[]) from public, anon;
grant execute on function "app_private"."messaging_messages_json"(uuid[]) to authenticated, service_role;

-- messaging_messages_json without any access check, for a security definer
-- function that has already checked the caller reads every conversation of
-- ids. Never grant it to anon or authenticated: it returns any message,
-- sent or not, with its files and reactions.
create or replace function "app_private"."messaging_messages_json_unchecked"(ids uuid[])
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with page_rows as (
    select m.* from "app_private"."messages" m where m."id" = any (messaging_messages_json_unchecked.ids)
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x
$$;
revoke execute on function "app_private"."messaging_messages_json_unchecked"(uuid[]) from public, anon, authenticated;
grant execute on function "app_private"."messaging_messages_json_unchecked"(uuid[]) to service_role;

-- Runs once a message is sent (now or when its schedule comes due): the
-- event, the notifications and the after hook.
create or replace function "app_private"."messaging_message_sent"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "app_private"."messages";
  v_conv "app_private"."conversations";
begin
  select * into v_msg from "app_private"."messages" m where m."id" = messaging_message_sent.message;
  select * into v_conv from "app_private"."conversations" c where c."id" = v_msg."conversation_id";
  perform "app_private"."index_record_mentions"(v_msg."id");
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_send"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
end;
$$;
revoke execute on function "app_private"."messaging_message_sent"(uuid) from public, anon, authenticated;

-- Whether the caller may act on a conversation: read it, send to it (the send
-- key, and membership unless anyone in the tenant may post), or moderate it.
create or replace function "app_private"."can_conversation"(conversation uuid, action text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_conv "app_private"."conversations";
begin
  select * into v_conv from "app_private"."conversations" c
  where c."id" = can_conversation.conversation
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "app_private"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end));
  if not found then
    return false;
  end if;
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    return true;
  end if;
  case can_conversation.action
    when 'read' then
      return true;
    when 'send' then
      return v_conv."archived_at" is null
        and ((coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.send'), false)
        and (v_conv."access" <> 'members' or "app_private"."is_conversation_member"(v_conv."id"))));
    when 'moderate' then
      return coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.moderate'), false);
    else
      return false;
  end case;
end;
$$;
revoke execute on function "app_private"."can_conversation"(uuid, text) from public, anon;
grant execute on function "app_private"."can_conversation"(uuid, text) to authenticated, service_role;

-- Opens a conversation. kind channel: attrs.title, attrs.access ('members'
-- for a private one, 'tenant' for one anyone in the tenant reads). kind dm or
-- group_dm: the caller and members, one conversation per member set. kind
-- subject: attrs.subjectType and attrs.subjectId, one conversation per
-- record, read by whoever reads the record. Returns the conversation.
create or replace function "app_private"."open_conversation"(tenant uuid, kind text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_users uuid[];
  v_key text;
  v_id uuid;
  v_access text;
  v_conv "app_private"."conversations";
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_conversation.tenant, 'messages.send'), false)) then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  v_users := array(
    select distinct x from unnest(coalesce(open_conversation.members, '{}') || case when auth.uid() is null then '{}'::uuid[] else array[auth.uid()] end) x
    where x is not null order by 1
  );
  if exists (
    select 1 from unnest(v_users) x
    where not coalesce(better_supabase.can_user(x, 'tenant', open_conversation.tenant, 'messages.read'), false)
  ) then
    raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
  end if;
  case open_conversation.kind
    when 'dm', 'group_dm' then
      if open_conversation.kind = 'dm' and cardinality(v_users) not in (1, 2) then
        raise exception 'a direct message has one or two people' using errcode = '22023', hint = 'MESSAGING_DM_MEMBERS';
      end if;
      if open_conversation.kind = 'group_dm' and cardinality(v_users) not between 3 and 9 then
        raise exception 'a group message has three to nine people' using errcode = '22023', hint = 'MESSAGING_GROUP_MEMBERS';
      end if;
      v_key := array_to_string(v_users, ',');
      select c."id" into v_id from "app_private"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = open_conversation.kind and c."member_key" = v_key;
      v_access := 'members';
    when 'subject' then
      if nullif(open_conversation.attrs ->> 'subjectType', '') is null or nullif(open_conversation.attrs ->> 'subjectId', '') is null then
        raise exception 'a record conversation needs attrs.subjectType and attrs.subjectId' using errcode = '22023', hint = 'MESSAGING_SUBJECT_REQUIRED';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(open_conversation.attrs ->> 'subjectType', open_conversation.attrs ->> 'subjectId', 'read'), false)) then
        raise exception 'no such record you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      -- A record with a tenant column takes conversations in its own tenant only.
      if coalesce(null::text <> open_conversation.tenant::text, false) then
        raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      select c."id" into v_id from "app_private"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = 'subject'
        and c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId';
      v_access := 'subject';
      v_users := '{}';
    when 'channel' then
      v_access := coalesce(open_conversation.attrs ->> 'access', 'members');
      if v_access not in ('members', 'tenant') then
        raise exception 'a channel''s access is members or tenant' using errcode = '22023', hint = 'MESSAGING_ACCESS_INVALID';
      end if;
    when 'inbox' then
      if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
        raise exception 'the inbox opens its own conversations' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
      end if;
      v_access := 'members';
    else
      raise exception 'kind is channel, dm, group_dm, subject or inbox' using errcode = '22023', hint = 'MESSAGING_KIND_INVALID';
  end case;
  if v_id is null then
    begin
      insert into "app_private"."conversations" ("tenant_id", "kind", "access", "subject_type", "subject_id", "title", "member_key", "created_by")
      values (open_conversation.tenant, open_conversation.kind, v_access,
        nullif(open_conversation.attrs ->> 'subjectType', ''), nullif(open_conversation.attrs ->> 'subjectId', ''),
        nullif(trim(open_conversation.attrs ->> 'title'), ''), v_key, auth.uid())
      returning "id" into v_id;
      v_created := true;
    exception when unique_violation then
      select c."id" into v_id from "app_private"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = open_conversation.kind
        and (c."member_key" = v_key or (c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId'));
    when check_violation then
      raise exception 'a conversation field has an invalid value' using errcode = '22023', hint = 'MESSAGING_CONVERSATION_INVALID';
    end;
  end if;
  select * into v_conv from "app_private"."conversations" c where c."id" = v_id;
  if v_created then
    insert into "app_private"."conversation_members" ("conversation_id", "tenant_id", "user_id", "role")
    select v_id, open_conversation.tenant, x, case when x = auth.uid() then 'owner' else 'member' end from unnest(v_users) x
    on conflict do nothing;
    null;
  end if;
  return to_jsonb(v_conv);
end;
$$;
revoke execute on function "app_private"."open_conversation"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "app_private"."open_conversation"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Adds members. A member adds others to a members-only conversation, anyone
-- who reads a tenant one joins it (users is the caller), and a moderator adds
-- anyone. Direct messages keep their members. Returns how many joined.
create or replace function "app_private"."create_conversation_members"(conversation uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "app_private"."conversations";
  v_user uuid;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "app_private"."conversations" c where c."id" = create_conversation_members.conversation;
  if not found or not "app_private"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm', 'subject') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "app_private"."can_conversation"(v_conv."id", 'moderate')
    or ("app_private"."can_conversation"(v_conv."id", 'send') and (v_conv."access" = 'members' or coalesce(create_conversation_members.users <@ array[auth.uid()], false)))
    or (v_conv."access" = 'tenant' and v_conv."archived_at" is null and coalesce(create_conversation_members.users <@ array[auth.uid()], false))) then
    raise exception 'not allowed to add members here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_user in select distinct x from unnest(create_conversation_members.users) x where x is not null loop
    if not coalesce(better_supabase.can_user(v_user, 'tenant', v_conv."tenant_id", 'messages.read'), false) then
      raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
    end if;
    insert into "app_private"."conversation_members" ("conversation_id", "tenant_id", "user_id")
    values (v_conv."id", v_conv."tenant_id", v_user)
    on conflict do nothing;
    if found then
      v_added := v_added + 1;
      null;
    end if;
  end loop;
  return v_added;
end;
$$;
revoke execute on function "app_private"."create_conversation_members"(uuid, uuid[]) from public, anon;
grant execute on function "app_private"."create_conversation_members"(uuid, uuid[]) to authenticated, service_role;

-- Removes a member: the member leaves, or a moderator or the conversation's
-- owner removes them.
create or replace function "app_private"."delete_conversation_member"(conversation uuid, member uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "app_private"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "app_private"."conversations" c where c."id" = delete_conversation_member.conversation;
  if not found or not "app_private"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or coalesce(delete_conversation_member.member = auth.uid(), false)
    or "app_private"."can_conversation"(v_conv."id", 'moderate')
    or exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to remove this member' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  delete from "app_private"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = delete_conversation_member.member;
  if not found then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."delete_conversation_member"(uuid, uuid) from public, anon;
grant execute on function "app_private"."delete_conversation_member"(uuid, uuid) to authenticated, service_role;

-- Archives a conversation (read-only from then on) or restores it: its owner
-- or a moderator.
create or replace function "app_private"."archive_conversation"(conversation uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "app_private"."conversations";
  v_was timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "app_private"."conversations" c where c."id" = archive_conversation.conversation;
  v_was := v_conv."archived_at";
  if not found or not "app_private"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "app_private"."can_conversation"(v_conv."id", 'moderate')
    or coalesce(v_conv."created_by" = auth.uid(), false)
    or exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to archive this conversation' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "app_private"."conversations" c
  set "archived_at" = case when archive_conversation.archived then coalesce(c."archived_at", now()) end, "updated_at" = now()
  where c."id" = v_conv."id"
  returning * into v_conv;
  if archive_conversation.archived then
    null;
  elsif v_was is not null then
    null;
  end if;
  return archive_conversation.archived;
end;
$$;
revoke execute on function "app_private"."archive_conversation"(uuid, boolean) from public, anon;
grant execute on function "app_private"."archive_conversation"(uuid, boolean) to authenticated, service_role;

-- The caller's conversations, latest message first: those they are a member
-- of, with kinds when given. Each has unread, the caller's unread top-level
-- messages, and mentions, how many of those mention them.
create or replace function "app_private"."list_conversations"(tenant uuid, kinds text[] default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(
    to_jsonb(c) || jsonb_build_object(
      'unread', u.unread,
      'mentions', u.mentions,
      'lastReadAt', k."last_read_at",
      'notify', k."notify"
    ) order by c."last_message_at" desc nulls last, c."id"), '[]'::jsonb)
  from (
    select c.* from "app_private"."conversations" c
    join "app_private"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
    where c."tenant_id" = list_conversations.tenant
      and (list_conversations.kinds is null or c."kind" = any (list_conversations.kinds))
    order by c."last_message_at" desc nulls last, c."id"
    limit least(greatest(coalesce(list_conversations.max_rows, 100), 1), 500)
  ) c
  join "app_private"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "app_private"."messages" m
    where m."conversation_id" = c."id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
$$;
revoke execute on function "app_private"."list_conversations"(uuid, text[], integer) from public, anon;
grant execute on function "app_private"."list_conversations"(uuid, text[], integer) to authenticated, service_role;

-- The caller's conversations as a keyset page (ADR 1077), latest message
-- first. filters is { kind (a value or a list; every kind but inbox when
-- left out), search (title), sort (lastMessageAt, createdAt, title),
-- direction, facet (kind), count, limit, after, paged, total,
-- totalCap }. Each row carries unread and mentions as list_conversations does.
create or replace function "app_private"."page_conversations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_conversations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'MESSAGING_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'createdAt', 'title') then
    raise exception 'sort is one of lastMessageAt, createdAt, title' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(coalesce(x."title", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."title", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."title", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."title", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."title", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."title", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_conversations"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_conversations"(uuid, jsonb) to authenticated, service_role;

-- One conversation the caller is a member of, as list_conversations returns it, or null.
create or replace function "app_private"."get_conversation_summary"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(c) || jsonb_build_object(
      'unread', (select count(*) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "app_private"."messages" m, "app_private"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "app_private"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "app_private"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
    )
  from "app_private"."conversations" c
  where c."id" = get_conversation_summary.conversation
    and exists (select 1 from "app_private"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
$$;
revoke execute on function "app_private"."get_conversation_summary"(uuid) from public, anon;
grant execute on function "app_private"."get_conversation_summary"(uuid) to authenticated, service_role;

-- Unread top-level messages and mentions per member conversation of the
-- caller in a tenant: { conversationId: { unread, mentions } }, for badges.
create or replace function "app_private"."unread_counts"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(k."conversation_id"::text, jsonb_build_object('unread', u.unread, 'mentions', u.mentions)), '{}'::jsonb)
  from "app_private"."conversation_members" k
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "app_private"."messages" m
    where m."conversation_id" = k."conversation_id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
  where k."user_id" = auth.uid()
    and k."tenant_id" = unread_counts.tenant
    and u.unread > 0
$$;
revoke execute on function "app_private"."unread_counts"(uuid) from public, anon;
grant execute on function "app_private"."unread_counts"(uuid) to authenticated, service_role;

-- Marks a conversation (thread null) or a thread read up to read_at, default
-- now. A member's conversation marker lives on their member row; everyone
-- else's, and every thread marker, in thread_reads. Markers only move forward.
create or replace function "app_private"."mark_read"(conversation uuid, thread uuid default null, read_at timestamptz default null)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_at timestamptz := least(coalesce(mark_read.read_at, now()), now());
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'sign in to mark messages read' using errcode = '42501', hint = 'MESSAGING_SIGNED_OUT';
  end if;
  select c."tenant_id" into v_tenant from "app_private"."conversations" c where c."id" = mark_read.conversation;
  if v_tenant is null or not "app_private"."can_conversation"(mark_read.conversation, 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if mark_read.thread is null then
    update "app_private"."conversation_members" k set "last_read_at" = greatest(coalesce(k."last_read_at", v_at), v_at)
    where k."conversation_id" = mark_read.conversation and k."user_id" = auth.uid();
    if found then
      return v_at;
    end if;
  elsif not exists (select 1 from "app_private"."messages" m where m."id" = mark_read.thread and m."conversation_id" = mark_read.conversation and m."thread_id" is null) then
    raise exception 'no such thread in this conversation' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  insert into "app_private"."thread_reads" ("tenant_id", "user_id", "conversation_id", "thread_id", "last_read_at")
  values (v_tenant, auth.uid(), mark_read.conversation, mark_read.thread, v_at)
  on conflict ("user_id", "conversation_id", "thread_id")
  do update set "last_read_at" = greatest("app_private"."thread_reads"."last_read_at", excluded."last_read_at");
  return v_at;
end;
$$;
revoke execute on function "app_private"."mark_read"(uuid, uuid, timestamptz) from public, anon;
grant execute on function "app_private"."mark_read"(uuid, uuid, timestamptz) to authenticated, service_role;

-- Where user (default the caller) has read a conversation to: the member
-- marker, else the thread_reads one. For counters such as record_summary.
create or replace function "app_private"."conversation_read_at"(conversation uuid, member uuid default null)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    (select k."last_read_at" from "app_private"."conversation_members" k where k."conversation_id" = conversation_read_at.conversation and k."user_id" = coalesce(conversation_read_at.member, auth.uid())),
    (select r."last_read_at" from "app_private"."thread_reads" r where r."conversation_id" = conversation_read_at.conversation and r."user_id" = coalesce(conversation_read_at.member, auth.uid()) and r."thread_id" is null)
  )
$$;
revoke execute on function "app_private"."conversation_read_at"(uuid, uuid) from public, anon;
grant execute on function "app_private"."conversation_read_at"(uuid, uuid) to authenticated, service_role;

-- Sets how a member hears of a conversation: all, mentions or none.
create or replace function "app_private"."set_conversation_notify"(conversation uuid, level text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if set_conversation_notify.level not in ('all', 'mentions', 'none') then
    raise exception 'level is all, mentions or none' using errcode = '22023', hint = 'MESSAGING_NOTIFY_INVALID';
  end if;
  update "app_private"."conversation_members" k set "notify" = set_conversation_notify.level
  where k."conversation_id" = set_conversation_notify.conversation and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "app_private"."set_conversation_notify"(uuid, text) from public, anon;
grant execute on function "app_private"."set_conversation_notify"(uuid, text) to authenticated, service_role;

-- Broadcasts that the caller is typing (or stopped) on the conversation's
-- private topic, for clients that don't send the broadcast themselves. The
-- service names who types in actor (a bot's name), default 'bot'.

create or replace function "app_private"."set_typing"(conversation uuid, typing boolean default true, actor text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_who text;
begin
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_who := coalesce(set_typing.actor, 'bot');
  elsif auth.uid() is null or not "app_private"."can_conversation"(set_typing.conversation, 'send') then
    return false;
  else
    v_who := auth.uid()::text;
  end if;
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is null then
    return false;
  end if;
  perform realtime.send(
    jsonb_build_object('conversationId', set_typing.conversation, 'userId', v_who, 'typing', coalesce(set_typing.typing, true)),
    'typing',
    'messages:' || set_typing.conversation::text,
    true
  );
  return true;
end;
$$;
revoke execute on function "app_private"."set_typing"(uuid, boolean, text) from public, anon;
grant execute on function "app_private"."set_typing"(uuid, boolean, text) to authenticated, service_role;


-- The mentions in a body: @[Name](user:<id>) or @[Name](<id>) users,
-- @[Name](subject:<type>/<id>) records, and @channel or @here.
create or replace function "app_private"."parse_mentions"(body text)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object(
    'users', coalesce((
      select jsonb_agg(distinct lower(m[1]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\((?:user:)?([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\)', 'gi') m
    ), '[]'::jsonb),
    'subjects', coalesce((
      select jsonb_agg(distinct jsonb_build_object('type', m[1], 'id', m[2]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\(subject:([a-z][a-z0-9_-]{0,62})/([^)\s]{1,200})\)', 'g') m
    ), '[]'::jsonb),
    'scope', case
      when parse_mentions.body ~ '(^|[^\w@])@channel\M' then 'channel'
      when parse_mentions.body ~ '(^|[^\w@])@here\M' then 'here'
    end
  )
$$;
revoke execute on function "app_private"."parse_mentions"(text) from public, anon;
grant execute on function "app_private"."parse_mentions"(text) to authenticated, service_role;

-- Whether a file anchor has a valid shape: an attachmentId, and optionally a
-- page from 1, a region as fractions of the page or frame (x, y, width,
-- height, inside 0 to 1), and a time span in seconds (start from 0, end
-- after start).
create or replace function "app_private"."messaging_file_anchor_valid"(anchor jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    jsonb_typeof(anchor) = 'object'
    and anchor ->> 'kind' = 'file'
    and coalesce(anchor ->> 'attachmentId', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    and (anchor -> 'page' is null
      or (jsonb_typeof(anchor -> 'page') = 'number' and (anchor ->> 'page')::numeric >= 1
        and (anchor ->> 'page')::numeric = trunc((anchor ->> 'page')::numeric)))
    and (anchor -> 'region' is null
      or (jsonb_typeof(anchor -> 'region') = 'object'
        and jsonb_typeof(anchor -> 'region' -> 'x') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'y') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'width') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'height') = 'number'
        and (anchor -> 'region' ->> 'x')::numeric >= 0
        and (anchor -> 'region' ->> 'y')::numeric >= 0
        and (anchor -> 'region' ->> 'width')::numeric > 0
        and (anchor -> 'region' ->> 'height')::numeric > 0
        and (anchor -> 'region' ->> 'x')::numeric + (anchor -> 'region' ->> 'width')::numeric <= 1
        and (anchor -> 'region' ->> 'y')::numeric + (anchor -> 'region' ->> 'height')::numeric <= 1))
    and (anchor -> 'start' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and (anchor ->> 'start')::numeric >= 0))
    and (anchor -> 'end' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and jsonb_typeof(anchor -> 'end') = 'number'
        and (anchor ->> 'end')::numeric > (anchor ->> 'start')::numeric)),
    false)
$$;
revoke execute on function "app_private"."messaging_file_anchor_valid"(jsonb) from public, anon;
grant execute on function "app_private"."messaging_file_anchor_valid"(jsonb) to authenticated, service_role;

-- Stores the records a sent message mentions, at most 20 of registered
-- subject types, in place of the ones stored before. A deleted or unsent
-- message keeps none.
create or replace function "app_private"."index_record_mentions"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "app_private"."message_record_mentions" x where x."message_id" = index_record_mentions.message;
  insert into "app_private"."message_record_mentions" ("tenant_id", "message_id", "conversation_id", "subject_type", "subject_id", "created_at")
  select m."tenant_id", m."id", m."conversation_id", r.subject_type, r.subject_id, m."sent_at"
  from "app_private"."messages" m
  cross join lateral (
    select s ->> 'type' as subject_type, s ->> 'id' as subject_id
    from jsonb_array_elements("app_private"."parse_mentions"(m."body") -> 'subjects') s
    where s ->> 'type' = any ("better_supabase"."subject_types"())
    limit 20
  ) r
  where m."id" = index_record_mentions.message
    and m."sent_at" is not null and m."archived_at" is null
  on conflict do nothing;
end;
$$;
revoke execute on function "app_private"."index_record_mentions"(uuid) from public, anon, authenticated;

-- The sent messages that mention a record, newest first: before
-- (before, before_id) when given. Each item has the message and its
-- conversation's id, kind, title and record. Runs as the caller, so it lists
-- the messages they read, and nothing when they can't read the record.
create or replace function "app_private"."list_record_mentions"(subject_type text, subject_id text, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select case when not coalesce("better_supabase"."can_subject"(list_record_mentions.subject_type, list_record_mentions.subject_id, 'read'), false)
    then '[]'::jsonb
    else coalesce((
      with p as materialized (
        select x."message_id" as message, x."conversation_id" as conversation, x."created_at" as created_at
        from "app_private"."message_record_mentions" x
        where x."subject_type" = list_record_mentions.subject_type and x."subject_id" = list_record_mentions.subject_id
          and (list_record_mentions.before is null
            or (x."created_at", x."message_id") < (list_record_mentions.before, coalesce(list_record_mentions.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
        order by x."created_at" desc, x."message_id" desc
        limit least(greatest(coalesce(list_record_mentions.max_rows, 20), 1), 100)
      ),
      j as materialized (
        select e.row from jsonb_array_elements("app_private"."messaging_messages_json"(array(select p.message from p))) e(row)
      )
      select jsonb_agg(jsonb_build_object(
        'message', j.row,
        'conversation', jsonb_build_object('id', c."id", 'kind', c."kind", 'title', c."title", 'subject_type', c."subject_type", 'subject_id', c."subject_id")
      ) order by p.created_at desc, p.message desc)
      from p
      join "app_private"."conversations" c on c."id" = p.conversation
      left join j on (j.row ->> 'id')::uuid = p.message
    ), '[]'::jsonb)
  end
$$;
revoke execute on function "app_private"."list_record_mentions"(text, text, timestamptz, uuid, integer) from public, anon;
grant execute on function "app_private"."list_record_mentions"(text, text, timestamptz, uuid, integer) to authenticated, service_role;

-- Sends a message. attrs: parentId (a reply), document (rich text next to
-- body as plain text), anchor (where on the record a top-level message
-- points, such as a text range), mentions (user ids, merged with the body's
-- markup), broadcast (a reply also shown in the conversation), scheduledFor (sends
-- later) and fields (the extra columns). attachments: ids of files the caller
-- uploaded to the conversation. Returns the message.
create or replace function "app_private"."send_message"(conversation uuid, body text, attrs jsonb default '{}', attachments uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "app_private"."conversations";
  v_id uuid;
  v_parent uuid := nullif(send_message.attrs ->> 'parentId', '')::uuid;
  v_root uuid;
  v_parsed jsonb := "app_private"."parse_mentions"(send_message.body);
  v_mentions uuid[];
  v_scheduled timestamptz := nullif(send_message.attrs ->> 'scheduledFor', '')::timestamptz;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "app_private"."conversations" c where c."id" = send_message.conversation;
  if not found or not "app_private"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."access" = 'tenant' and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and v_conv."archived_at" is null
    and coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.send'), false) then
    perform "app_private"."create_conversation_members"(v_conv."id", array[auth.uid()]);
  end if;
  if not "app_private"."can_conversation"(v_conv."id", 'send') then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if nullif(trim(coalesce(send_message.body, '')), '') is null and cardinality(coalesce(send_message.attachments, '{}')) = 0 then
    raise exception 'a message needs a body or a file' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  if v_parent is not null then
    select m."thread_id" into v_root from "app_private"."messages" m
    where m."id" = v_parent and m."conversation_id" = v_conv."id"
      and m."sent_at" is not null and m."archived_at" is null;
    if not found then
      raise exception 'reply to a sent message in the same conversation' using errcode = '22023', hint = 'MESSAGING_PARENT_INVALID';
    end if;
    -- One level of threads: a reply to a reply joins the root's thread.
    v_parent := coalesce(v_root, v_parent);
  end if;
  if v_parent is null and send_message.attrs -> 'anchor' ->> 'kind' = 'file' then
    if not "app_private"."messaging_file_anchor_valid"(send_message.attrs -> 'anchor') then
      raise exception 'a file anchor needs an attachmentId, a page from 1, a region inside 0 to 1 and a time span from 0' using errcode = '22023', hint = 'MESSAGING_ANCHOR_INVALID';
    end if;
    raise exception 'install the attachments block to anchor a message to a file' using errcode = '22023', hint = 'MESSAGING_ATTACHMENTS_UNAVAILABLE';
  end if;
  if v_scheduled is not null and v_scheduled <= now() then
    v_scheduled := null;
  end if;
  v_mentions := array(
    select distinct x from (
      select (jsonb_array_elements_text(coalesce(send_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
      union
      select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
    ) s
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_send"(uuid, text, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::jsonb)', v_hook::oid::regproc)
        using send_message.conversation, send_message.body, send_message.attrs;
    end if;
  end;
  begin
    insert into "app_private"."messages" ("tenant_id", "conversation_id", "parent_id", "thread_id", "author_id", "author_kind", "author_name", "body", "document", "anchor",
      "mentions", "mention_scope", "broadcast", "scheduled_at", "sent_at")
    values (v_conv."tenant_id", v_conv."id", v_parent, case when v_parent is null then null else coalesce(v_root, v_parent) end,
      auth.uid(), case
      when send_message.attrs -> 'actor' ->> 'kind' ~ '^[a-z][a-z_-]{0,31}$' then send_message.attrs -> 'actor' ->> 'kind'
      when auth.jwt() -> 'act' ->> 'kind' = 'agent' then 'agent'
      when auth.role() = 'service_role' then 'service'
      when auth.uid() is null then 'system'
      else 'user' end, left(coalesce(nullif(send_message.attrs -> 'actor' ->> 'name', ''), auth.jwt() -> 'act' ->> 'name'), 120), coalesce(send_message.body, ''), send_message.attrs -> 'document',
      case when v_parent is null then send_message.attrs -> 'anchor' end, v_mentions,
      case when v_conv."access" = 'subject' then null else v_parsed ->> 'scope' end,
      v_parent is not null and coalesce((send_message.attrs ->> 'broadcast')::boolean, false),
      v_scheduled, case when v_scheduled is null then now() end)
    returning "id" into v_id;
  exception when check_violation or invalid_text_representation or datetime_field_overflow then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if cardinality(coalesce(send_message.attachments, '{}')) > 0 then
    raise exception 'install the attachments block to send files' using errcode = '22023', hint = 'MESSAGING_ATTACHMENTS_UNAVAILABLE';
  end if;
  if v_scheduled is null then
    perform "app_private"."messaging_message_sent"(v_id);
  else
    null;
  end if;
  return "app_private"."messaging_messages_json"(array[v_id]) -> 0;
end;
$$;
revoke execute on function "app_private"."send_message"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "app_private"."send_message"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Sends the scheduled messages that are due, oldest first, at most max_rows.
-- The jobs queue (options.scheduleQueue) or a cron calls it as the service
-- role. Returns how many it sent.
create or replace function "app_private"."publish_due_messages"(max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_sent integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'publish_due_messages runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_id in
    select m."id" from "app_private"."messages" m
    where m."sent_at" is null and m."archived_at" is null and m."scheduled_at" <= now()
    order by m."scheduled_at", m."id"
    limit least(greatest(coalesce(publish_due_messages.max_rows, 100), 1), 1000)
    for update skip locked
  loop
    update "app_private"."messages" m set "sent_at" = now() where m."id" = v_id;
    perform "app_private"."messaging_message_sent"(v_id);
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
end;
$$;
revoke execute on function "app_private"."publish_due_messages"(integer) from public, anon, authenticated;
grant execute on function "app_private"."publish_due_messages"(integer) to service_role;

-- Edits the caller's own message; the old body goes to
-- message_edits. attrs: document (null removes it), mentions, fields.
create or replace function "app_private"."edit_message"(message uuid, body text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "app_private"."messages";
  v_parsed jsonb := "app_private"."parse_mentions"(edit_message.body);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "app_private"."messages" m
  where m."id" = edit_message.message and m."author_id" = auth.uid() and m."archived_at" is null
    and "app_private"."can_conversation"(m."conversation_id", 'read');
  if not found then
    raise exception 'no message of yours has this id' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_msg."sent_at" is not null and not (true) then
    raise exception 'this message can no longer be edited' using errcode = '55000', hint = 'MESSAGING_EDIT_CLOSED';
  end if;
  if nullif(trim(coalesce(edit_message.body, '')), '') is null then
    raise exception 'a message needs a body' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_edit"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using edit_message.message, edit_message.body;
    end if;
  end;
  insert into "app_private"."message_edits" ("tenant_id", "message_id", "body", "document", "edited_by")
  values (v_msg."tenant_id", v_msg."id", v_msg."body", v_msg."document", auth.uid());
  begin
    update "app_private"."messages" m set
      "body" = edit_message.body,
      "document" = case when edit_message.attrs ? 'document' then edit_message.attrs -> 'document' else m."document" end,
      "mentions" = array(
        select distinct x from (
          select (jsonb_array_elements_text(coalesce(edit_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
          union
          select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
        ) s
      ),
      "edited_at" = now()
    where m."id" = v_msg."id"
    returning * into v_msg;
  exception when check_violation or invalid_text_representation then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if v_msg."sent_at" is not null then
    perform "app_private"."index_record_mentions"(v_msg."id");
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_edit"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
  return "app_private"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "app_private"."edit_message"(uuid, text, jsonb) from public, anon;
grant execute on function "app_private"."edit_message"(uuid, text, jsonb) to authenticated, service_role;

-- Deletes a message: its author or a moderator. It stays as a placeholder
-- (empty body, archived_at) so its thread keeps its place, and its files go.
create or replace function "app_private"."delete_message"(message uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "app_private"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "app_private"."messages" m
  where m."id" = delete_message.message and m."archived_at" is null
    and "app_private"."can_conversation"(m."conversation_id", 'read');
  if not found then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_msg."author_id" = auth.uid(), false) or "app_private"."can_conversation"(v_msg."conversation_id", 'moderate')) then
    raise exception 'not allowed to delete this message' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "app_private"."messages" m set "body" = '', "document" = null, "mentions" = '{}', "mention_scope" = null,
    "pinned_at" = null, "pinned_by" = null, "archived_at" = now()
  where m."id" = v_msg."id"
  returning * into v_msg;
  delete from "app_private"."message_edits" x where x."message_id" = v_msg."id";
  delete from "app_private"."message_record_mentions" x where x."message_id" = v_msg."id";
  if v_msg."sent_at" is not null then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "app_private"."delete_message"(uuid) from public, anon;
grant execute on function "app_private"."delete_message"(uuid) to authenticated, service_role;

-- Pins or unpins a message: anyone who may send to the conversation.
create or replace function "app_private"."pin_message"(message uuid, pinned boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "app_private"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "app_private"."messages" m
  where m."id" = pin_message.message and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "app_private"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such message you can pin' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "app_private"."messages" m
  set "pinned_at" = case when pin_message.pinned then coalesce(m."pinned_at", now()) end,
    "pinned_by" = case when pin_message.pinned then coalesce(m."pinned_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  null;
  return "app_private"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "app_private"."pin_message"(uuid, boolean) from public, anon;
grant execute on function "app_private"."pin_message"(uuid, boolean) to authenticated, service_role;

-- Resolves a thread (its root message) or opens it again: the root's author,
-- or anyone who may send to the conversation.
create or replace function "app_private"."resolve_message"(message uuid, resolved boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "app_private"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "app_private"."messages" m
  where m."id" = resolve_message.message and m."thread_id" is null and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "app_private"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such thread you can resolve' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "app_private"."messages" m
  set "resolved_at" = case when resolve_message.resolved then coalesce(m."resolved_at", now()) end,
    "resolved_by" = case when resolve_message.resolved then coalesce(m."resolved_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  null;
  return "app_private"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "app_private"."resolve_message"(uuid, boolean) from public, anon;
grant execute on function "app_private"."resolve_message"(uuid, boolean) to authenticated, service_role;

-- A page of a conversation's top-level messages (and replies sent to it too),
-- oldest first: the newest max_rows before (before, before_id), or with
-- after, the oldest after (after, after_id). Scheduled messages show to their
-- author only, after the sent ones.
create or replace function "app_private"."list_messages"(conversation uuid, after timestamptz default null, after_id uuid default null, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "app_private"."messaging_messages_json"(array(
    select p."id" from (
      select m."id" from "app_private"."messages" m
      where m."conversation_id" = list_messages.conversation
        and (m."thread_id" is null or m."broadcast")
        and m."sent_at" is not null
        and (list_messages.after is null
          or (m."sent_at", m."id") > (list_messages.after, coalesce(list_messages.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
        and (list_messages.before is null
          or (m."sent_at", m."id") < (list_messages.before, coalesce(list_messages.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
      order by
        case when list_messages.after is null then m."sent_at" end desc,
        case when list_messages.after is null then m."id" end desc,
        m."sent_at", m."id"
      limit least(greatest(coalesce(list_messages.max_rows, 50), 1), 200)
    ) p
    union all
    select m."id" from "app_private"."messages" m
    where m."conversation_id" = list_messages.conversation
      and m."sent_at" is null and m."archived_at" is null
      and m."author_id" = auth.uid()
      and list_messages.after is null and list_messages.before is null
  ))
$$;
revoke execute on function "app_private"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "app_private"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- A thread's replies, oldest first, after (after, after_id) when given.
create or replace function "app_private"."list_replies"(message uuid, after timestamptz default null, after_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "app_private"."messaging_messages_json"(array(
    select m."id" from "app_private"."messages" m
    where m."thread_id" = list_replies.message
      and (m."sent_at" is not null or m."author_id" = auth.uid())
      and (list_replies.after is null
        or (m."sent_at", m."id") > (list_replies.after, coalesce(list_replies.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by m."sent_at" nulls last, m."id"
    limit least(greatest(coalesce(list_replies.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "app_private"."list_replies"(uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "app_private"."list_replies"(uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The top-level messages anchored to a file, oldest first: the comments on
-- its pages, regions and moments. Only the conversations the caller can read.
create or replace function "app_private"."list_file_anchors"(attachment uuid, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "app_private"."messaging_messages_json"(array(
    select m."id" from "app_private"."messages" m
    where m."anchor" ->> 'kind' = 'file'
      and m."anchor" ->> 'attachmentId' = list_file_anchors.attachment::text
      and m."sent_at" is not null and m."archived_at" is null
    order by m."sent_at", m."id"
    limit least(greatest(coalesce(list_file_anchors.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "app_private"."list_file_anchors"(uuid, integer) from public, anon;
grant execute on function "app_private"."list_file_anchors"(uuid, integer) to authenticated, service_role;

-- One message the caller can read, or null: for a Realtime ping's id.
create or replace function "app_private"."get_message"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "app_private"."messaging_messages_json"(array[get_message.message]) -> 0
$$;
revoke execute on function "app_private"."get_message"(uuid) from public, anon;
grant execute on function "app_private"."get_message"(uuid) to authenticated, service_role;

-- A message's earlier versions, newest first.
create or replace function "app_private"."list_message_edits"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x."edited_at" desc), '[]'::jsonb)
  from "app_private"."message_edits" x where x."message_id" = list_message_edits.message
$$;
revoke execute on function "app_private"."list_message_edits"(uuid) from public, anon;
grant execute on function "app_private"."list_message_edits"(uuid) to authenticated, service_role;

-- Pinned messages of a conversation, latest pin first.
create or replace function "app_private"."list_pinned_messages"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "app_private"."messaging_messages_json"(array(
    select m."id" from "app_private"."messages" m
    where m."conversation_id" = list_pinned_messages.conversation and m."pinned_at" is not null
    order by m."pinned_at" desc limit 100
  ))
$$;
revoke execute on function "app_private"."list_pinned_messages"(uuid) from public, anon;
grant execute on function "app_private"."list_pinned_messages"(uuid) to authenticated, service_role;


-- The summary of a thread (by its root message) or of a conversation's
-- top-level messages (thread null), or null. stale is true once a message in
-- scope was sent after through_at, or edited or deleted after the summary was
-- saved. Notes never count. Runs as the caller, so it shows only summaries of
-- conversations they read.
create or replace function "app_private"."thread_summary"(conversation uuid default null, thread uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(s) || jsonb_build_object(
    'stale', exists (
      select 1 from "app_private"."messages" m
      where m."conversation_id" = s."conversation_id"
        and m."kind" = 'message' and m."sent_at" is not null
        and case when s."thread_id" is null then m."thread_id" is null
          else m."id" = s."thread_id" or m."thread_id" = s."thread_id" end
        and (m."sent_at" > s."through_at"
          or m."edited_at" > s."updated_at"
          or m."archived_at" > s."updated_at")
    )
  )
  from "app_private"."thread_summaries" s
  where s."conversation_id" = coalesce(thread_summary.conversation,
      (select m."conversation_id" from "app_private"."messages" m where m."id" = thread_summary.thread))
    and s."thread_id" is not distinct from thread_summary.thread
$$;
revoke execute on function "app_private"."thread_summary"(uuid, uuid) from public, anon;
grant execute on function "app_private"."thread_summary"(uuid, uuid) to authenticated, service_role;

-- Saves the summary of a thread (by its sent root message) or of a
-- conversation (thread null), in place of the one saved before. attrs: model,
-- messageCount and throughAt (when the newest summarized message was sent).
-- The service role calls it after the app read the messages as the user.
-- Returns the summary as thread_summary does.
create or replace function "app_private"."upsert_thread_summary"(conversation uuid, thread uuid, summary text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conversation uuid;
  v_tenant uuid;
  v_count integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'upsert_thread_summary runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if upsert_thread_summary.thread is null then
    select c."id", c."tenant_id" into v_conversation, v_tenant
    from "app_private"."conversations" c where c."id" = upsert_thread_summary.conversation;
  else
    select m."conversation_id", m."tenant_id" into v_conversation, v_tenant
    from "app_private"."messages" m
    where m."id" = upsert_thread_summary.thread and m."thread_id" is null and m."sent_at" is not null
      and (upsert_thread_summary.conversation is null or m."conversation_id" = upsert_thread_summary.conversation);
  end if;
  if v_conversation is null then
    raise exception 'no such conversation or thread root' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  begin
    v_count := coalesce((upsert_thread_summary.attrs ->> 'messageCount')::integer, 0);
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_count := -1;
  end;
  if char_length(btrim(coalesce(upsert_thread_summary.summary, ''))) not between 1 and 20000
    or char_length(upsert_thread_summary.attrs ->> 'model') > 200
    or v_count < 0
    or upsert_thread_summary.attrs ->> 'throughAt' is null then
    raise exception 'a summary needs 1 to 20000 characters, a message count and throughAt' using errcode = '22023', hint = 'MESSAGING_SUMMARY_INVALID';
  end if;
  insert into "app_private"."thread_summaries" ("tenant_id", "conversation_id", "thread_id", "summary", "model", "message_count", "through_at")
  values (v_tenant, v_conversation, upsert_thread_summary.thread, btrim(upsert_thread_summary.summary),
    upsert_thread_summary.attrs ->> 'model', v_count, (upsert_thread_summary.attrs ->> 'throughAt')::timestamptz)
  on conflict ("conversation_id", "thread_id") do update
  set "summary" = excluded."summary",
    "model" = excluded."model",
    "message_count" = excluded."message_count",
    "through_at" = excluded."through_at",
    "updated_at" = now();
  return "app_private"."thread_summary"(v_conversation, upsert_thread_summary.thread);
end;
$$;
revoke execute on function "app_private"."upsert_thread_summary"(uuid, uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "app_private"."upsert_thread_summary"(uuid, uuid, text, jsonb) to service_role;



-- Whether the caller reads conversation `id` (text, from a topic name).
create or replace function "app_private"."conversation_topic_allowed"(id text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when conversation_topic_allowed.id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then exists (select 1 from "app_private"."conversations" c where c."id" = conversation_topic_allowed.id::uuid)
    else false
  end
$$;
revoke execute on function "app_private"."conversation_topic_allowed"(text) from public, anon;
grant execute on function "app_private"."conversation_topic_allowed"(text) to authenticated, service_role;

create or replace function "app_private"."messaging_message_broadcast"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is not null and new."sent_at" is not null then
    perform realtime.send(
      jsonb_build_object('conversationId', new."conversation_id", 'messageId', new."id", 'threadId', new."thread_id"),
      case when tg_op = 'INSERT' or old."sent_at" is null then 'message' when new."archived_at" is not null then 'message_deleted' else 'message_updated' end,
      'messages:' || new."conversation_id"::text,
      true
    );
  end if;
  return null;
end;
$$;
revoke execute on function "app_private"."messaging_message_broadcast"() from public, anon, authenticated;
create trigger "bsb_messaging_message_broadcast" after insert or update on "app_private"."messages"
  for each row execute function "app_private"."messaging_message_broadcast"();

create policy bsb_messaging_receive on realtime.messages
  for select to authenticated
  using (realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "app_private"."conversation_topic_allowed"(substr((select realtime.topic()), 10)));
create policy bsb_messaging_broadcast on realtime.messages
  for insert to authenticated
  with check ((realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "app_private"."conversation_topic_allowed"(substr((select realtime.topic()), 10))) and (select better_supabase.actor_may_write()));

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."conversations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("app_private"."conversations"."tenant_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "app_private"."conversations"."access"
      when 'tenant' then true
      when 'members' then "app_private"."is_conversation_member"("app_private"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("app_private"."conversations"."subject_type", "app_private"."conversations"."subject_id", 'read'), false)
      else false
    end))
  );
create policy bsb_tenant_scope_insert on "app_private"."conversations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."conversations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."conversations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."conversation_members" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid())
  or exists (select 1 from "app_private"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."conversation_members" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."conversation_members" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."conversation_members" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."messages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "app_private"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."messages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."messages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."messages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."message_edits" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "app_private"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."message_edits" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."message_edits" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."message_edits" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."thread_reads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "app_private"."thread_reads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."thread_reads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."thread_reads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."message_record_mentions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "app_private"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."message_record_mentions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."message_record_mentions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."message_record_mentions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."thread_summaries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "app_private"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."thread_summaries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."thread_summaries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."thread_summaries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "conversation_members_tenant_idx" on "app_private"."conversation_members" ("tenant_id");
create index "messages_tenant_idx" on "app_private"."messages" ("tenant_id");
create index "message_edits_tenant_idx" on "app_private"."message_edits" ("tenant_id");
create index "thread_reads_tenant_idx" on "app_private"."thread_reads" ("tenant_id");
create index "message_record_mentions_tenant_idx" on "app_private"."message_record_mentions" ("tenant_id");
create index "thread_summaries_tenant_idx" on "app_private"."thread_summaries" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."conversations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."thread_summaries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block-data messaging
-- @bsb-hash sha256:0e83164dcae527ea8ccd68b098e66804716ec959ac685c126b9100c721b4a768
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('messaging', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block messaging@2 managed
-- @bsb-hash sha256:1eb43562a537e3a672e28d9b4f732e62bc1d70f66aca878546d71548f1e6ecde
-- Conversations and messages shared by channels, record discussions and the inbox: channels, direct and group messages, one conversation per record, members with read markers and notification levels, threads, mentions, edits with history, pins, resolved threads, scheduled sends, files and reactions. Members, the tenant or the record's readers read a conversation; Realtime pings carry ids only.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Messaging: conversations (channels, direct and group messages, one per
-- record, the inbox's) with members, messages with threads, mentions, edits,
-- pins and resolution, scheduled sends and read markers. Writes go through
-- the functions; Realtime pings carry ids only.

create table "better_supabase"."conversations" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "kind" text not null constraint bsb_conversations_kind_check check ("kind" in ('channel', 'dm', 'group_dm', 'subject', 'inbox')),
  "access" text not null default 'members' constraint bsb_conversations_access_check check ("access" in ('members', 'tenant', 'subject')),
  "subject_type" text,
  "subject_id" text,
  "title" text constraint bsb_conversations_title_check check ("title" is null or length("title") >= 1 and length("title") <= 200),
  "member_key" text,
  "created_by" uuid,
  "last_message_at" timestamptz,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_conversations_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_conversations_check1 check ("access" <> 'subject' or "subject_type" is not null)
);
create unique index messaging_conversations_subject_idx on "better_supabase"."conversations" ("tenant_id", "subject_type", "subject_id") where "kind" = 'subject';
create index messaging_conversations_subject_lookup_idx on "better_supabase"."conversations" ("subject_type", "subject_id") where "kind" = 'subject';
create unique index messaging_conversations_member_key_idx on "better_supabase"."conversations" ("tenant_id", "kind", "member_key") where "member_key" is not null;
create index messaging_conversations_list_idx on "better_supabase"."conversations" ("tenant_id", "last_message_at" desc nulls last, "id");
alter table "better_supabase"."conversations" enable row level security;
revoke all on "better_supabase"."conversations" from public, anon, authenticated;
grant select on "better_supabase"."conversations" to authenticated;
grant all on "better_supabase"."conversations" to service_role;

create table "better_supabase"."conversation_members" (
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "role" text not null default 'member' constraint bsb_conversation_members_role_check check ("role" in ('owner', 'member')),
  "notify" text not null default 'all' constraint bsb_conversation_members_notify_check check ("notify" in ('all', 'mentions', 'none')),
  "last_read_at" timestamptz,
  "joined_at" timestamptz not null default now(),
  primary key ("conversation_id", "user_id")
);
create index messaging_members_user_idx on "better_supabase"."conversation_members" ("user_id", "tenant_id");
alter table "better_supabase"."conversation_members" enable row level security;
revoke all on "better_supabase"."conversation_members" from public, anon, authenticated;
grant select on "better_supabase"."conversation_members" to authenticated;
grant all on "better_supabase"."conversation_members" to service_role;

-- Membership for the conversation policy. It runs as its owner, because the
-- members policy reads conversations and would call it again.
create or replace function "better_supabase"."is_conversation_member"(conversation uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."conversation_members" m
    where m."conversation_id" = is_conversation_member.conversation and m."user_id" = auth.uid()
  )
$$;
revoke execute on function "better_supabase"."is_conversation_member"(uuid) from public, anon;
grant execute on function "better_supabase"."is_conversation_member"(uuid) to authenticated, service_role;
create policy bsb_conversations_read on "better_supabase"."conversations"
  for select to authenticated
  using (("better_supabase"."conversations"."tenant_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "better_supabase"."conversations"."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"("better_supabase"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("better_supabase"."conversations"."subject_type", "better_supabase"."conversations"."subject_id", 'read'), false)
      else false
    end));
create policy bsb_conversation_members_read on "better_supabase"."conversation_members"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  or exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

create table "better_supabase"."messages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "parent_id" uuid references "better_supabase"."messages" ("id") on delete set null,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "author_id" uuid,
  "author_kind" text,
  "author_name" text,
  "kind" text not null default 'message' constraint bsb_messages_kind_check check ("kind" in ('message', 'note')),
  "body" text not null default '' constraint bsb_messages_body_check check (length("body") <= 40000),
  "document" jsonb,
  "anchor" jsonb,
  "mentions" uuid[] not null default '{}',
  "mention_scope" text constraint bsb_messages_mention_scope_check check ("mention_scope" in ('channel', 'here')),
  "broadcast" boolean not null default false,
  "reply_count" integer not null default 0,
  "last_reply_at" timestamptz,
  "reply_user_ids" uuid[] not null default '{}',
  "pinned_at" timestamptz,
  "pinned_by" uuid,
  "resolved_at" timestamptz,
  "resolved_by" uuid,
  "scheduled_at" timestamptz,
  "sent_at" timestamptz,
  "edited_at" timestamptz,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_messages_check check (("thread_id" is null) = ("parent_id" is null))
);
create index messaging_messages_conversation_idx on "better_supabase"."messages" ("conversation_id", "sent_at", "id") where "thread_id" is null or "broadcast";
create index messaging_messages_conversation_all_idx on "better_supabase"."messages" ("conversation_id");
create index messaging_messages_thread_idx on "better_supabase"."messages" ("thread_id", "sent_at", "id") where "thread_id" is not null;
create index messaging_messages_parent_idx on "better_supabase"."messages" ("parent_id") where "parent_id" is not null;
create index messaging_messages_author_idx on "better_supabase"."messages" ("author_id");
create index messaging_messages_due_idx on "better_supabase"."messages" ("scheduled_at") where "sent_at" is null;
create index messaging_messages_file_anchor_idx on "better_supabase"."messages" (("anchor" ->> 'attachmentId')) where "anchor" ->> 'kind' = 'file';
create index messaging_messages_pinned_idx on "better_supabase"."messages" ("conversation_id", "pinned_at" desc) where "pinned_at" is not null;
alter table "better_supabase"."messages" enable row level security;
revoke all on "better_supabase"."messages" from public, anon, authenticated;
grant select on "better_supabase"."messages" to authenticated;
grant all on "better_supabase"."messages" to service_role;

-- A message shows to whoever reads its conversation once it is sent; a
-- scheduled one shows to its author only.

create policy bsb_messages_read on "better_supabase"."messages"
  for select to authenticated
  using (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

create table "better_supabase"."message_edits" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."messages" ("id") on delete cascade,
  "body" text not null,
  "document" jsonb,
  "edited_by" uuid,
  "edited_at" timestamptz not null default now()
);
create index messaging_edits_message_idx on "better_supabase"."message_edits" ("message_id", "edited_at");
alter table "better_supabase"."message_edits" enable row level security;
revoke all on "better_supabase"."message_edits" from public, anon, authenticated;
grant select on "better_supabase"."message_edits" to authenticated;
grant all on "better_supabase"."message_edits" to service_role;
create policy bsb_message_edits_read on "better_supabase"."message_edits"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"));

-- Where a user has read to, per conversation (thread null) or per thread
-- root. Members keep the conversation marker on their member row too; a
-- record's thread has no members, so its readers keep it here.
create table "better_supabase"."thread_reads" (
  "tenant_id" uuid not null,
  "user_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "last_read_at" timestamptz not null default now(),
  unique nulls not distinct ("user_id", "conversation_id", "thread_id")
);
create index messaging_reads_conversation_idx on "better_supabase"."thread_reads" ("conversation_id");
create index messaging_reads_thread_idx on "better_supabase"."thread_reads" ("thread_id");
alter table "better_supabase"."thread_reads" enable row level security;
revoke all on "better_supabase"."thread_reads" from public, anon, authenticated;
grant select on "better_supabase"."thread_reads" to authenticated;
grant all on "better_supabase"."thread_reads" to service_role;
create policy bsb_thread_reads_read on "better_supabase"."thread_reads"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The records a sent message mentions, for a record's backlinks. A row shows
-- with its message; list_record_mentions also asks can_subject on the record.
create table "better_supabase"."message_record_mentions" (
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."messages" ("id") on delete cascade,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "created_at" timestamptz not null default now(),
  primary key ("message_id", "subject_type", "subject_id")
);
create index messaging_record_mentions_subject_idx on "better_supabase"."message_record_mentions" ("subject_type", "subject_id", "created_at" desc, "message_id");
create index messaging_record_mentions_conversation_idx on "better_supabase"."message_record_mentions" ("conversation_id");
alter table "better_supabase"."message_record_mentions" enable row level security;
revoke all on "better_supabase"."message_record_mentions" from public, anon, authenticated;
grant select on "better_supabase"."message_record_mentions" to authenticated;
grant all on "better_supabase"."message_record_mentions" to service_role;
create policy bsb_message_record_mentions_read on "better_supabase"."message_record_mentions"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"));

-- A thread's or a conversation's summary, which the service role writes
-- through upsert_thread_summary. It shows to whoever reads the conversation.
create table "better_supabase"."thread_summaries" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "summary" text not null constraint bsb_thread_summaries_summary_check check (char_length("summary") >= 1 and char_length("summary") <= 20000),
  "model" text constraint bsb_thread_summaries_model_check check (char_length("model") <= 200),
  "message_count" integer not null default 0 constraint bsb_thread_summaries_message_count_check check ("message_count" >= 0),
  "through_at" timestamptz not null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("conversation_id", "thread_id")
);
create index messaging_thread_summaries_thread_idx on "better_supabase"."thread_summaries" ("thread_id");
alter table "better_supabase"."thread_summaries" enable row level security;
revoke all on "better_supabase"."thread_summaries" from public, anon, authenticated;
grant select on "better_supabase"."thread_summaries" to authenticated;
grant all on "better_supabase"."thread_summaries" to service_role;
create policy bsb_thread_summaries_read on "better_supabase"."thread_summaries"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

-- Keeps the thread root's reply count, last reply and first three repliers,
-- and the conversation's last message time, as a reply is sent or deleted.
create or replace function "better_supabase"."messaging_message_written"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new."sent_at" is null then
    return null;
  end if;
  if tg_op = 'INSERT' or old."sent_at" is null then
    update "better_supabase"."conversations" c set "last_message_at" = greatest(coalesce(c."last_message_at", new."sent_at"), new."sent_at"), "updated_at" = now()
    where c."id" = new."conversation_id";
  end if;
  if new."thread_id" is not null and (tg_op = 'INSERT' or old."sent_at" is null or new."archived_at" is distinct from old."archived_at") then
    -- A reply that is sent live and not deleted adds to the root's rollup in
    -- place. A delete, a restore or a reply that is not newer than the rollup's
    -- newest (a copied thread carries its counts, replies of one transaction share
    -- a time) asks the replies again (ADR 0644).
    if new."archived_at" is null and (tg_op = 'INSERT' or old."sent_at" is null) then
      update "better_supabase"."messages" r set
        "reply_count" = r."reply_count" + 1,
        "last_reply_at" = greatest(r."last_reply_at", new."sent_at"),
        "reply_user_ids" = case
          when new."author_id" is null or new."author_id" = any (r."reply_user_ids") or cardinality(r."reply_user_ids") >= 3 then r."reply_user_ids"
          else r."reply_user_ids" || new."author_id"
        end
      where r."id" = new."thread_id"
        and (r."last_reply_at" is null or r."last_reply_at" < new."sent_at");
      if found then
        return null;
      end if;
    end if;
    update "better_supabase"."messages" r set
      "reply_count" = (select count(*) from "better_supabase"."messages" x where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null),
      "last_reply_at" = (select max(x."sent_at") from "better_supabase"."messages" x where x."thread_id" = r."id" and x."archived_at" is null),
      "reply_user_ids" = array(
        select y.u from (
          select x."author_id" as u, min(x."sent_at") as first
          from "better_supabase"."messages" x
          where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null and x."author_id" is not null
          group by x."author_id"
        ) y order by y.first limit 3
      )
    where r."id" = new."thread_id";
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_written"() from public, anon, authenticated;
create trigger "bsb_messaging_message_written" after insert or update of "sent_at", "archived_at" on "better_supabase"."messages"
  for each row execute function "better_supabase"."messaging_message_written"();




-- The messages of ids the caller may read, as their owner: each distinct
-- conversation of ids is checked once, so a read never weighs every
-- conversation the caller can see. A sent message shows to the
-- conversation's readers, an unsent one to its author.
create or replace function "better_supabase"."messaging_message_rows"(ids uuid[])
returns setof "better_supabase"."messages"
language sql
stable
security definer
set search_path = ''
as $$
  select m.* from "better_supabase"."messages" m
  where m."id" = any (messaging_message_rows.ids)
    and m."conversation_id" = any (array(
      select c."id" from "better_supabase"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from "better_supabase"."messages" v where v."id" = any (messaging_message_rows.ids)))
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end))
    ))
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or ((m."sent_at" is not null or m."author_id" = (select auth.uid()))))
$$;
revoke execute on function "better_supabase"."messaging_message_rows"(uuid[]) from public, anon;
grant execute on function "better_supabase"."messaging_message_rows"(uuid[]) to authenticated, service_role;

-- The messages of ids the caller may read, oldest first, each with its
-- author, files and reactions when those modules are installed. The rows
-- come from messaging_message_rows, and the conversations they belong to
-- are read once more under the caller's policies.
create or replace function "better_supabase"."messaging_messages_json"(ids uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with checked as materialized (
    select m.* from "better_supabase"."messaging_message_rows"(messaging_messages_json.ids) m
  ),
  page_rows as (
    select k.* from checked k
    where k."conversation_id" = any (array(
      select c."id" from "better_supabase"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from checked v))
    ))
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x
$$;
revoke execute on function "better_supabase"."messaging_messages_json"(uuid[]) from public, anon;
grant execute on function "better_supabase"."messaging_messages_json"(uuid[]) to authenticated, service_role;

-- messaging_messages_json without any access check, for a security definer
-- function that has already checked the caller reads every conversation of
-- ids. Never grant it to anon or authenticated: it returns any message,
-- sent or not, with its files and reactions.
create or replace function "better_supabase"."messaging_messages_json_unchecked"(ids uuid[])
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with page_rows as (
    select m.* from "better_supabase"."messages" m where m."id" = any (messaging_messages_json_unchecked.ids)
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x
$$;
revoke execute on function "better_supabase"."messaging_messages_json_unchecked"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."messaging_messages_json_unchecked"(uuid[]) to service_role;

-- Runs once a message is sent (now or when its schedule comes due): the
-- event, the notifications and the after hook.
create or replace function "better_supabase"."messaging_message_sent"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
  v_conv "better_supabase"."conversations";
begin
  select * into v_msg from "better_supabase"."messages" m where m."id" = messaging_message_sent.message;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = v_msg."conversation_id";
  perform "better_supabase"."index_record_mentions"(v_msg."id");
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_send"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_sent"(uuid) from public, anon, authenticated;

-- Whether the caller may act on a conversation: read it, send to it (the send
-- key, and membership unless anyone in the tenant may post), or moderate it.
create or replace function "better_supabase"."can_conversation"(conversation uuid, action text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
begin
  select * into v_conv from "better_supabase"."conversations" c
  where c."id" = can_conversation.conversation
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end));
  if not found then
    return false;
  end if;
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    return true;
  end if;
  case can_conversation.action
    when 'read' then
      return true;
    when 'send' then
      return v_conv."archived_at" is null
        and ((coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.send'), false)
        and (v_conv."access" <> 'members' or "better_supabase"."is_conversation_member"(v_conv."id"))));
    when 'moderate' then
      return coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.moderate'), false);
    else
      return false;
  end case;
end;
$$;
revoke execute on function "better_supabase"."can_conversation"(uuid, text) from public, anon;
grant execute on function "better_supabase"."can_conversation"(uuid, text) to authenticated, service_role;

-- Opens a conversation. kind channel: attrs.title, attrs.access ('members'
-- for a private one, 'tenant' for one anyone in the tenant reads). kind dm or
-- group_dm: the caller and members, one conversation per member set. kind
-- subject: attrs.subjectType and attrs.subjectId, one conversation per
-- record, read by whoever reads the record. Returns the conversation.
create or replace function "better_supabase"."open_conversation"(tenant uuid, kind text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_users uuid[];
  v_key text;
  v_id uuid;
  v_access text;
  v_conv "better_supabase"."conversations";
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_conversation.tenant, 'messages.send'), false)) then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  v_users := array(
    select distinct x from unnest(coalesce(open_conversation.members, '{}') || case when auth.uid() is null then '{}'::uuid[] else array[auth.uid()] end) x
    where x is not null order by 1
  );
  if exists (
    select 1 from unnest(v_users) x
    where not coalesce(better_supabase.can_user(x, 'tenant', open_conversation.tenant, 'messages.read'), false)
  ) then
    raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
  end if;
  case open_conversation.kind
    when 'dm', 'group_dm' then
      if open_conversation.kind = 'dm' and cardinality(v_users) not in (1, 2) then
        raise exception 'a direct message has one or two people' using errcode = '22023', hint = 'MESSAGING_DM_MEMBERS';
      end if;
      if open_conversation.kind = 'group_dm' and cardinality(v_users) not between 3 and 9 then
        raise exception 'a group message has three to nine people' using errcode = '22023', hint = 'MESSAGING_GROUP_MEMBERS';
      end if;
      v_key := array_to_string(v_users, ',');
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = open_conversation.kind and c."member_key" = v_key;
      v_access := 'members';
    when 'subject' then
      if nullif(open_conversation.attrs ->> 'subjectType', '') is null or nullif(open_conversation.attrs ->> 'subjectId', '') is null then
        raise exception 'a record conversation needs attrs.subjectType and attrs.subjectId' using errcode = '22023', hint = 'MESSAGING_SUBJECT_REQUIRED';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(open_conversation.attrs ->> 'subjectType', open_conversation.attrs ->> 'subjectId', 'read'), false)) then
        raise exception 'no such record you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      -- A record with a tenant column takes conversations in its own tenant only.
      if coalesce(null::text <> open_conversation.tenant::text, false) then
        raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = 'subject'
        and c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId';
      v_access := 'subject';
      v_users := '{}';
    when 'channel' then
      v_access := coalesce(open_conversation.attrs ->> 'access', 'members');
      if v_access not in ('members', 'tenant') then
        raise exception 'a channel''s access is members or tenant' using errcode = '22023', hint = 'MESSAGING_ACCESS_INVALID';
      end if;
    when 'inbox' then
      if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
        raise exception 'the inbox opens its own conversations' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
      end if;
      v_access := 'members';
    else
      raise exception 'kind is channel, dm, group_dm, subject or inbox' using errcode = '22023', hint = 'MESSAGING_KIND_INVALID';
  end case;
  if v_id is null then
    begin
      insert into "better_supabase"."conversations" ("tenant_id", "kind", "access", "subject_type", "subject_id", "title", "member_key", "created_by")
      values (open_conversation.tenant, open_conversation.kind, v_access,
        nullif(open_conversation.attrs ->> 'subjectType', ''), nullif(open_conversation.attrs ->> 'subjectId', ''),
        nullif(trim(open_conversation.attrs ->> 'title'), ''), v_key, auth.uid())
      returning "id" into v_id;
      v_created := true;
    exception when unique_violation then
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = open_conversation.kind
        and (c."member_key" = v_key or (c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId'));
    when check_violation then
      raise exception 'a conversation field has an invalid value' using errcode = '22023', hint = 'MESSAGING_CONVERSATION_INVALID';
    end;
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = v_id;
  if v_created then
    insert into "better_supabase"."conversation_members" ("conversation_id", "tenant_id", "user_id", "role")
    select v_id, open_conversation.tenant, x, case when x = auth.uid() then 'owner' else 'member' end from unnest(v_users) x
    on conflict do nothing;
    null;
  end if;
  return to_jsonb(v_conv);
end;
$$;
revoke execute on function "better_supabase"."open_conversation"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."open_conversation"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Adds members. A member adds others to a members-only conversation, anyone
-- who reads a tenant one joins it (users is the caller), and a moderator adds
-- anyone. Direct messages keep their members. Returns how many joined.
create or replace function "better_supabase"."create_conversation_members"(conversation uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_user uuid;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = create_conversation_members.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm', 'subject') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or ("better_supabase"."can_conversation"(v_conv."id", 'send') and (v_conv."access" = 'members' or coalesce(create_conversation_members.users <@ array[auth.uid()], false)))
    or (v_conv."access" = 'tenant' and v_conv."archived_at" is null and coalesce(create_conversation_members.users <@ array[auth.uid()], false))) then
    raise exception 'not allowed to add members here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_user in select distinct x from unnest(create_conversation_members.users) x where x is not null loop
    if not coalesce(better_supabase.can_user(v_user, 'tenant', v_conv."tenant_id", 'messages.read'), false) then
      raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
    end if;
    insert into "better_supabase"."conversation_members" ("conversation_id", "tenant_id", "user_id")
    values (v_conv."id", v_conv."tenant_id", v_user)
    on conflict do nothing;
    if found then
      v_added := v_added + 1;
      null;
    end if;
  end loop;
  return v_added;
end;
$$;
revoke execute on function "better_supabase"."create_conversation_members"(uuid, uuid[]) from public, anon;
grant execute on function "better_supabase"."create_conversation_members"(uuid, uuid[]) to authenticated, service_role;

-- Removes a member: the member leaves, or a moderator or the conversation's
-- owner removes them.
create or replace function "better_supabase"."delete_conversation_member"(conversation uuid, member uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = delete_conversation_member.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or coalesce(delete_conversation_member.member = auth.uid(), false)
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to remove this member' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  delete from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = delete_conversation_member.member;
  if not found then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_conversation_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."delete_conversation_member"(uuid, uuid) to authenticated, service_role;

-- Archives a conversation (read-only from then on) or restores it: its owner
-- or a moderator.
create or replace function "better_supabase"."archive_conversation"(conversation uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_was timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = archive_conversation.conversation;
  v_was := v_conv."archived_at";
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or coalesce(v_conv."created_by" = auth.uid(), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to archive this conversation' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "better_supabase"."conversations" c
  set "archived_at" = case when archive_conversation.archived then coalesce(c."archived_at", now()) end, "updated_at" = now()
  where c."id" = v_conv."id"
  returning * into v_conv;
  if archive_conversation.archived then
    null;
  elsif v_was is not null then
    null;
  end if;
  return archive_conversation.archived;
end;
$$;
revoke execute on function "better_supabase"."archive_conversation"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_conversation"(uuid, boolean) to authenticated, service_role;

-- The caller's conversations, latest message first: those they are a member
-- of, with kinds when given. Each has unread, the caller's unread top-level
-- messages, and mentions, how many of those mention them.
create or replace function "better_supabase"."list_conversations"(tenant uuid, kinds text[] default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(
    to_jsonb(c) || jsonb_build_object(
      'unread', u.unread,
      'mentions', u.mentions,
      'lastReadAt', k."last_read_at",
      'notify', k."notify"
    ) order by c."last_message_at" desc nulls last, c."id"), '[]'::jsonb)
  from (
    select c.* from "better_supabase"."conversations" c
    join "better_supabase"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
    where c."tenant_id" = list_conversations.tenant
      and (list_conversations.kinds is null or c."kind" = any (list_conversations.kinds))
    order by c."last_message_at" desc nulls last, c."id"
    limit least(greatest(coalesce(list_conversations.max_rows, 100), 1), 500)
  ) c
  join "better_supabase"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "better_supabase"."messages" m
    where m."conversation_id" = c."id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
$$;
revoke execute on function "better_supabase"."list_conversations"(uuid, text[], integer) from public, anon;
grant execute on function "better_supabase"."list_conversations"(uuid, text[], integer) to authenticated, service_role;

-- The caller's conversations as a keyset page (ADR 1077), latest message
-- first. filters is { kind (a value or a list; every kind but inbox when
-- left out), search (title), sort (lastMessageAt, createdAt, title),
-- direction, facet (kind), count, limit, after, paged, total,
-- totalCap }. Each row carries unread and mentions as list_conversations does.
create or replace function "better_supabase"."page_conversations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_conversations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'MESSAGING_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'createdAt', 'title') then
    raise exception 'sort is one of lastMessageAt, createdAt, title' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(coalesce(x."title", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."title", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."title", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."title", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."title", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."title", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_conversations"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_conversations"(uuid, jsonb) to authenticated, service_role;

-- One conversation the caller is a member of, as list_conversations returns it, or null.
create or replace function "better_supabase"."get_conversation_summary"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(c) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
    )
  from "better_supabase"."conversations" c
  where c."id" = get_conversation_summary.conversation
    and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
$$;
revoke execute on function "better_supabase"."get_conversation_summary"(uuid) from public, anon;
grant execute on function "better_supabase"."get_conversation_summary"(uuid) to authenticated, service_role;

-- Unread top-level messages and mentions per member conversation of the
-- caller in a tenant: { conversationId: { unread, mentions } }, for badges.
create or replace function "better_supabase"."unread_counts"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(k."conversation_id"::text, jsonb_build_object('unread', u.unread, 'mentions', u.mentions)), '{}'::jsonb)
  from "better_supabase"."conversation_members" k
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "better_supabase"."messages" m
    where m."conversation_id" = k."conversation_id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
  where k."user_id" = auth.uid()
    and k."tenant_id" = unread_counts.tenant
    and u.unread > 0
$$;
revoke execute on function "better_supabase"."unread_counts"(uuid) from public, anon;
grant execute on function "better_supabase"."unread_counts"(uuid) to authenticated, service_role;

-- Marks a conversation (thread null) or a thread read up to read_at, default
-- now. A member's conversation marker lives on their member row; everyone
-- else's, and every thread marker, in thread_reads. Markers only move forward.
create or replace function "better_supabase"."mark_read"(conversation uuid, thread uuid default null, read_at timestamptz default null)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_at timestamptz := least(coalesce(mark_read.read_at, now()), now());
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'sign in to mark messages read' using errcode = '42501', hint = 'MESSAGING_SIGNED_OUT';
  end if;
  select c."tenant_id" into v_tenant from "better_supabase"."conversations" c where c."id" = mark_read.conversation;
  if v_tenant is null or not "better_supabase"."can_conversation"(mark_read.conversation, 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if mark_read.thread is null then
    update "better_supabase"."conversation_members" k set "last_read_at" = greatest(coalesce(k."last_read_at", v_at), v_at)
    where k."conversation_id" = mark_read.conversation and k."user_id" = auth.uid();
    if found then
      return v_at;
    end if;
  elsif not exists (select 1 from "better_supabase"."messages" m where m."id" = mark_read.thread and m."conversation_id" = mark_read.conversation and m."thread_id" is null) then
    raise exception 'no such thread in this conversation' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  insert into "better_supabase"."thread_reads" ("tenant_id", "user_id", "conversation_id", "thread_id", "last_read_at")
  values (v_tenant, auth.uid(), mark_read.conversation, mark_read.thread, v_at)
  on conflict ("user_id", "conversation_id", "thread_id")
  do update set "last_read_at" = greatest("better_supabase"."thread_reads"."last_read_at", excluded."last_read_at");
  return v_at;
end;
$$;
revoke execute on function "better_supabase"."mark_read"(uuid, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."mark_read"(uuid, uuid, timestamptz) to authenticated, service_role;

-- Where user (default the caller) has read a conversation to: the member
-- marker, else the thread_reads one. For counters such as record_summary.
create or replace function "better_supabase"."conversation_read_at"(conversation uuid, member uuid default null)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = conversation_read_at.conversation and k."user_id" = coalesce(conversation_read_at.member, auth.uid())),
    (select r."last_read_at" from "better_supabase"."thread_reads" r where r."conversation_id" = conversation_read_at.conversation and r."user_id" = coalesce(conversation_read_at.member, auth.uid()) and r."thread_id" is null)
  )
$$;
revoke execute on function "better_supabase"."conversation_read_at"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."conversation_read_at"(uuid, uuid) to authenticated, service_role;

-- Sets how a member hears of a conversation: all, mentions or none.
create or replace function "better_supabase"."set_conversation_notify"(conversation uuid, level text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if set_conversation_notify.level not in ('all', 'mentions', 'none') then
    raise exception 'level is all, mentions or none' using errcode = '22023', hint = 'MESSAGING_NOTIFY_INVALID';
  end if;
  update "better_supabase"."conversation_members" k set "notify" = set_conversation_notify.level
  where k."conversation_id" = set_conversation_notify.conversation and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."set_conversation_notify"(uuid, text) from public, anon;
grant execute on function "better_supabase"."set_conversation_notify"(uuid, text) to authenticated, service_role;

-- Broadcasts that the caller is typing (or stopped) on the conversation's
-- private topic, for clients that don't send the broadcast themselves. The
-- service names who types in actor (a bot's name), default 'bot'.

create or replace function "better_supabase"."set_typing"(conversation uuid, typing boolean default true, actor text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_who text;
begin
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_who := coalesce(set_typing.actor, 'bot');
  elsif auth.uid() is null or not "better_supabase"."can_conversation"(set_typing.conversation, 'send') then
    return false;
  else
    v_who := auth.uid()::text;
  end if;
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is null then
    return false;
  end if;
  perform realtime.send(
    jsonb_build_object('conversationId', set_typing.conversation, 'userId', v_who, 'typing', coalesce(set_typing.typing, true)),
    'typing',
    'messages:' || set_typing.conversation::text,
    true
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."set_typing"(uuid, boolean, text) from public, anon;
grant execute on function "better_supabase"."set_typing"(uuid, boolean, text) to authenticated, service_role;


-- The mentions in a body: @[Name](user:<id>) or @[Name](<id>) users,
-- @[Name](subject:<type>/<id>) records, and @channel or @here.
create or replace function "better_supabase"."parse_mentions"(body text)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object(
    'users', coalesce((
      select jsonb_agg(distinct lower(m[1]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\((?:user:)?([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\)', 'gi') m
    ), '[]'::jsonb),
    'subjects', coalesce((
      select jsonb_agg(distinct jsonb_build_object('type', m[1], 'id', m[2]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\(subject:([a-z][a-z0-9_-]{0,62})/([^)\s]{1,200})\)', 'g') m
    ), '[]'::jsonb),
    'scope', case
      when parse_mentions.body ~ '(^|[^\w@])@channel\M' then 'channel'
      when parse_mentions.body ~ '(^|[^\w@])@here\M' then 'here'
    end
  )
$$;
revoke execute on function "better_supabase"."parse_mentions"(text) from public, anon;
grant execute on function "better_supabase"."parse_mentions"(text) to authenticated, service_role;

-- Whether a file anchor has a valid shape: an attachmentId, and optionally a
-- page from 1, a region as fractions of the page or frame (x, y, width,
-- height, inside 0 to 1), and a time span in seconds (start from 0, end
-- after start).
create or replace function "better_supabase"."messaging_file_anchor_valid"(anchor jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    jsonb_typeof(anchor) = 'object'
    and anchor ->> 'kind' = 'file'
    and coalesce(anchor ->> 'attachmentId', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    and (anchor -> 'page' is null
      or (jsonb_typeof(anchor -> 'page') = 'number' and (anchor ->> 'page')::numeric >= 1
        and (anchor ->> 'page')::numeric = trunc((anchor ->> 'page')::numeric)))
    and (anchor -> 'region' is null
      or (jsonb_typeof(anchor -> 'region') = 'object'
        and jsonb_typeof(anchor -> 'region' -> 'x') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'y') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'width') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'height') = 'number'
        and (anchor -> 'region' ->> 'x')::numeric >= 0
        and (anchor -> 'region' ->> 'y')::numeric >= 0
        and (anchor -> 'region' ->> 'width')::numeric > 0
        and (anchor -> 'region' ->> 'height')::numeric > 0
        and (anchor -> 'region' ->> 'x')::numeric + (anchor -> 'region' ->> 'width')::numeric <= 1
        and (anchor -> 'region' ->> 'y')::numeric + (anchor -> 'region' ->> 'height')::numeric <= 1))
    and (anchor -> 'start' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and (anchor ->> 'start')::numeric >= 0))
    and (anchor -> 'end' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and jsonb_typeof(anchor -> 'end') = 'number'
        and (anchor ->> 'end')::numeric > (anchor ->> 'start')::numeric)),
    false)
$$;
revoke execute on function "better_supabase"."messaging_file_anchor_valid"(jsonb) from public, anon;
grant execute on function "better_supabase"."messaging_file_anchor_valid"(jsonb) to authenticated, service_role;

-- Stores the records a sent message mentions, at most 20 of registered
-- subject types, in place of the ones stored before. A deleted or unsent
-- message keeps none.
create or replace function "better_supabase"."index_record_mentions"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "better_supabase"."message_record_mentions" x where x."message_id" = index_record_mentions.message;
  insert into "better_supabase"."message_record_mentions" ("tenant_id", "message_id", "conversation_id", "subject_type", "subject_id", "created_at")
  select m."tenant_id", m."id", m."conversation_id", r.subject_type, r.subject_id, m."sent_at"
  from "better_supabase"."messages" m
  cross join lateral (
    select s ->> 'type' as subject_type, s ->> 'id' as subject_id
    from jsonb_array_elements("better_supabase"."parse_mentions"(m."body") -> 'subjects') s
    where s ->> 'type' = any ("better_supabase"."subject_types"())
    limit 20
  ) r
  where m."id" = index_record_mentions.message
    and m."sent_at" is not null and m."archived_at" is null
  on conflict do nothing;
end;
$$;
revoke execute on function "better_supabase"."index_record_mentions"(uuid) from public, anon, authenticated;

-- The sent messages that mention a record, newest first: before
-- (before, before_id) when given. Each item has the message and its
-- conversation's id, kind, title and record. Runs as the caller, so it lists
-- the messages they read, and nothing when they can't read the record.
create or replace function "better_supabase"."list_record_mentions"(subject_type text, subject_id text, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select case when not coalesce("better_supabase"."can_subject"(list_record_mentions.subject_type, list_record_mentions.subject_id, 'read'), false)
    then '[]'::jsonb
    else coalesce((
      with p as materialized (
        select x."message_id" as message, x."conversation_id" as conversation, x."created_at" as created_at
        from "better_supabase"."message_record_mentions" x
        where x."subject_type" = list_record_mentions.subject_type and x."subject_id" = list_record_mentions.subject_id
          and (list_record_mentions.before is null
            or (x."created_at", x."message_id") < (list_record_mentions.before, coalesce(list_record_mentions.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
        order by x."created_at" desc, x."message_id" desc
        limit least(greatest(coalesce(list_record_mentions.max_rows, 20), 1), 100)
      ),
      j as materialized (
        select e.row from jsonb_array_elements("better_supabase"."messaging_messages_json"(array(select p.message from p))) e(row)
      )
      select jsonb_agg(jsonb_build_object(
        'message', j.row,
        'conversation', jsonb_build_object('id', c."id", 'kind', c."kind", 'title', c."title", 'subject_type', c."subject_type", 'subject_id', c."subject_id")
      ) order by p.created_at desc, p.message desc)
      from p
      join "better_supabase"."conversations" c on c."id" = p.conversation
      left join j on (j.row ->> 'id')::uuid = p.message
    ), '[]'::jsonb)
  end
$$;
revoke execute on function "better_supabase"."list_record_mentions"(text, text, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_record_mentions"(text, text, timestamptz, uuid, integer) to authenticated, service_role;

-- Sends a message. attrs: parentId (a reply), document (rich text next to
-- body as plain text), anchor (where on the record a top-level message
-- points, such as a text range), mentions (user ids, merged with the body's
-- markup), broadcast (a reply also shown in the conversation), scheduledFor (sends
-- later) and fields (the extra columns). attachments: ids of files the caller
-- uploaded to the conversation. Returns the message.
create or replace function "better_supabase"."send_message"(conversation uuid, body text, attrs jsonb default '{}', attachments uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_id uuid;
  v_parent uuid := nullif(send_message.attrs ->> 'parentId', '')::uuid;
  v_root uuid;
  v_parsed jsonb := "better_supabase"."parse_mentions"(send_message.body);
  v_mentions uuid[];
  v_scheduled timestamptz := nullif(send_message.attrs ->> 'scheduledFor', '')::timestamptz;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = send_message.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."access" = 'tenant' and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and v_conv."archived_at" is null
    and coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.send'), false) then
    perform "better_supabase"."create_conversation_members"(v_conv."id", array[auth.uid()]);
  end if;
  if not "better_supabase"."can_conversation"(v_conv."id", 'send') then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if nullif(trim(coalesce(send_message.body, '')), '') is null and cardinality(coalesce(send_message.attachments, '{}')) = 0 then
    raise exception 'a message needs a body or a file' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  if v_parent is not null then
    select m."thread_id" into v_root from "better_supabase"."messages" m
    where m."id" = v_parent and m."conversation_id" = v_conv."id"
      and m."sent_at" is not null and m."archived_at" is null;
    if not found then
      raise exception 'reply to a sent message in the same conversation' using errcode = '22023', hint = 'MESSAGING_PARENT_INVALID';
    end if;
    -- One level of threads: a reply to a reply joins the root's thread.
    v_parent := coalesce(v_root, v_parent);
  end if;
  if v_parent is null and send_message.attrs -> 'anchor' ->> 'kind' = 'file' then
    if not "better_supabase"."messaging_file_anchor_valid"(send_message.attrs -> 'anchor') then
      raise exception 'a file anchor needs an attachmentId, a page from 1, a region inside 0 to 1 and a time span from 0' using errcode = '22023', hint = 'MESSAGING_ANCHOR_INVALID';
    end if;
    raise exception 'install the attachments block to anchor a message to a file' using errcode = '22023', hint = 'MESSAGING_ATTACHMENTS_UNAVAILABLE';
  end if;
  if v_scheduled is not null and v_scheduled <= now() then
    v_scheduled := null;
  end if;
  v_mentions := array(
    select distinct x from (
      select (jsonb_array_elements_text(coalesce(send_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
      union
      select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
    ) s
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_send"(uuid, text, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::jsonb)', v_hook::oid::regproc)
        using send_message.conversation, send_message.body, send_message.attrs;
    end if;
  end;
  begin
    insert into "better_supabase"."messages" ("tenant_id", "conversation_id", "parent_id", "thread_id", "author_id", "author_kind", "author_name", "body", "document", "anchor",
      "mentions", "mention_scope", "broadcast", "scheduled_at", "sent_at")
    values (v_conv."tenant_id", v_conv."id", v_parent, case when v_parent is null then null else coalesce(v_root, v_parent) end,
      auth.uid(), case
      when send_message.attrs -> 'actor' ->> 'kind' ~ '^[a-z][a-z_-]{0,31}$' then send_message.attrs -> 'actor' ->> 'kind'
      when auth.jwt() -> 'act' ->> 'kind' = 'agent' then 'agent'
      when auth.role() = 'service_role' then 'service'
      when auth.uid() is null then 'system'
      else 'user' end, left(coalesce(nullif(send_message.attrs -> 'actor' ->> 'name', ''), auth.jwt() -> 'act' ->> 'name'), 120), coalesce(send_message.body, ''), send_message.attrs -> 'document',
      case when v_parent is null then send_message.attrs -> 'anchor' end, v_mentions,
      case when v_conv."access" = 'subject' then null else v_parsed ->> 'scope' end,
      v_parent is not null and coalesce((send_message.attrs ->> 'broadcast')::boolean, false),
      v_scheduled, case when v_scheduled is null then now() end)
    returning "id" into v_id;
  exception when check_violation or invalid_text_representation or datetime_field_overflow then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if cardinality(coalesce(send_message.attachments, '{}')) > 0 then
    raise exception 'install the attachments block to send files' using errcode = '22023', hint = 'MESSAGING_ATTACHMENTS_UNAVAILABLE';
  end if;
  if v_scheduled is null then
    perform "better_supabase"."messaging_message_sent"(v_id);
  else
    null;
  end if;
  return "better_supabase"."messaging_messages_json"(array[v_id]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."send_message"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."send_message"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Sends the scheduled messages that are due, oldest first, at most max_rows.
-- The jobs queue (options.scheduleQueue) or a cron calls it as the service
-- role. Returns how many it sent.
create or replace function "better_supabase"."publish_due_messages"(max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_sent integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'publish_due_messages runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_id in
    select m."id" from "better_supabase"."messages" m
    where m."sent_at" is null and m."archived_at" is null and m."scheduled_at" <= now()
    order by m."scheduled_at", m."id"
    limit least(greatest(coalesce(publish_due_messages.max_rows, 100), 1), 1000)
    for update skip locked
  loop
    update "better_supabase"."messages" m set "sent_at" = now() where m."id" = v_id;
    perform "better_supabase"."messaging_message_sent"(v_id);
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
end;
$$;
revoke execute on function "better_supabase"."publish_due_messages"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."publish_due_messages"(integer) to service_role;

-- Edits the caller's own message; the old body goes to
-- message_edits. attrs: document (null removes it), mentions, fields.
create or replace function "better_supabase"."edit_message"(message uuid, body text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
  v_parsed jsonb := "better_supabase"."parse_mentions"(edit_message.body);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = edit_message.message and m."author_id" = auth.uid() and m."archived_at" is null
    and "better_supabase"."can_conversation"(m."conversation_id", 'read');
  if not found then
    raise exception 'no message of yours has this id' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_msg."sent_at" is not null and not (true) then
    raise exception 'this message can no longer be edited' using errcode = '55000', hint = 'MESSAGING_EDIT_CLOSED';
  end if;
  if nullif(trim(coalesce(edit_message.body, '')), '') is null then
    raise exception 'a message needs a body' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_edit"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using edit_message.message, edit_message.body;
    end if;
  end;
  insert into "better_supabase"."message_edits" ("tenant_id", "message_id", "body", "document", "edited_by")
  values (v_msg."tenant_id", v_msg."id", v_msg."body", v_msg."document", auth.uid());
  begin
    update "better_supabase"."messages" m set
      "body" = edit_message.body,
      "document" = case when edit_message.attrs ? 'document' then edit_message.attrs -> 'document' else m."document" end,
      "mentions" = array(
        select distinct x from (
          select (jsonb_array_elements_text(coalesce(edit_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
          union
          select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
        ) s
      ),
      "edited_at" = now()
    where m."id" = v_msg."id"
    returning * into v_msg;
  exception when check_violation or invalid_text_representation then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if v_msg."sent_at" is not null then
    perform "better_supabase"."index_record_mentions"(v_msg."id");
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_edit"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."edit_message"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."edit_message"(uuid, text, jsonb) to authenticated, service_role;

-- Deletes a message: its author or a moderator. It stays as a placeholder
-- (empty body, archived_at) so its thread keeps its place, and its files go.
create or replace function "better_supabase"."delete_message"(message uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = delete_message.message and m."archived_at" is null
    and "better_supabase"."can_conversation"(m."conversation_id", 'read');
  if not found then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_msg."author_id" = auth.uid(), false) or "better_supabase"."can_conversation"(v_msg."conversation_id", 'moderate')) then
    raise exception 'not allowed to delete this message' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "better_supabase"."messages" m set "body" = '', "document" = null, "mentions" = '{}', "mention_scope" = null,
    "pinned_at" = null, "pinned_by" = null, "archived_at" = now()
  where m."id" = v_msg."id"
  returning * into v_msg;
  delete from "better_supabase"."message_edits" x where x."message_id" = v_msg."id";
  delete from "better_supabase"."message_record_mentions" x where x."message_id" = v_msg."id";
  if v_msg."sent_at" is not null then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_message"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_message"(uuid) to authenticated, service_role;

-- Pins or unpins a message: anyone who may send to the conversation.
create or replace function "better_supabase"."pin_message"(message uuid, pinned boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = pin_message.message and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "better_supabase"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such message you can pin' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "better_supabase"."messages" m
  set "pinned_at" = case when pin_message.pinned then coalesce(m."pinned_at", now()) end,
    "pinned_by" = case when pin_message.pinned then coalesce(m."pinned_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  null;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."pin_message"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."pin_message"(uuid, boolean) to authenticated, service_role;

-- Resolves a thread (its root message) or opens it again: the root's author,
-- or anyone who may send to the conversation.
create or replace function "better_supabase"."resolve_message"(message uuid, resolved boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = resolve_message.message and m."thread_id" is null and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "better_supabase"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such thread you can resolve' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "better_supabase"."messages" m
  set "resolved_at" = case when resolve_message.resolved then coalesce(m."resolved_at", now()) end,
    "resolved_by" = case when resolve_message.resolved then coalesce(m."resolved_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  null;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."resolve_message"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."resolve_message"(uuid, boolean) to authenticated, service_role;

-- A page of a conversation's top-level messages (and replies sent to it too),
-- oldest first: the newest max_rows before (before, before_id), or with
-- after, the oldest after (after, after_id). Scheduled messages show to their
-- author only, after the sent ones.
create or replace function "better_supabase"."list_messages"(conversation uuid, after timestamptz default null, after_id uuid default null, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select p."id" from (
      select m."id" from "better_supabase"."messages" m
      where m."conversation_id" = list_messages.conversation
        and (m."thread_id" is null or m."broadcast")
        and m."sent_at" is not null
        and (list_messages.after is null
          or (m."sent_at", m."id") > (list_messages.after, coalesce(list_messages.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
        and (list_messages.before is null
          or (m."sent_at", m."id") < (list_messages.before, coalesce(list_messages.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
      order by
        case when list_messages.after is null then m."sent_at" end desc,
        case when list_messages.after is null then m."id" end desc,
        m."sent_at", m."id"
      limit least(greatest(coalesce(list_messages.max_rows, 50), 1), 200)
    ) p
    union all
    select m."id" from "better_supabase"."messages" m
    where m."conversation_id" = list_messages.conversation
      and m."sent_at" is null and m."archived_at" is null
      and m."author_id" = auth.uid()
      and list_messages.after is null and list_messages.before is null
  ))
$$;
revoke execute on function "better_supabase"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- A thread's replies, oldest first, after (after, after_id) when given.
create or replace function "better_supabase"."list_replies"(message uuid, after timestamptz default null, after_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."thread_id" = list_replies.message
      and (m."sent_at" is not null or m."author_id" = auth.uid())
      and (list_replies.after is null
        or (m."sent_at", m."id") > (list_replies.after, coalesce(list_replies.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by m."sent_at" nulls last, m."id"
    limit least(greatest(coalesce(list_replies.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "better_supabase"."list_replies"(uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_replies"(uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The top-level messages anchored to a file, oldest first: the comments on
-- its pages, regions and moments. Only the conversations the caller can read.
create or replace function "better_supabase"."list_file_anchors"(attachment uuid, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."anchor" ->> 'kind' = 'file'
      and m."anchor" ->> 'attachmentId' = list_file_anchors.attachment::text
      and m."sent_at" is not null and m."archived_at" is null
    order by m."sent_at", m."id"
    limit least(greatest(coalesce(list_file_anchors.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "better_supabase"."list_file_anchors"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_file_anchors"(uuid, integer) to authenticated, service_role;

-- One message the caller can read, or null: for a Realtime ping's id.
create or replace function "better_supabase"."get_message"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array[get_message.message]) -> 0
$$;
revoke execute on function "better_supabase"."get_message"(uuid) from public, anon;
grant execute on function "better_supabase"."get_message"(uuid) to authenticated, service_role;

-- A message's earlier versions, newest first.
create or replace function "better_supabase"."list_message_edits"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x."edited_at" desc), '[]'::jsonb)
  from "better_supabase"."message_edits" x where x."message_id" = list_message_edits.message
$$;
revoke execute on function "better_supabase"."list_message_edits"(uuid) from public, anon;
grant execute on function "better_supabase"."list_message_edits"(uuid) to authenticated, service_role;

-- Pinned messages of a conversation, latest pin first.
create or replace function "better_supabase"."list_pinned_messages"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."conversation_id" = list_pinned_messages.conversation and m."pinned_at" is not null
    order by m."pinned_at" desc limit 100
  ))
$$;
revoke execute on function "better_supabase"."list_pinned_messages"(uuid) from public, anon;
grant execute on function "better_supabase"."list_pinned_messages"(uuid) to authenticated, service_role;


-- The summary of a thread (by its root message) or of a conversation's
-- top-level messages (thread null), or null. stale is true once a message in
-- scope was sent after through_at, or edited or deleted after the summary was
-- saved. Notes never count. Runs as the caller, so it shows only summaries of
-- conversations they read.
create or replace function "better_supabase"."thread_summary"(conversation uuid default null, thread uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(s) || jsonb_build_object(
    'stale', exists (
      select 1 from "better_supabase"."messages" m
      where m."conversation_id" = s."conversation_id"
        and m."kind" = 'message' and m."sent_at" is not null
        and case when s."thread_id" is null then m."thread_id" is null
          else m."id" = s."thread_id" or m."thread_id" = s."thread_id" end
        and (m."sent_at" > s."through_at"
          or m."edited_at" > s."updated_at"
          or m."archived_at" > s."updated_at")
    )
  )
  from "better_supabase"."thread_summaries" s
  where s."conversation_id" = coalesce(thread_summary.conversation,
      (select m."conversation_id" from "better_supabase"."messages" m where m."id" = thread_summary.thread))
    and s."thread_id" is not distinct from thread_summary.thread
$$;
revoke execute on function "better_supabase"."thread_summary"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."thread_summary"(uuid, uuid) to authenticated, service_role;

-- Saves the summary of a thread (by its sent root message) or of a
-- conversation (thread null), in place of the one saved before. attrs: model,
-- messageCount and throughAt (when the newest summarized message was sent).
-- The service role calls it after the app read the messages as the user.
-- Returns the summary as thread_summary does.
create or replace function "better_supabase"."upsert_thread_summary"(conversation uuid, thread uuid, summary text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conversation uuid;
  v_tenant uuid;
  v_count integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'upsert_thread_summary runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if upsert_thread_summary.thread is null then
    select c."id", c."tenant_id" into v_conversation, v_tenant
    from "better_supabase"."conversations" c where c."id" = upsert_thread_summary.conversation;
  else
    select m."conversation_id", m."tenant_id" into v_conversation, v_tenant
    from "better_supabase"."messages" m
    where m."id" = upsert_thread_summary.thread and m."thread_id" is null and m."sent_at" is not null
      and (upsert_thread_summary.conversation is null or m."conversation_id" = upsert_thread_summary.conversation);
  end if;
  if v_conversation is null then
    raise exception 'no such conversation or thread root' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  begin
    v_count := coalesce((upsert_thread_summary.attrs ->> 'messageCount')::integer, 0);
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_count := -1;
  end;
  if char_length(btrim(coalesce(upsert_thread_summary.summary, ''))) not between 1 and 20000
    or char_length(upsert_thread_summary.attrs ->> 'model') > 200
    or v_count < 0
    or upsert_thread_summary.attrs ->> 'throughAt' is null then
    raise exception 'a summary needs 1 to 20000 characters, a message count and throughAt' using errcode = '22023', hint = 'MESSAGING_SUMMARY_INVALID';
  end if;
  insert into "better_supabase"."thread_summaries" ("tenant_id", "conversation_id", "thread_id", "summary", "model", "message_count", "through_at")
  values (v_tenant, v_conversation, upsert_thread_summary.thread, btrim(upsert_thread_summary.summary),
    upsert_thread_summary.attrs ->> 'model', v_count, (upsert_thread_summary.attrs ->> 'throughAt')::timestamptz)
  on conflict ("conversation_id", "thread_id") do update
  set "summary" = excluded."summary",
    "model" = excluded."model",
    "message_count" = excluded."message_count",
    "through_at" = excluded."through_at",
    "updated_at" = now();
  return "better_supabase"."thread_summary"(v_conversation, upsert_thread_summary.thread);
end;
$$;
revoke execute on function "better_supabase"."upsert_thread_summary"(uuid, uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_thread_summary"(uuid, uuid, text, jsonb) to service_role;



-- Whether the caller reads conversation `id` (text, from a topic name).
create or replace function "better_supabase"."conversation_topic_allowed"(id text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when conversation_topic_allowed.id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then exists (select 1 from "better_supabase"."conversations" c where c."id" = conversation_topic_allowed.id::uuid)
    else false
  end
$$;
revoke execute on function "better_supabase"."conversation_topic_allowed"(text) from public, anon;
grant execute on function "better_supabase"."conversation_topic_allowed"(text) to authenticated, service_role;

create or replace function "better_supabase"."messaging_message_broadcast"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is not null and new."sent_at" is not null then
    perform realtime.send(
      jsonb_build_object('conversationId', new."conversation_id", 'messageId', new."id", 'threadId', new."thread_id"),
      case when tg_op = 'INSERT' or old."sent_at" is null then 'message' when new."archived_at" is not null then 'message_deleted' else 'message_updated' end,
      'messages:' || new."conversation_id"::text,
      true
    );
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_broadcast"() from public, anon, authenticated;
create trigger "bsb_messaging_message_broadcast" after insert or update on "better_supabase"."messages"
  for each row execute function "better_supabase"."messaging_message_broadcast"();

create policy bsb_messaging_receive on realtime.messages
  for select to authenticated
  using (realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "better_supabase"."conversation_topic_allowed"(substr((select realtime.topic()), 10)));
create policy bsb_messaging_broadcast on realtime.messages
  for insert to authenticated
  with check ((realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "better_supabase"."conversation_topic_allowed"(substr((select realtime.topic()), 10))) and (select better_supabase.actor_may_write()));

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."conversations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("better_supabase"."conversations"."tenant_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "better_supabase"."conversations"."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"("better_supabase"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("better_supabase"."conversations"."subject_type", "better_supabase"."conversations"."subject_id", 'read'), false)
      else false
    end))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."conversations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."conversations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."conversations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."conversation_members" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid())
  or exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."conversation_members" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."conversation_members" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."conversation_members" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."messages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."messages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."messages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."messages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."message_edits" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."message_edits" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."message_edits" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."message_edits" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."thread_reads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."thread_reads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."thread_reads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."thread_reads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."message_record_mentions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."message_record_mentions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."message_record_mentions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."message_record_mentions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."thread_summaries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."thread_summaries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."thread_summaries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."thread_summaries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "conversation_members_tenant_idx" on "better_supabase"."conversation_members" ("tenant_id");
create index "messages_tenant_idx" on "better_supabase"."messages" ("tenant_id");
create index "message_edits_tenant_idx" on "better_supabase"."message_edits" ("tenant_id");
create index "thread_reads_tenant_idx" on "better_supabase"."thread_reads" ("tenant_id");
create index "message_record_mentions_tenant_idx" on "better_supabase"."message_record_mentions" ("tenant_id");
create index "thread_summaries_tenant_idx" on "better_supabase"."thread_summaries" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."conversations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."thread_summaries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.messaging.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

-- Helpers for the module's policies and triggers have no entry point.


create or replace function "api"."can_conversation"(conversation uuid, action text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."can_conversation"($1, $2) $$;
revoke execute on function "api"."can_conversation"(uuid, text) from public, anon;
grant execute on function "api"."can_conversation"(uuid, text) to authenticated, service_role;

create or replace function "api"."open_conversation"(tenant uuid, kind text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."open_conversation"($1, $2, $3, $4) $$;
revoke execute on function "api"."open_conversation"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "api"."open_conversation"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

create or replace function "api"."create_conversation_members"(conversation uuid, users uuid[])
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."create_conversation_members"($1, $2) $$;
revoke execute on function "api"."create_conversation_members"(uuid, uuid[]) from public, anon;
grant execute on function "api"."create_conversation_members"(uuid, uuid[]) to authenticated, service_role;

create or replace function "api"."delete_conversation_member"(conversation uuid, member uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_conversation_member"($1, $2) $$;
revoke execute on function "api"."delete_conversation_member"(uuid, uuid) from public, anon;
grant execute on function "api"."delete_conversation_member"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."archive_conversation"(conversation uuid, archived boolean default true)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."archive_conversation"($1, $2) $$;
revoke execute on function "api"."archive_conversation"(uuid, boolean) from public, anon;
grant execute on function "api"."archive_conversation"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."list_conversations"(tenant uuid, kinds text[] default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_conversations"($1, $2, $3) $$;
revoke execute on function "api"."list_conversations"(uuid, text[], integer) from public, anon;
grant execute on function "api"."list_conversations"(uuid, text[], integer) to authenticated, service_role;

create or replace function "api"."page_conversations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_conversations"($1, $2) $$;
revoke execute on function "api"."page_conversations"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_conversations"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."get_conversation_summary"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_conversation_summary"($1) $$;
revoke execute on function "api"."get_conversation_summary"(uuid) from public, anon;
grant execute on function "api"."get_conversation_summary"(uuid) to authenticated, service_role;

create or replace function "api"."unread_counts"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."unread_counts"($1) $$;
revoke execute on function "api"."unread_counts"(uuid) from public, anon;
grant execute on function "api"."unread_counts"(uuid) to authenticated, service_role;

create or replace function "api"."mark_read"(conversation uuid, thread uuid default null, read_at timestamptz default null)
returns timestamptz
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."mark_read"($1, $2, $3) $$;
revoke execute on function "api"."mark_read"(uuid, uuid, timestamptz) from public, anon;
grant execute on function "api"."mark_read"(uuid, uuid, timestamptz) to authenticated, service_role;

create or replace function "api"."conversation_read_at"(conversation uuid, member uuid default null)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."conversation_read_at"($1, $2) $$;
revoke execute on function "api"."conversation_read_at"(uuid, uuid) from public, anon;
grant execute on function "api"."conversation_read_at"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."set_conversation_notify"(conversation uuid, level text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_conversation_notify"($1, $2) $$;
revoke execute on function "api"."set_conversation_notify"(uuid, text) from public, anon;
grant execute on function "api"."set_conversation_notify"(uuid, text) to authenticated, service_role;

create or replace function "api"."set_typing"(conversation uuid, typing boolean default true, actor text default null)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_typing"($1, $2, $3) $$;
revoke execute on function "api"."set_typing"(uuid, boolean, text) from public, anon;
grant execute on function "api"."set_typing"(uuid, boolean, text) to authenticated, service_role;

create or replace function "api"."messaging_file_anchor_valid"(anchor jsonb)
returns boolean
language sql
immutable
security invoker
set search_path = ''
as $$ select "better_supabase"."messaging_file_anchor_valid"($1) $$;
revoke execute on function "api"."messaging_file_anchor_valid"(jsonb) from public, anon;
grant execute on function "api"."messaging_file_anchor_valid"(jsonb) to authenticated, service_role;

create or replace function "api"."list_record_mentions"(subject_type text, subject_id text, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_record_mentions"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_record_mentions"(text, text, timestamptz, uuid, integer) from public, anon;
grant execute on function "api"."list_record_mentions"(text, text, timestamptz, uuid, integer) to authenticated, service_role;

create or replace function "api"."send_message"(conversation uuid, body text, attrs jsonb default '{}', attachments uuid[] default '{}')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."send_message"($1, $2, $3, $4) $$;
revoke execute on function "api"."send_message"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "api"."send_message"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

create or replace function "api"."publish_due_messages"(max_rows integer default 100)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."publish_due_messages"($1) $$;
revoke execute on function "api"."publish_due_messages"(integer) from public, anon, authenticated;
grant execute on function "api"."publish_due_messages"(integer) to service_role;

create or replace function "api"."edit_message"(message uuid, body text, attrs jsonb default '{}')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."edit_message"($1, $2, $3) $$;
revoke execute on function "api"."edit_message"(uuid, text, jsonb) from public, anon;
grant execute on function "api"."edit_message"(uuid, text, jsonb) to authenticated, service_role;

create or replace function "api"."delete_message"(message uuid)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."delete_message"($1) $$;
revoke execute on function "api"."delete_message"(uuid) from public, anon;
grant execute on function "api"."delete_message"(uuid) to authenticated, service_role;

create or replace function "api"."pin_message"(message uuid, pinned boolean default true)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."pin_message"($1, $2) $$;
revoke execute on function "api"."pin_message"(uuid, boolean) from public, anon;
grant execute on function "api"."pin_message"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."resolve_message"(message uuid, resolved boolean default true)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."resolve_message"($1, $2) $$;
revoke execute on function "api"."resolve_message"(uuid, boolean) from public, anon;
grant execute on function "api"."resolve_message"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."list_messages"(conversation uuid, after timestamptz default null, after_id uuid default null, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_messages"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "api"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) to authenticated, service_role;

create or replace function "api"."list_replies"(message uuid, after timestamptz default null, after_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_replies"($1, $2, $3, $4) $$;
revoke execute on function "api"."list_replies"(uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "api"."list_replies"(uuid, timestamptz, uuid, integer) to authenticated, service_role;

create or replace function "api"."list_file_anchors"(attachment uuid, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_file_anchors"($1, $2) $$;
revoke execute on function "api"."list_file_anchors"(uuid, integer) from public, anon;
grant execute on function "api"."list_file_anchors"(uuid, integer) to authenticated, service_role;

create or replace function "api"."get_message"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_message"($1) $$;
revoke execute on function "api"."get_message"(uuid) from public, anon;
grant execute on function "api"."get_message"(uuid) to authenticated, service_role;

create or replace function "api"."list_message_edits"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_message_edits"($1) $$;
revoke execute on function "api"."list_message_edits"(uuid) from public, anon;
grant execute on function "api"."list_message_edits"(uuid) to authenticated, service_role;

create or replace function "api"."list_pinned_messages"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_pinned_messages"($1) $$;
revoke execute on function "api"."list_pinned_messages"(uuid) from public, anon;
grant execute on function "api"."list_pinned_messages"(uuid) to authenticated, service_role;

create or replace function "api"."thread_summary"(conversation uuid default null, thread uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."thread_summary"($1, $2) $$;
revoke execute on function "api"."thread_summary"(uuid, uuid) from public, anon;
grant execute on function "api"."thread_summary"(uuid, uuid) to authenticated, service_role;

create or replace function "api"."upsert_thread_summary"(conversation uuid, thread uuid, summary text, attrs jsonb default '{}')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."upsert_thread_summary"($1, $2, $3, $4) $$;
revoke execute on function "api"."upsert_thread_summary"(uuid, uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "api"."upsert_thread_summary"(uuid, uuid, text, jsonb) to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block-data messaging
-- @bsb-hash sha256:0e83164dcae527ea8ccd68b098e66804716ec959ac685c126b9100c721b4a768
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('messaging', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block messaging@2 managed
-- @bsb-hash sha256:22825e2eb414f071c7f0edcf9ee8fb6117b2e97567a10ede2c3715e9363588c8
-- Conversations and messages shared by channels, record discussions and the inbox: channels, direct and group messages, one conversation per record, members with read markers and notification levels, threads, mentions, edits with history, pins, resolved threads, scheduled sends, files and reactions. Members, the tenant or the record's readers read a conversation; Realtime pings carry ids only.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Messaging: conversations (channels, direct and group messages, one per
-- record, the inbox's) with members, messages with threads, mentions, edits,
-- pins and resolution, scheduled sends and read markers. Writes go through
-- the functions; Realtime pings carry ids only.

-- better_supabase.conversations is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."conversations" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."conversations" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."conversations" add column if not exists "kind" text constraint bsb_conversations_kind_check check ("kind" in ('channel', 'dm', 'group_dm', 'subject', 'inbox'));
alter table "better_supabase"."conversations" add column if not exists "access" text not null default 'members' constraint bsb_conversations_access_check check ("access" in ('members', 'tenant', 'subject'));
alter table "better_supabase"."conversations" add column if not exists "subject_type" text;
alter table "better_supabase"."conversations" add column if not exists "subject_id" text;
alter table "better_supabase"."conversations" add column if not exists "title" text constraint bsb_conversations_title_check check ("title" is null or length("title") >= 1 and length("title") <= 200);
alter table "better_supabase"."conversations" add column if not exists "member_key" text;
alter table "better_supabase"."conversations" add column if not exists "created_by" uuid;
alter table "better_supabase"."conversations" add column if not exists "last_message_at" timestamptz;
alter table "better_supabase"."conversations" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."conversations" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."conversations" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "conversations_id_idx" on "better_supabase"."conversations" ("id");
create unique index if not exists messaging_conversations_subject_idx on "better_supabase"."conversations" ("tenant_id", "subject_type", "subject_id") where "kind" = 'subject';
create index if not exists messaging_conversations_subject_lookup_idx on "better_supabase"."conversations" ("subject_type", "subject_id") where "kind" = 'subject';
create unique index if not exists messaging_conversations_member_key_idx on "better_supabase"."conversations" ("tenant_id", "kind", "member_key") where "member_key" is not null;
create index if not exists messaging_conversations_list_idx on "better_supabase"."conversations" ("tenant_id", "last_message_at" desc nulls last, "id");
alter table "better_supabase"."conversations" enable row level security;
grant select on "better_supabase"."conversations" to authenticated;
grant all on "better_supabase"."conversations" to service_role;

-- better_supabase.conversation_members is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."conversation_members" add column if not exists "conversation_id" uuid references "better_supabase"."conversations" ("id") on delete cascade;
alter table "better_supabase"."conversation_members" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."conversation_members" add column if not exists "user_id" uuid;
alter table "better_supabase"."conversation_members" add column if not exists "role" text not null default 'member' constraint bsb_conversation_members_role_check check ("role" in ('owner', 'member'));
alter table "better_supabase"."conversation_members" add column if not exists "notify" text not null default 'all' constraint bsb_conversation_members_notify_check check ("notify" in ('all', 'mentions', 'none'));
alter table "better_supabase"."conversation_members" add column if not exists "last_read_at" timestamptz;
alter table "better_supabase"."conversation_members" add column if not exists "joined_at" timestamptz not null default now();
create unique index if not exists "conversation_members_conversation_id_user_id_key" on "better_supabase"."conversation_members" ("conversation_id", "user_id");
create index if not exists messaging_members_user_idx on "better_supabase"."conversation_members" ("user_id", "tenant_id");
alter table "better_supabase"."conversation_members" enable row level security;
grant select on "better_supabase"."conversation_members" to authenticated;
grant all on "better_supabase"."conversation_members" to service_role;

-- Membership for the conversation policy. It runs as its owner, because the
-- members policy reads conversations and would call it again.
create or replace function "better_supabase"."is_conversation_member"(conversation uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."conversation_members" m
    where m."conversation_id" = is_conversation_member.conversation and m."user_id" = auth.uid()
  )
$$;
revoke execute on function "better_supabase"."is_conversation_member"(uuid) from public, anon;
grant execute on function "better_supabase"."is_conversation_member"(uuid) to authenticated, service_role;
create policy bsb_conversations_select on "better_supabase"."conversations"
  for select to authenticated
  using (("better_supabase"."conversations"."tenant_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "better_supabase"."conversations"."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"("better_supabase"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("better_supabase"."conversations"."subject_type", "better_supabase"."conversations"."subject_id", 'read'), false)
      else false
    end));
create policy bsb_conversation_members_select on "better_supabase"."conversation_members"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  or exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

-- better_supabase.messages is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."messages" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."messages" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."messages" add column if not exists "conversation_id" uuid references "better_supabase"."conversations" ("id") on delete cascade;
alter table "better_supabase"."messages" add column if not exists "parent_id" uuid references "better_supabase"."messages" ("id") on delete set null;
alter table "better_supabase"."messages" add column if not exists "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade;
alter table "better_supabase"."messages" add column if not exists "author_id" uuid;
alter table "better_supabase"."messages" add column if not exists "author_kind" text;
alter table "better_supabase"."messages" add column if not exists "author_name" text;
alter table "better_supabase"."messages" add column if not exists "kind" text not null default 'message' constraint bsb_messages_kind_check check ("kind" in ('message', 'note'));
alter table "better_supabase"."messages" add column if not exists "body" text not null default '' constraint bsb_messages_body_check check (length("body") <= 40000);
alter table "better_supabase"."messages" add column if not exists "document" jsonb;
alter table "better_supabase"."messages" add column if not exists "anchor" jsonb;
alter table "better_supabase"."messages" add column if not exists "mentions" uuid[] not null default '{}';
alter table "better_supabase"."messages" add column if not exists "mention_scope" text constraint bsb_messages_mention_scope_check check ("mention_scope" in ('channel', 'here'));
alter table "better_supabase"."messages" add column if not exists "broadcast" boolean not null default false;
alter table "better_supabase"."messages" add column if not exists "reply_count" integer not null default 0;
alter table "better_supabase"."messages" add column if not exists "last_reply_at" timestamptz;
alter table "better_supabase"."messages" add column if not exists "reply_user_ids" uuid[] not null default '{}';
alter table "better_supabase"."messages" add column if not exists "pinned_at" timestamptz;
alter table "better_supabase"."messages" add column if not exists "pinned_by" uuid;
alter table "better_supabase"."messages" add column if not exists "resolved_at" timestamptz;
alter table "better_supabase"."messages" add column if not exists "resolved_by" uuid;
alter table "better_supabase"."messages" add column if not exists "scheduled_at" timestamptz;
alter table "better_supabase"."messages" add column if not exists "sent_at" timestamptz;
alter table "better_supabase"."messages" add column if not exists "edited_at" timestamptz;
alter table "better_supabase"."messages" add column if not exists "archived_at" timestamptz;
alter table "better_supabase"."messages" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "messages_id_idx" on "better_supabase"."messages" ("id");
alter table "better_supabase"."messages" add column if not exists "author_kind" text;
alter table "better_supabase"."messages" add column if not exists "author_name" text;
create index if not exists messaging_messages_conversation_idx on "better_supabase"."messages" ("conversation_id", "sent_at", "id") where "thread_id" is null or "broadcast";
create index if not exists messaging_messages_conversation_all_idx on "better_supabase"."messages" ("conversation_id");
create index if not exists messaging_messages_thread_idx on "better_supabase"."messages" ("thread_id", "sent_at", "id") where "thread_id" is not null;
create index if not exists messaging_messages_parent_idx on "better_supabase"."messages" ("parent_id") where "parent_id" is not null;
create index if not exists messaging_messages_author_idx on "better_supabase"."messages" ("author_id");
create index if not exists messaging_messages_due_idx on "better_supabase"."messages" ("scheduled_at") where "sent_at" is null;
create index if not exists messaging_messages_file_anchor_idx on "better_supabase"."messages" (("anchor" ->> 'attachmentId')) where "anchor" ->> 'kind' = 'file';
create index if not exists messaging_messages_pinned_idx on "better_supabase"."messages" ("conversation_id", "pinned_at" desc) where "pinned_at" is not null;
alter table "better_supabase"."messages" enable row level security;
grant select on "better_supabase"."messages" to authenticated;
grant all on "better_supabase"."messages" to service_role;

-- A message shows to whoever reads its conversation once it is sent; a
-- scheduled one shows to its author only.

create policy bsb_messages_select on "better_supabase"."messages"
  for select to authenticated
  using (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

-- better_supabase.message_edits is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."message_edits" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."message_edits" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."message_edits" add column if not exists "message_id" uuid references "better_supabase"."messages" ("id") on delete cascade;
alter table "better_supabase"."message_edits" add column if not exists "body" text;
alter table "better_supabase"."message_edits" add column if not exists "document" jsonb;
alter table "better_supabase"."message_edits" add column if not exists "edited_by" uuid;
alter table "better_supabase"."message_edits" add column if not exists "edited_at" timestamptz not null default now();
create index if not exists "message_edits_id_idx" on "better_supabase"."message_edits" ("id");
create index if not exists messaging_edits_message_idx on "better_supabase"."message_edits" ("message_id", "edited_at");
alter table "better_supabase"."message_edits" enable row level security;
grant select on "better_supabase"."message_edits" to authenticated;
grant all on "better_supabase"."message_edits" to service_role;
create policy bsb_message_edits_select on "better_supabase"."message_edits"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"));

-- Where a user has read to, per conversation (thread null) or per thread
-- root. Members keep the conversation marker on their member row too; a
-- record's thread has no members, so its readers keep it here.
-- better_supabase.thread_reads is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."thread_reads" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."thread_reads" add column if not exists "user_id" uuid;
alter table "better_supabase"."thread_reads" add column if not exists "conversation_id" uuid references "better_supabase"."conversations" ("id") on delete cascade;
alter table "better_supabase"."thread_reads" add column if not exists "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade;
alter table "better_supabase"."thread_reads" add column if not exists "last_read_at" timestamptz not null default now();
create unique index if not exists "thread_reads_user_id_conversation_id_thread_id_key" on "better_supabase"."thread_reads" ("user_id", "conversation_id", "thread_id") nulls not distinct;
create index if not exists messaging_reads_conversation_idx on "better_supabase"."thread_reads" ("conversation_id");
create index if not exists messaging_reads_thread_idx on "better_supabase"."thread_reads" ("thread_id");
alter table "better_supabase"."thread_reads" enable row level security;
grant select on "better_supabase"."thread_reads" to authenticated;
grant all on "better_supabase"."thread_reads" to service_role;
create policy bsb_thread_reads_select on "better_supabase"."thread_reads"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The records a sent message mentions, for a record's backlinks. A row shows
-- with its message; list_record_mentions also asks can_subject on the record.
-- better_supabase.message_record_mentions is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."message_record_mentions" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."message_record_mentions" add column if not exists "message_id" uuid references "better_supabase"."messages" ("id") on delete cascade;
alter table "better_supabase"."message_record_mentions" add column if not exists "conversation_id" uuid references "better_supabase"."conversations" ("id") on delete cascade;
alter table "better_supabase"."message_record_mentions" add column if not exists "subject_type" text;
alter table "better_supabase"."message_record_mentions" add column if not exists "subject_id" text;
alter table "better_supabase"."message_record_mentions" add column if not exists "created_at" timestamptz not null default now();
create unique index if not exists "message_record_mentions_message_id_subject_type_subject_id_key" on "better_supabase"."message_record_mentions" ("message_id", "subject_type", "subject_id");
create index if not exists messaging_record_mentions_subject_idx on "better_supabase"."message_record_mentions" ("subject_type", "subject_id", "created_at" desc, "message_id");
create index if not exists messaging_record_mentions_conversation_idx on "better_supabase"."message_record_mentions" ("conversation_id");
alter table "better_supabase"."message_record_mentions" enable row level security;
grant select on "better_supabase"."message_record_mentions" to authenticated;
grant all on "better_supabase"."message_record_mentions" to service_role;
create policy bsb_message_record_mentions_select on "better_supabase"."message_record_mentions"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"));

-- A thread's or a conversation's summary, which the service role writes
-- through upsert_thread_summary. It shows to whoever reads the conversation.
-- better_supabase.thread_summaries is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."thread_summaries" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."thread_summaries" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."thread_summaries" add column if not exists "conversation_id" uuid references "better_supabase"."conversations" ("id") on delete cascade;
alter table "better_supabase"."thread_summaries" add column if not exists "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade;
alter table "better_supabase"."thread_summaries" add column if not exists "summary" text constraint bsb_thread_summaries_summary_check check (char_length("summary") >= 1 and char_length("summary") <= 20000);
alter table "better_supabase"."thread_summaries" add column if not exists "model" text constraint bsb_thread_summaries_model_check check (char_length("model") <= 200);
alter table "better_supabase"."thread_summaries" add column if not exists "message_count" integer not null default 0 constraint bsb_thread_summaries_message_count_check check ("message_count" >= 0);
alter table "better_supabase"."thread_summaries" add column if not exists "through_at" timestamptz;
alter table "better_supabase"."thread_summaries" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."thread_summaries" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "thread_summaries_id_idx" on "better_supabase"."thread_summaries" ("id");
create unique index if not exists "thread_summaries_conversation_id_thread_id_key" on "better_supabase"."thread_summaries" ("conversation_id", "thread_id") nulls not distinct;
create index if not exists messaging_thread_summaries_thread_idx on "better_supabase"."thread_summaries" ("thread_id");
alter table "better_supabase"."thread_summaries" enable row level security;
grant select on "better_supabase"."thread_summaries" to authenticated;
grant all on "better_supabase"."thread_summaries" to service_role;
create policy bsb_thread_summaries_select on "better_supabase"."thread_summaries"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

-- Keeps the thread root's reply count, last reply and first three repliers,
-- and the conversation's last message time, as a reply is sent or deleted.
create or replace function "better_supabase"."messaging_message_written"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new."sent_at" is null then
    return null;
  end if;
  if tg_op = 'INSERT' or old."sent_at" is null then
    update "better_supabase"."conversations" c set "last_message_at" = greatest(coalesce(c."last_message_at", new."sent_at"), new."sent_at"), "updated_at" = now()
    where c."id" = new."conversation_id";
  end if;
  if new."thread_id" is not null and (tg_op = 'INSERT' or old."sent_at" is null or new."archived_at" is distinct from old."archived_at") then
    -- A reply that is sent live and not deleted adds to the root's rollup in
    -- place. A delete, a restore or a reply that is not newer than the rollup's
    -- newest (a copied thread carries its counts, replies of one transaction share
    -- a time) asks the replies again (ADR 0644).
    if new."archived_at" is null and (tg_op = 'INSERT' or old."sent_at" is null) then
      update "better_supabase"."messages" r set
        "reply_count" = r."reply_count" + 1,
        "last_reply_at" = greatest(r."last_reply_at", new."sent_at"),
        "reply_user_ids" = case
          when new."author_id" is null or new."author_id" = any (r."reply_user_ids") or cardinality(r."reply_user_ids") >= 3 then r."reply_user_ids"
          else r."reply_user_ids" || new."author_id"
        end
      where r."id" = new."thread_id"
        and (r."last_reply_at" is null or r."last_reply_at" < new."sent_at");
      if found then
        return null;
      end if;
    end if;
    update "better_supabase"."messages" r set
      "reply_count" = (select count(*) from "better_supabase"."messages" x where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null),
      "last_reply_at" = (select max(x."sent_at") from "better_supabase"."messages" x where x."thread_id" = r."id" and x."archived_at" is null),
      "reply_user_ids" = array(
        select y.u from (
          select x."author_id" as u, min(x."sent_at") as first
          from "better_supabase"."messages" x
          where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null and x."author_id" is not null
          group by x."author_id"
        ) y order by y.first limit 3
      )
    where r."id" = new."thread_id";
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_written"() from public, anon, authenticated;
create trigger "bsb_messaging_message_written" after insert or update of "sent_at", "archived_at" on "better_supabase"."messages"
  for each row execute function "better_supabase"."messaging_message_written"();




-- The messages of ids the caller may read, as their owner: each distinct
-- conversation of ids is checked once, so a read never weighs every
-- conversation the caller can see. A sent message shows to the
-- conversation's readers, an unsent one to its author.
create or replace function "better_supabase"."messaging_message_rows"(ids uuid[])
returns setof "better_supabase"."messages"
language sql
stable
security definer
set search_path = ''
as $$
  select m.* from "better_supabase"."messages" m
  where m."id" = any (messaging_message_rows.ids)
    and m."conversation_id" = any (array(
      select c."id" from "better_supabase"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from "better_supabase"."messages" v where v."id" = any (messaging_message_rows.ids)))
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end))
    ))
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or ((m."sent_at" is not null or m."author_id" = (select auth.uid()))))
$$;
revoke execute on function "better_supabase"."messaging_message_rows"(uuid[]) from public, anon;
grant execute on function "better_supabase"."messaging_message_rows"(uuid[]) to authenticated, service_role;

-- The messages of ids the caller may read, oldest first, each with its
-- author, files and reactions when those modules are installed. The rows
-- come from messaging_message_rows, and the conversations they belong to
-- are read once more under the caller's policies.
create or replace function "better_supabase"."messaging_messages_json"(ids uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with checked as materialized (
    select m.* from "better_supabase"."messaging_message_rows"(messaging_messages_json.ids) m
  ),
  page_rows as (
    select k.* from checked k
    where k."conversation_id" = any (array(
      select c."id" from "better_supabase"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from checked v))
    ))
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x
$$;
revoke execute on function "better_supabase"."messaging_messages_json"(uuid[]) from public, anon;
grant execute on function "better_supabase"."messaging_messages_json"(uuid[]) to authenticated, service_role;

-- messaging_messages_json without any access check, for a security definer
-- function that has already checked the caller reads every conversation of
-- ids. Never grant it to anon or authenticated: it returns any message,
-- sent or not, with its files and reactions.
create or replace function "better_supabase"."messaging_messages_json_unchecked"(ids uuid[])
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with page_rows as (
    select m.* from "better_supabase"."messages" m where m."id" = any (messaging_messages_json_unchecked.ids)
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x
$$;
revoke execute on function "better_supabase"."messaging_messages_json_unchecked"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."messaging_messages_json_unchecked"(uuid[]) to service_role;

-- Runs once a message is sent (now or when its schedule comes due): the
-- event, the notifications and the after hook.
create or replace function "better_supabase"."messaging_message_sent"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
  v_conv "better_supabase"."conversations";
begin
  select * into v_msg from "better_supabase"."messages" m where m."id" = messaging_message_sent.message;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = v_msg."conversation_id";
  perform "better_supabase"."index_record_mentions"(v_msg."id");
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_send"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_sent"(uuid) from public, anon, authenticated;

-- Whether the caller may act on a conversation: read it, send to it (the send
-- key, and membership unless anyone in the tenant may post), or moderate it.
create or replace function "better_supabase"."can_conversation"(conversation uuid, action text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
begin
  select * into v_conv from "better_supabase"."conversations" c
  where c."id" = can_conversation.conversation
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', c."tenant_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end));
  if not found then
    return false;
  end if;
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    return true;
  end if;
  case can_conversation.action
    when 'read' then
      return true;
    when 'send' then
      return v_conv."archived_at" is null
        and ((coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.send'), false)
        and (v_conv."access" <> 'members' or "better_supabase"."is_conversation_member"(v_conv."id"))));
    when 'moderate' then
      return coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.moderate'), false);
    else
      return false;
  end case;
end;
$$;
revoke execute on function "better_supabase"."can_conversation"(uuid, text) from public, anon;
grant execute on function "better_supabase"."can_conversation"(uuid, text) to authenticated, service_role;

-- Opens a conversation. kind channel: attrs.title, attrs.access ('members'
-- for a private one, 'tenant' for one anyone in the tenant reads). kind dm or
-- group_dm: the caller and members, one conversation per member set. kind
-- subject: attrs.subjectType and attrs.subjectId, one conversation per
-- record, read by whoever reads the record. Returns the conversation.
create or replace function "better_supabase"."open_conversation"(tenant uuid, kind text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_users uuid[];
  v_key text;
  v_id uuid;
  v_access text;
  v_conv "better_supabase"."conversations";
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_conversation.tenant, 'messages.send'), false)) then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  v_users := array(
    select distinct x from unnest(coalesce(open_conversation.members, '{}') || case when auth.uid() is null then '{}'::uuid[] else array[auth.uid()] end) x
    where x is not null order by 1
  );
  if exists (
    select 1 from unnest(v_users) x
    where not coalesce(better_supabase.can_user(x, 'tenant', open_conversation.tenant, 'messages.read'), false)
  ) then
    raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
  end if;
  case open_conversation.kind
    when 'dm', 'group_dm' then
      if open_conversation.kind = 'dm' and cardinality(v_users) not in (1, 2) then
        raise exception 'a direct message has one or two people' using errcode = '22023', hint = 'MESSAGING_DM_MEMBERS';
      end if;
      if open_conversation.kind = 'group_dm' and cardinality(v_users) not between 3 and 9 then
        raise exception 'a group message has three to nine people' using errcode = '22023', hint = 'MESSAGING_GROUP_MEMBERS';
      end if;
      v_key := array_to_string(v_users, ',');
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind"::text = open_conversation.kind and c."member_key" = v_key;
      v_access := 'members';
    when 'subject' then
      if nullif(open_conversation.attrs ->> 'subjectType', '') is null or nullif(open_conversation.attrs ->> 'subjectId', '') is null then
        raise exception 'a record conversation needs attrs.subjectType and attrs.subjectId' using errcode = '22023', hint = 'MESSAGING_SUBJECT_REQUIRED';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(open_conversation.attrs ->> 'subjectType', open_conversation.attrs ->> 'subjectId', 'read'), false)) then
        raise exception 'no such record you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      -- A record with a tenant column takes conversations in its own tenant only.
      if coalesce(null::text <> open_conversation.tenant::text, false) then
        raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind" = 'subject'
        and c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId';
      v_access := 'subject';
      v_users := '{}';
    when 'channel' then
      v_access := coalesce(open_conversation.attrs ->> 'access', 'members');
      if v_access not in ('members', 'tenant') then
        raise exception 'a channel''s access is members or tenant' using errcode = '22023', hint = 'MESSAGING_ACCESS_INVALID';
      end if;
    when 'inbox' then
      if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
        raise exception 'the inbox opens its own conversations' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
      end if;
      v_access := 'members';
    else
      raise exception 'kind is channel, dm, group_dm, subject or inbox' using errcode = '22023', hint = 'MESSAGING_KIND_INVALID';
  end case;
  if v_id is null then
    begin
      insert into "better_supabase"."conversations" ("tenant_id", "kind", "access", "subject_type", "subject_id", "title", "member_key", "created_by")
      values (open_conversation.tenant, better_supabase.as_column_type(open_conversation.kind, (null::"better_supabase"."conversations")."kind"), better_supabase.as_column_type(v_access, (null::"better_supabase"."conversations")."access"),
        nullif(open_conversation.attrs ->> 'subjectType', ''), nullif(open_conversation.attrs ->> 'subjectId', ''),
        nullif(trim(open_conversation.attrs ->> 'title'), ''), v_key, auth.uid())
      returning "id" into v_id;
      v_created := true;
    exception when unique_violation then
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."tenant_id" = open_conversation.tenant and c."kind"::text = open_conversation.kind
        and (c."member_key" = v_key or (c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId'));
    when check_violation then
      raise exception 'a conversation field has an invalid value' using errcode = '22023', hint = 'MESSAGING_CONVERSATION_INVALID';
    end;
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = v_id;
  if v_created then
    insert into "better_supabase"."conversation_members" ("conversation_id", "tenant_id", "user_id", "role")
    select v_id, open_conversation.tenant, x, better_supabase.as_column_type(case when x = auth.uid() then 'owner' else 'member' end, (null::"better_supabase"."conversation_members")."role") from unnest(v_users) x
    on conflict do nothing;
    null;
  end if;
  return to_jsonb(v_conv);
end;
$$;
revoke execute on function "better_supabase"."open_conversation"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."open_conversation"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Adds members. A member adds others to a members-only conversation, anyone
-- who reads a tenant one joins it (users is the caller), and a moderator adds
-- anyone. Direct messages keep their members. Returns how many joined.
create or replace function "better_supabase"."create_conversation_members"(conversation uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_user uuid;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = create_conversation_members.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm', 'subject') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or ("better_supabase"."can_conversation"(v_conv."id", 'send') and (v_conv."access" = 'members' or coalesce(create_conversation_members.users <@ array[auth.uid()], false)))
    or (v_conv."access" = 'tenant' and v_conv."archived_at" is null and coalesce(create_conversation_members.users <@ array[auth.uid()], false))) then
    raise exception 'not allowed to add members here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_user in select distinct x from unnest(create_conversation_members.users) x where x is not null loop
    if not coalesce(better_supabase.can_user(v_user, 'tenant', v_conv."tenant_id", 'messages.read'), false) then
      raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
    end if;
    insert into "better_supabase"."conversation_members" ("conversation_id", "tenant_id", "user_id")
    values (v_conv."id", v_conv."tenant_id", v_user)
    on conflict do nothing;
    if found then
      v_added := v_added + 1;
      null;
    end if;
  end loop;
  return v_added;
end;
$$;
revoke execute on function "better_supabase"."create_conversation_members"(uuid, uuid[]) from public, anon;
grant execute on function "better_supabase"."create_conversation_members"(uuid, uuid[]) to authenticated, service_role;

-- Removes a member: the member leaves, or a moderator or the conversation's
-- owner removes them.
create or replace function "better_supabase"."delete_conversation_member"(conversation uuid, member uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = delete_conversation_member.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or coalesce(delete_conversation_member.member = auth.uid(), false)
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to remove this member' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  delete from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = delete_conversation_member.member;
  if not found then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_conversation_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."delete_conversation_member"(uuid, uuid) to authenticated, service_role;

-- Archives a conversation (read-only from then on) or restores it: its owner
-- or a moderator.
create or replace function "better_supabase"."archive_conversation"(conversation uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_was timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = archive_conversation.conversation;
  v_was := v_conv."archived_at";
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or coalesce(v_conv."created_by" = auth.uid(), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to archive this conversation' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "better_supabase"."conversations" c
  set "archived_at" = case when archive_conversation.archived then coalesce(c."archived_at", now()) end, "updated_at" = now()
  where c."id" = v_conv."id"
  returning * into v_conv;
  if archive_conversation.archived then
    null;
  elsif v_was is not null then
    null;
  end if;
  return archive_conversation.archived;
end;
$$;
revoke execute on function "better_supabase"."archive_conversation"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_conversation"(uuid, boolean) to authenticated, service_role;

-- The caller's conversations, latest message first: those they are a member
-- of, with kinds when given. Each has unread, the caller's unread top-level
-- messages, and mentions, how many of those mention them.
create or replace function "better_supabase"."list_conversations"(tenant uuid, kinds text[] default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(
    to_jsonb(c) || jsonb_build_object(
      'unread', u.unread,
      'mentions', u.mentions,
      'lastReadAt', k."last_read_at",
      'notify', k."notify"
    ) order by c."last_message_at" desc nulls last, c."id"), '[]'::jsonb)
  from (
    select c.* from "better_supabase"."conversations" c
    join "better_supabase"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
    where c."tenant_id" = list_conversations.tenant
      and (list_conversations.kinds is null or c."kind"::text = any (list_conversations.kinds))
    order by c."last_message_at" desc nulls last, c."id"
    limit least(greatest(coalesce(list_conversations.max_rows, 100), 1), 500)
  ) c
  join "better_supabase"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "better_supabase"."messages" m
    where m."conversation_id" = c."id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
$$;
revoke execute on function "better_supabase"."list_conversations"(uuid, text[], integer) from public, anon;
grant execute on function "better_supabase"."list_conversations"(uuid, text[], integer) to authenticated, service_role;

-- The caller's conversations as a keyset page (ADR 1077), latest message
-- first. filters is { kind (a value or a list; every kind but inbox when
-- left out), search (title), sort (lastMessageAt, createdAt, title),
-- direction, facet (kind), count, limit, after, paged, total,
-- totalCap }. Each row carries unread and mentions as list_conversations does.
create or replace function "better_supabase"."page_conversations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_conversations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'MESSAGING_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind"::text)::text end) as v
      from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'createdAt', 'title') then
    raise exception 'sort is one of lastMessageAt, createdAt, title' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(coalesce(x."title", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."title", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."title", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."title", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."title", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."title", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."conversations" x
      where x."tenant_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or x."kind"::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_conversations"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_conversations"(uuid, jsonb) to authenticated, service_role;

-- One conversation the caller is a member of, as list_conversations returns it, or null.
create or replace function "better_supabase"."get_conversation_summary"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(c) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
    )
  from "better_supabase"."conversations" c
  where c."id" = get_conversation_summary.conversation
    and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
$$;
revoke execute on function "better_supabase"."get_conversation_summary"(uuid) from public, anon;
grant execute on function "better_supabase"."get_conversation_summary"(uuid) to authenticated, service_role;

-- Unread top-level messages and mentions per member conversation of the
-- caller in a tenant: { conversationId: { unread, mentions } }, for badges.
create or replace function "better_supabase"."unread_counts"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(k."conversation_id"::text, jsonb_build_object('unread', u.unread, 'mentions', u.mentions)), '{}'::jsonb)
  from "better_supabase"."conversation_members" k
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "better_supabase"."messages" m
    where m."conversation_id" = k."conversation_id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
  where k."user_id" = auth.uid()
    and k."tenant_id" = unread_counts.tenant
    and u.unread > 0
$$;
revoke execute on function "better_supabase"."unread_counts"(uuid) from public, anon;
grant execute on function "better_supabase"."unread_counts"(uuid) to authenticated, service_role;

-- Marks a conversation (thread null) or a thread read up to read_at, default
-- now. A member's conversation marker lives on their member row; everyone
-- else's, and every thread marker, in thread_reads. Markers only move forward.
create or replace function "better_supabase"."mark_read"(conversation uuid, thread uuid default null, read_at timestamptz default null)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_at timestamptz := least(coalesce(mark_read.read_at, now()), now());
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'sign in to mark messages read' using errcode = '42501', hint = 'MESSAGING_SIGNED_OUT';
  end if;
  select c."tenant_id" into v_tenant from "better_supabase"."conversations" c where c."id" = mark_read.conversation;
  if v_tenant is null or not "better_supabase"."can_conversation"(mark_read.conversation, 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if mark_read.thread is null then
    update "better_supabase"."conversation_members" k set "last_read_at" = greatest(coalesce(k."last_read_at", v_at), v_at)
    where k."conversation_id" = mark_read.conversation and k."user_id" = auth.uid();
    if found then
      return v_at;
    end if;
  elsif not exists (select 1 from "better_supabase"."messages" m where m."id" = mark_read.thread and m."conversation_id" = mark_read.conversation and m."thread_id" is null) then
    raise exception 'no such thread in this conversation' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  insert into "better_supabase"."thread_reads" ("tenant_id", "user_id", "conversation_id", "thread_id", "last_read_at")
  values (v_tenant, auth.uid(), mark_read.conversation, mark_read.thread, v_at)
  on conflict ("user_id", "conversation_id", "thread_id")
  do update set "last_read_at" = greatest("better_supabase"."thread_reads"."last_read_at", excluded."last_read_at");
  return v_at;
end;
$$;
revoke execute on function "better_supabase"."mark_read"(uuid, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."mark_read"(uuid, uuid, timestamptz) to authenticated, service_role;

-- Where user (default the caller) has read a conversation to: the member
-- marker, else the thread_reads one. For counters such as record_summary.
create or replace function "better_supabase"."conversation_read_at"(conversation uuid, member uuid default null)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = conversation_read_at.conversation and k."user_id" = coalesce(conversation_read_at.member, auth.uid())),
    (select r."last_read_at" from "better_supabase"."thread_reads" r where r."conversation_id" = conversation_read_at.conversation and r."user_id" = coalesce(conversation_read_at.member, auth.uid()) and r."thread_id" is null)
  )
$$;
revoke execute on function "better_supabase"."conversation_read_at"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."conversation_read_at"(uuid, uuid) to authenticated, service_role;

-- Sets how a member hears of a conversation: all, mentions or none.
create or replace function "better_supabase"."set_conversation_notify"(conversation uuid, level text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if set_conversation_notify.level not in ('all', 'mentions', 'none') then
    raise exception 'level is all, mentions or none' using errcode = '22023', hint = 'MESSAGING_NOTIFY_INVALID';
  end if;
  update "better_supabase"."conversation_members" k set "notify" = better_supabase.as_column_type(set_conversation_notify.level, (null::"better_supabase"."conversation_members")."notify")
  where k."conversation_id" = set_conversation_notify.conversation and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."set_conversation_notify"(uuid, text) from public, anon;
grant execute on function "better_supabase"."set_conversation_notify"(uuid, text) to authenticated, service_role;

-- Broadcasts that the caller is typing (or stopped) on the conversation's
-- private topic, for clients that don't send the broadcast themselves. The
-- service names who types in actor (a bot's name), default 'bot'.

create or replace function "better_supabase"."set_typing"(conversation uuid, typing boolean default true, actor text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_who text;
begin
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_who := coalesce(set_typing.actor, 'bot');
  elsif auth.uid() is null or not "better_supabase"."can_conversation"(set_typing.conversation, 'send') then
    return false;
  else
    v_who := auth.uid()::text;
  end if;
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is null then
    return false;
  end if;
  perform realtime.send(
    jsonb_build_object('conversationId', set_typing.conversation, 'userId', v_who, 'typing', coalesce(set_typing.typing, true)),
    'typing',
    'messages:' || set_typing.conversation::text,
    true
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."set_typing"(uuid, boolean, text) from public, anon;
grant execute on function "better_supabase"."set_typing"(uuid, boolean, text) to authenticated, service_role;


-- The mentions in a body: @[Name](user:<id>) or @[Name](<id>) users,
-- @[Name](subject:<type>/<id>) records, and @channel or @here.
create or replace function "better_supabase"."parse_mentions"(body text)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object(
    'users', coalesce((
      select jsonb_agg(distinct lower(m[1]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\((?:user:)?([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\)', 'gi') m
    ), '[]'::jsonb),
    'subjects', coalesce((
      select jsonb_agg(distinct jsonb_build_object('type', m[1], 'id', m[2]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\(subject:([a-z][a-z0-9_-]{0,62})/([^)\s]{1,200})\)', 'g') m
    ), '[]'::jsonb),
    'scope', case
      when parse_mentions.body ~ '(^|[^\w@])@channel\M' then 'channel'
      when parse_mentions.body ~ '(^|[^\w@])@here\M' then 'here'
    end
  )
$$;
revoke execute on function "better_supabase"."parse_mentions"(text) from public, anon;
grant execute on function "better_supabase"."parse_mentions"(text) to authenticated, service_role;

-- Whether a file anchor has a valid shape: an attachmentId, and optionally a
-- page from 1, a region as fractions of the page or frame (x, y, width,
-- height, inside 0 to 1), and a time span in seconds (start from 0, end
-- after start).
create or replace function "better_supabase"."messaging_file_anchor_valid"(anchor jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    jsonb_typeof(anchor) = 'object'
    and anchor ->> 'kind' = 'file'
    and coalesce(anchor ->> 'attachmentId', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    and (anchor -> 'page' is null
      or (jsonb_typeof(anchor -> 'page') = 'number' and (anchor ->> 'page')::numeric >= 1
        and (anchor ->> 'page')::numeric = trunc((anchor ->> 'page')::numeric)))
    and (anchor -> 'region' is null
      or (jsonb_typeof(anchor -> 'region') = 'object'
        and jsonb_typeof(anchor -> 'region' -> 'x') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'y') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'width') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'height') = 'number'
        and (anchor -> 'region' ->> 'x')::numeric >= 0
        and (anchor -> 'region' ->> 'y')::numeric >= 0
        and (anchor -> 'region' ->> 'width')::numeric > 0
        and (anchor -> 'region' ->> 'height')::numeric > 0
        and (anchor -> 'region' ->> 'x')::numeric + (anchor -> 'region' ->> 'width')::numeric <= 1
        and (anchor -> 'region' ->> 'y')::numeric + (anchor -> 'region' ->> 'height')::numeric <= 1))
    and (anchor -> 'start' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and (anchor ->> 'start')::numeric >= 0))
    and (anchor -> 'end' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and jsonb_typeof(anchor -> 'end') = 'number'
        and (anchor ->> 'end')::numeric > (anchor ->> 'start')::numeric)),
    false)
$$;
revoke execute on function "better_supabase"."messaging_file_anchor_valid"(jsonb) from public, anon;
grant execute on function "better_supabase"."messaging_file_anchor_valid"(jsonb) to authenticated, service_role;

-- Stores the records a sent message mentions, at most 20 of registered
-- subject types, in place of the ones stored before. A deleted or unsent
-- message keeps none.
create or replace function "better_supabase"."index_record_mentions"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "better_supabase"."message_record_mentions" x where x."message_id" = index_record_mentions.message;
  insert into "better_supabase"."message_record_mentions" ("tenant_id", "message_id", "conversation_id", "subject_type", "subject_id", "created_at")
  select m."tenant_id", m."id", m."conversation_id", r.subject_type, r.subject_id, m."sent_at"
  from "better_supabase"."messages" m
  cross join lateral (
    select s ->> 'type' as subject_type, s ->> 'id' as subject_id
    from jsonb_array_elements("better_supabase"."parse_mentions"(m."body") -> 'subjects') s
    where s ->> 'type' = any ("better_supabase"."subject_types"())
    limit 20
  ) r
  where m."id" = index_record_mentions.message
    and m."sent_at" is not null and m."archived_at" is null
  on conflict do nothing;
end;
$$;
revoke execute on function "better_supabase"."index_record_mentions"(uuid) from public, anon, authenticated;

-- The sent messages that mention a record, newest first: before
-- (before, before_id) when given. Each item has the message and its
-- conversation's id, kind, title and record. Runs as the caller, so it lists
-- the messages they read, and nothing when they can't read the record.
create or replace function "better_supabase"."list_record_mentions"(subject_type text, subject_id text, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select case when not coalesce("better_supabase"."can_subject"(list_record_mentions.subject_type, list_record_mentions.subject_id, 'read'), false)
    then '[]'::jsonb
    else coalesce((
      with p as materialized (
        select x."message_id" as message, x."conversation_id" as conversation, x."created_at" as created_at
        from "better_supabase"."message_record_mentions" x
        where x."subject_type" = list_record_mentions.subject_type and x."subject_id" = list_record_mentions.subject_id
          and (list_record_mentions.before is null
            or (x."created_at", x."message_id") < (list_record_mentions.before, coalesce(list_record_mentions.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
        order by x."created_at" desc, x."message_id" desc
        limit least(greatest(coalesce(list_record_mentions.max_rows, 20), 1), 100)
      ),
      j as materialized (
        select e.row from jsonb_array_elements("better_supabase"."messaging_messages_json"(array(select p.message from p))) e(row)
      )
      select jsonb_agg(jsonb_build_object(
        'message', j.row,
        'conversation', jsonb_build_object('id', c."id", 'kind', c."kind", 'title', c."title", 'subject_type', c."subject_type", 'subject_id', c."subject_id")
      ) order by p.created_at desc, p.message desc)
      from p
      join "better_supabase"."conversations" c on c."id" = p.conversation
      left join j on (j.row ->> 'id')::uuid = p.message
    ), '[]'::jsonb)
  end
$$;
revoke execute on function "better_supabase"."list_record_mentions"(text, text, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_record_mentions"(text, text, timestamptz, uuid, integer) to authenticated, service_role;

-- Sends a message. attrs: parentId (a reply), document (rich text next to
-- body as plain text), anchor (where on the record a top-level message
-- points, such as a text range), mentions (user ids, merged with the body's
-- markup), broadcast (a reply also shown in the conversation), scheduledFor (sends
-- later) and fields (the extra columns). attachments: ids of files the caller
-- uploaded to the conversation. Returns the message.
create or replace function "better_supabase"."send_message"(conversation uuid, body text, attrs jsonb default '{}', attachments uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_id uuid;
  v_parent uuid := nullif(send_message.attrs ->> 'parentId', '')::uuid;
  v_root uuid;
  v_parsed jsonb := "better_supabase"."parse_mentions"(send_message.body);
  v_mentions uuid[];
  v_scheduled timestamptz := nullif(send_message.attrs ->> 'scheduledFor', '')::timestamptz;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = send_message.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."access" = 'tenant' and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and v_conv."archived_at" is null
    and coalesce(better_supabase.can('tenant', v_conv."tenant_id", 'messages.send'), false) then
    perform "better_supabase"."create_conversation_members"(v_conv."id", array[auth.uid()]);
  end if;
  if not "better_supabase"."can_conversation"(v_conv."id", 'send') then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if nullif(trim(coalesce(send_message.body, '')), '') is null and cardinality(coalesce(send_message.attachments, '{}')) = 0 then
    raise exception 'a message needs a body or a file' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  if v_parent is not null then
    select m."thread_id" into v_root from "better_supabase"."messages" m
    where m."id" = v_parent and m."conversation_id" = v_conv."id"
      and m."sent_at" is not null and m."archived_at" is null;
    if not found then
      raise exception 'reply to a sent message in the same conversation' using errcode = '22023', hint = 'MESSAGING_PARENT_INVALID';
    end if;
    -- One level of threads: a reply to a reply joins the root's thread.
    v_parent := coalesce(v_root, v_parent);
  end if;
  if v_parent is null and send_message.attrs -> 'anchor' ->> 'kind' = 'file' then
    if not "better_supabase"."messaging_file_anchor_valid"(send_message.attrs -> 'anchor') then
      raise exception 'a file anchor needs an attachmentId, a page from 1, a region inside 0 to 1 and a time span from 0' using errcode = '22023', hint = 'MESSAGING_ANCHOR_INVALID';
    end if;
    raise exception 'install the attachments block to anchor a message to a file' using errcode = '22023', hint = 'MESSAGING_ATTACHMENTS_UNAVAILABLE';
  end if;
  if v_scheduled is not null and v_scheduled <= now() then
    v_scheduled := null;
  end if;
  v_mentions := array(
    select distinct x from (
      select (jsonb_array_elements_text(coalesce(send_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
      union
      select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
    ) s
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_send"(uuid, text, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::jsonb)', v_hook::oid::regproc)
        using send_message.conversation, send_message.body, send_message.attrs;
    end if;
  end;
  begin
    insert into "better_supabase"."messages" ("tenant_id", "conversation_id", "parent_id", "thread_id", "author_id", "author_kind", "author_name", "body", "document", "anchor",
      "mentions", "mention_scope", "broadcast", "scheduled_at", "sent_at")
    values (v_conv."tenant_id", v_conv."id", v_parent, case when v_parent is null then null else coalesce(v_root, v_parent) end,
      auth.uid(), case
      when send_message.attrs -> 'actor' ->> 'kind' ~ '^[a-z][a-z_-]{0,31}$' then send_message.attrs -> 'actor' ->> 'kind'
      when auth.jwt() -> 'act' ->> 'kind' = 'agent' then 'agent'
      when auth.role() = 'service_role' then 'service'
      when auth.uid() is null then 'system'
      else 'user' end, left(coalesce(nullif(send_message.attrs -> 'actor' ->> 'name', ''), auth.jwt() -> 'act' ->> 'name'), 120), coalesce(send_message.body, ''), send_message.attrs -> 'document',
      case when v_parent is null then send_message.attrs -> 'anchor' end, v_mentions,
      better_supabase.as_column_type(case when v_conv."access" = 'subject' then null else v_parsed ->> 'scope' end, (null::"better_supabase"."messages")."mention_scope"),
      v_parent is not null and coalesce((send_message.attrs ->> 'broadcast')::boolean, false),
      v_scheduled, case when v_scheduled is null then now() end)
    returning "id" into v_id;
  exception when check_violation or invalid_text_representation or datetime_field_overflow then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if cardinality(coalesce(send_message.attachments, '{}')) > 0 then
    raise exception 'install the attachments block to send files' using errcode = '22023', hint = 'MESSAGING_ATTACHMENTS_UNAVAILABLE';
  end if;
  if v_scheduled is null then
    perform "better_supabase"."messaging_message_sent"(v_id);
  else
    null;
  end if;
  return "better_supabase"."messaging_messages_json"(array[v_id]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."send_message"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."send_message"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Sends the scheduled messages that are due, oldest first, at most max_rows.
-- The jobs queue (options.scheduleQueue) or a cron calls it as the service
-- role. Returns how many it sent.
create or replace function "better_supabase"."publish_due_messages"(max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_sent integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'publish_due_messages runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_id in
    select m."id" from "better_supabase"."messages" m
    where m."sent_at" is null and m."archived_at" is null and m."scheduled_at" <= now()
    order by m."scheduled_at", m."id"
    limit least(greatest(coalesce(publish_due_messages.max_rows, 100), 1), 1000)
    for update skip locked
  loop
    update "better_supabase"."messages" m set "sent_at" = now() where m."id" = v_id;
    perform "better_supabase"."messaging_message_sent"(v_id);
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
end;
$$;
revoke execute on function "better_supabase"."publish_due_messages"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."publish_due_messages"(integer) to service_role;

-- Edits the caller's own message; the old body goes to
-- message_edits. attrs: document (null removes it), mentions, fields.
create or replace function "better_supabase"."edit_message"(message uuid, body text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
  v_parsed jsonb := "better_supabase"."parse_mentions"(edit_message.body);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = edit_message.message and m."author_id" = auth.uid() and m."archived_at" is null
    and "better_supabase"."can_conversation"(m."conversation_id", 'read');
  if not found then
    raise exception 'no message of yours has this id' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_msg."sent_at" is not null and not (true) then
    raise exception 'this message can no longer be edited' using errcode = '55000', hint = 'MESSAGING_EDIT_CLOSED';
  end if;
  if nullif(trim(coalesce(edit_message.body, '')), '') is null then
    raise exception 'a message needs a body' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_edit"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using edit_message.message, edit_message.body;
    end if;
  end;
  insert into "better_supabase"."message_edits" ("tenant_id", "message_id", "body", "document", "edited_by", "edited_at")
  values (v_msg."tenant_id", v_msg."id", v_msg."body", v_msg."document", auth.uid(), now());
  begin
    update "better_supabase"."messages" m set
      "body" = edit_message.body,
      "document" = case when edit_message.attrs ? 'document' then edit_message.attrs -> 'document' else m."document" end,
      "mentions" = array(
        select distinct x from (
          select (jsonb_array_elements_text(coalesce(edit_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
          union
          select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
        ) s
      ),
      "edited_at" = now()
    where m."id" = v_msg."id"
    returning * into v_msg;
  exception when check_violation or invalid_text_representation then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if v_msg."sent_at" is not null then
    perform "better_supabase"."index_record_mentions"(v_msg."id");
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_edit"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."edit_message"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."edit_message"(uuid, text, jsonb) to authenticated, service_role;

-- Deletes a message: its author or a moderator. It stays as a placeholder
-- (empty body, archived_at) so its thread keeps its place, and its files go.
create or replace function "better_supabase"."delete_message"(message uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = delete_message.message and m."archived_at" is null
    and "better_supabase"."can_conversation"(m."conversation_id", 'read');
  if not found then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_msg."author_id" = auth.uid(), false) or "better_supabase"."can_conversation"(v_msg."conversation_id", 'moderate')) then
    raise exception 'not allowed to delete this message' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "better_supabase"."messages" m set "body" = '', "document" = null, "mentions" = '{}', "mention_scope" = null,
    "pinned_at" = null, "pinned_by" = null, "archived_at" = now()
  where m."id" = v_msg."id"
  returning * into v_msg;
  delete from "better_supabase"."message_edits" x where x."message_id" = v_msg."id";
  delete from "better_supabase"."message_record_mentions" x where x."message_id" = v_msg."id";
  if v_msg."sent_at" is not null then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_message"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_message"(uuid) to authenticated, service_role;

-- Pins or unpins a message: anyone who may send to the conversation.
create or replace function "better_supabase"."pin_message"(message uuid, pinned boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = pin_message.message and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "better_supabase"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such message you can pin' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "better_supabase"."messages" m
  set "pinned_at" = case when pin_message.pinned then coalesce(m."pinned_at", now()) end,
    "pinned_by" = case when pin_message.pinned then coalesce(m."pinned_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  null;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."pin_message"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."pin_message"(uuid, boolean) to authenticated, service_role;

-- Resolves a thread (its root message) or opens it again: the root's author,
-- or anyone who may send to the conversation.
create or replace function "better_supabase"."resolve_message"(message uuid, resolved boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = resolve_message.message and m."thread_id" is null and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "better_supabase"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such thread you can resolve' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "better_supabase"."messages" m
  set "resolved_at" = case when resolve_message.resolved then coalesce(m."resolved_at", now()) end,
    "resolved_by" = case when resolve_message.resolved then coalesce(m."resolved_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  null;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."resolve_message"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."resolve_message"(uuid, boolean) to authenticated, service_role;

-- A page of a conversation's top-level messages (and replies sent to it too),
-- oldest first: the newest max_rows before (before, before_id), or with
-- after, the oldest after (after, after_id). Scheduled messages show to their
-- author only, after the sent ones.
create or replace function "better_supabase"."list_messages"(conversation uuid, after timestamptz default null, after_id uuid default null, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select p."id" from (
      select m."id" from "better_supabase"."messages" m
      where m."conversation_id" = list_messages.conversation
        and (m."thread_id" is null or m."broadcast")
        and m."sent_at" is not null
        and (list_messages.after is null
          or (m."sent_at", m."id") > (list_messages.after, coalesce(list_messages.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
        and (list_messages.before is null
          or (m."sent_at", m."id") < (list_messages.before, coalesce(list_messages.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
      order by
        case when list_messages.after is null then m."sent_at" end desc,
        case when list_messages.after is null then m."id" end desc,
        m."sent_at", m."id"
      limit least(greatest(coalesce(list_messages.max_rows, 50), 1), 200)
    ) p
    union all
    select m."id" from "better_supabase"."messages" m
    where m."conversation_id" = list_messages.conversation
      and m."sent_at" is null and m."archived_at" is null
      and m."author_id" = auth.uid()
      and list_messages.after is null and list_messages.before is null
  ))
$$;
revoke execute on function "better_supabase"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- A thread's replies, oldest first, after (after, after_id) when given.
create or replace function "better_supabase"."list_replies"(message uuid, after timestamptz default null, after_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."thread_id" = list_replies.message
      and (m."sent_at" is not null or m."author_id" = auth.uid())
      and (list_replies.after is null
        or (m."sent_at", m."id") > (list_replies.after, coalesce(list_replies.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by m."sent_at" nulls last, m."id"
    limit least(greatest(coalesce(list_replies.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "better_supabase"."list_replies"(uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_replies"(uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The top-level messages anchored to a file, oldest first: the comments on
-- its pages, regions and moments. Only the conversations the caller can read.
create or replace function "better_supabase"."list_file_anchors"(attachment uuid, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."anchor" ->> 'kind' = 'file'
      and m."anchor" ->> 'attachmentId' = list_file_anchors.attachment::text
      and m."sent_at" is not null and m."archived_at" is null
    order by m."sent_at", m."id"
    limit least(greatest(coalesce(list_file_anchors.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "better_supabase"."list_file_anchors"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_file_anchors"(uuid, integer) to authenticated, service_role;

-- One message the caller can read, or null: for a Realtime ping's id.
create or replace function "better_supabase"."get_message"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array[get_message.message]) -> 0
$$;
revoke execute on function "better_supabase"."get_message"(uuid) from public, anon;
grant execute on function "better_supabase"."get_message"(uuid) to authenticated, service_role;

-- A message's earlier versions, newest first.
create or replace function "better_supabase"."list_message_edits"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'message_id', x."message_id", 'body', x."body", 'document', x."document", 'edited_by', x."edited_by", 'edited_at', x."edited_at") order by x."edited_at" desc), '[]'::jsonb)
  from "better_supabase"."message_edits" x where x."message_id" = list_message_edits.message
$$;
revoke execute on function "better_supabase"."list_message_edits"(uuid) from public, anon;
grant execute on function "better_supabase"."list_message_edits"(uuid) to authenticated, service_role;

-- Pinned messages of a conversation, latest pin first.
create or replace function "better_supabase"."list_pinned_messages"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."conversation_id" = list_pinned_messages.conversation and m."pinned_at" is not null
    order by m."pinned_at" desc limit 100
  ))
$$;
revoke execute on function "better_supabase"."list_pinned_messages"(uuid) from public, anon;
grant execute on function "better_supabase"."list_pinned_messages"(uuid) to authenticated, service_role;


-- The summary of a thread (by its root message) or of a conversation's
-- top-level messages (thread null), or null. stale is true once a message in
-- scope was sent after through_at, or edited or deleted after the summary was
-- saved. Notes never count. Runs as the caller, so it shows only summaries of
-- conversations they read.
create or replace function "better_supabase"."thread_summary"(conversation uuid default null, thread uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', s."id", 'tenant_id', s."tenant_id", 'conversation_id', s."conversation_id", 'thread_id', s."thread_id", 'summary', s."summary", 'model', s."model", 'message_count', s."message_count", 'through_at', s."through_at", 'created_at', s."created_at", 'updated_at', s."updated_at") || jsonb_build_object(
    'stale', exists (
      select 1 from "better_supabase"."messages" m
      where m."conversation_id" = s."conversation_id"
        and m."kind" = 'message' and m."sent_at" is not null
        and case when s."thread_id" is null then m."thread_id" is null
          else m."id" = s."thread_id" or m."thread_id" = s."thread_id" end
        and (m."sent_at" > s."through_at"
          or m."edited_at" > s."updated_at"
          or m."archived_at" > s."updated_at")
    )
  )
  from "better_supabase"."thread_summaries" s
  where s."conversation_id" = coalesce(thread_summary.conversation,
      (select m."conversation_id" from "better_supabase"."messages" m where m."id" = thread_summary.thread))
    and s."thread_id" is not distinct from thread_summary.thread
$$;
revoke execute on function "better_supabase"."thread_summary"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."thread_summary"(uuid, uuid) to authenticated, service_role;

-- Saves the summary of a thread (by its sent root message) or of a
-- conversation (thread null), in place of the one saved before. attrs: model,
-- messageCount and throughAt (when the newest summarized message was sent).
-- The service role calls it after the app read the messages as the user.
-- Returns the summary as thread_summary does.
create or replace function "better_supabase"."upsert_thread_summary"(conversation uuid, thread uuid, summary text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conversation uuid;
  v_tenant uuid;
  v_count integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'upsert_thread_summary runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if upsert_thread_summary.thread is null then
    select c."id", c."tenant_id" into v_conversation, v_tenant
    from "better_supabase"."conversations" c where c."id" = upsert_thread_summary.conversation;
  else
    select m."conversation_id", m."tenant_id" into v_conversation, v_tenant
    from "better_supabase"."messages" m
    where m."id" = upsert_thread_summary.thread and m."thread_id" is null and m."sent_at" is not null
      and (upsert_thread_summary.conversation is null or m."conversation_id" = upsert_thread_summary.conversation);
  end if;
  if v_conversation is null then
    raise exception 'no such conversation or thread root' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  begin
    v_count := coalesce((upsert_thread_summary.attrs ->> 'messageCount')::integer, 0);
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_count := -1;
  end;
  if char_length(btrim(coalesce(upsert_thread_summary.summary, ''))) not between 1 and 20000
    or char_length(upsert_thread_summary.attrs ->> 'model') > 200
    or v_count < 0
    or upsert_thread_summary.attrs ->> 'throughAt' is null then
    raise exception 'a summary needs 1 to 20000 characters, a message count and throughAt' using errcode = '22023', hint = 'MESSAGING_SUMMARY_INVALID';
  end if;
  insert into "better_supabase"."thread_summaries" ("tenant_id", "conversation_id", "thread_id", "summary", "model", "message_count", "through_at", "updated_at")
  values (v_tenant, v_conversation, upsert_thread_summary.thread, btrim(upsert_thread_summary.summary),
    upsert_thread_summary.attrs ->> 'model', v_count, (upsert_thread_summary.attrs ->> 'throughAt')::timestamptz, now())
  on conflict ("conversation_id", "thread_id") do update
  set "summary" = excluded."summary",
    "model" = excluded."model",
    "message_count" = excluded."message_count",
    "through_at" = excluded."through_at",
    "updated_at" = now();
  return "better_supabase"."thread_summary"(v_conversation, upsert_thread_summary.thread);
end;
$$;
revoke execute on function "better_supabase"."upsert_thread_summary"(uuid, uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_thread_summary"(uuid, uuid, text, jsonb) to service_role;



-- Whether the caller reads conversation `id` (text, from a topic name).
create or replace function "better_supabase"."conversation_topic_allowed"(id text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when conversation_topic_allowed.id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then exists (select 1 from "better_supabase"."conversations" c where c."id" = conversation_topic_allowed.id::uuid)
    else false
  end
$$;
revoke execute on function "better_supabase"."conversation_topic_allowed"(text) from public, anon;
grant execute on function "better_supabase"."conversation_topic_allowed"(text) to authenticated, service_role;

create or replace function "better_supabase"."messaging_message_broadcast"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is not null and new."sent_at" is not null then
    perform realtime.send(
      jsonb_build_object('conversationId', new."conversation_id", 'messageId', new."id", 'threadId', new."thread_id"),
      case when tg_op = 'INSERT' or old."sent_at" is null then 'message' when new."archived_at" is not null then 'message_deleted' else 'message_updated' end,
      'messages:' || new."conversation_id"::text,
      true
    );
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_broadcast"() from public, anon, authenticated;
create trigger "bsb_messaging_message_broadcast" after insert or update on "better_supabase"."messages"
  for each row execute function "better_supabase"."messaging_message_broadcast"();

create policy bsb_messaging_receive on realtime.messages
  for select to authenticated
  using (realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "better_supabase"."conversation_topic_allowed"(substr((select realtime.topic()), 10)));
create policy bsb_messaging_broadcast on realtime.messages
  for insert to authenticated
  with check ((realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "better_supabase"."conversation_topic_allowed"(substr((select realtime.topic()), 10))) and (select better_supabase.actor_may_write()));

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."conversations" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("better_supabase"."conversations"."tenant_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "better_supabase"."conversations"."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"("better_supabase"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("better_supabase"."conversations"."subject_type", "better_supabase"."conversations"."subject_id", 'read'), false)
      else false
    end))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."conversations" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."conversations" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."conversations" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."conversation_members" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid())
  or exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."conversation_members" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."conversation_members" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."conversation_members" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."messages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."messages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."messages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."messages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."message_edits" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."message_edits" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."message_edits" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."message_edits" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."thread_reads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."thread_reads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."thread_reads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."thread_reads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."message_record_mentions" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."message_record_mentions" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."message_record_mentions" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."message_record_mentions" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."thread_summaries" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."thread_summaries" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."thread_summaries" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."thread_summaries" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "conversation_members_tenant_idx" on "better_supabase"."conversation_members" ("tenant_id");
create index if not exists "messages_tenant_idx" on "better_supabase"."messages" ("tenant_id");
create index if not exists "message_edits_tenant_idx" on "better_supabase"."message_edits" ("tenant_id");
create index if not exists "thread_reads_tenant_idx" on "better_supabase"."thread_reads" ("tenant_id");
create index if not exists "message_record_mentions_tenant_idx" on "better_supabase"."message_record_mentions" ("tenant_id");
create index if not exists "thread_summaries_tenant_idx" on "better_supabase"."thread_summaries" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."conversations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."thread_summaries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block-data messaging
-- @bsb-hash sha256:0e83164dcae527ea8ccd68b098e66804716ec959ac685c126b9100c721b4a768
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('messaging', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block messaging@2 managed
-- @bsb-hash sha256:5c32e59c439665fc4da6d1b3d2ece10faff1a4668612db8f2523529ca8ef4bdd
-- Conversations and messages shared by channels, record discussions and the inbox: channels, direct and group messages, one conversation per record, members with read markers and notification levels, threads, mentions, edits with history, pins, resolved threads, scheduled sends, files and reactions. Members, the tenant or the record's readers read a conversation; Realtime pings carry ids only.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Messaging: conversations (channels, direct and group messages, one per
-- record, the inbox's) with members, messages with threads, mentions, edits,
-- pins and resolution, scheduled sends and read markers. Writes go through
-- the functions; Realtime pings carry ids only.

create table "better_supabase"."conversations" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "kind" text not null constraint bsb_conversations_kind_check check ("kind" in ('channel', 'dm', 'group_dm', 'subject', 'inbox')),
  "access" text not null default 'members' constraint bsb_conversations_access_check check ("access" in ('members', 'tenant', 'subject')),
  "subject_type" text,
  "subject_id" text,
  "title" text constraint bsb_conversations_title_check check ("title" is null or length("title") >= 1 and length("title") <= 200),
  "member_key" text,
  "created_by" uuid,
  "last_message_at" timestamptz,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  constraint bsb_conversations_check check (("subject_type" is null) = ("subject_id" is null)),
  constraint bsb_conversations_check1 check ("access" <> 'subject' or "subject_type" is not null)
);
create unique index messaging_conversations_subject_idx on "better_supabase"."conversations" ("org_id", "subject_type", "subject_id") where "kind" = 'subject';
create index messaging_conversations_subject_lookup_idx on "better_supabase"."conversations" ("subject_type", "subject_id") where "kind" = 'subject';
create unique index messaging_conversations_member_key_idx on "better_supabase"."conversations" ("org_id", "kind", "member_key") where "member_key" is not null;
create index messaging_conversations_list_idx on "better_supabase"."conversations" ("org_id", "last_message_at" desc nulls last, "id");
alter table "better_supabase"."conversations" enable row level security;
revoke all on "better_supabase"."conversations" from public, anon, authenticated;
grant select on "better_supabase"."conversations" to authenticated;
grant all on "better_supabase"."conversations" to service_role;

create table "better_supabase"."conversation_members" (
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "org_id" uuid not null,
  "user_id" uuid not null,
  "role" text not null default 'member' constraint bsb_conversation_members_role_check check ("role" in ('owner', 'member')),
  "notify" text not null default 'all' constraint bsb_conversation_members_notify_check check ("notify" in ('all', 'mentions', 'none')),
  "last_read_at" timestamptz,
  "joined_at" timestamptz not null default now(),
  primary key ("conversation_id", "user_id")
);
create index messaging_members_user_idx on "better_supabase"."conversation_members" ("user_id", "org_id");
alter table "better_supabase"."conversation_members" enable row level security;
revoke all on "better_supabase"."conversation_members" from public, anon, authenticated;
grant select on "better_supabase"."conversation_members" to authenticated;
grant all on "better_supabase"."conversation_members" to service_role;

-- Membership for the conversation policy. It runs as its owner, because the
-- members policy reads conversations and would call it again.
create or replace function "better_supabase"."is_conversation_member"(conversation uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."conversation_members" m
    where m."conversation_id" = is_conversation_member.conversation and m."user_id" = auth.uid()
  )
$$;
revoke execute on function "better_supabase"."is_conversation_member"(uuid) from public, anon;
grant execute on function "better_supabase"."is_conversation_member"(uuid) to authenticated, service_role;
create policy bsb_conversations_read on "better_supabase"."conversations"
  for select to authenticated
  using (("better_supabase"."conversations"."org_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "better_supabase"."conversations"."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"("better_supabase"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("better_supabase"."conversations"."subject_type", "better_supabase"."conversations"."subject_id", 'read'), false)
      else false
    end));
create policy bsb_conversation_members_read on "better_supabase"."conversation_members"
  for select to authenticated
  using ("user_id" = (select auth.uid())
  or exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

create table "better_supabase"."messages" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "parent_id" uuid references "better_supabase"."messages" ("id") on delete set null,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "author_id" uuid,
  "author_kind" text,
  "author_name" text,
  "kind" text not null default 'message' constraint bsb_messages_kind_check check ("kind" in ('message', 'note')),
  "body" text not null default '' constraint bsb_messages_body_check check (length("body") <= 40000),
  "document" jsonb,
  "anchor" jsonb,
  "mentions" uuid[] not null default '{}',
  "mention_scope" text constraint bsb_messages_mention_scope_check check ("mention_scope" in ('channel', 'here')),
  "broadcast" boolean not null default false,
  "reply_count" integer not null default 0,
  "last_reply_at" timestamptz,
  "reply_user_ids" uuid[] not null default '{}',
  "pinned_at" timestamptz,
  "pinned_by" uuid,
  "resolved_at" timestamptz,
  "resolved_by" uuid,
  "scheduled_at" timestamptz,
  "sent_at" timestamptz,
  "edited_at" timestamptz,
  "archived_at" timestamptz,
  "created_at" timestamptz not null default now(),
  constraint bsb_messages_check check (("thread_id" is null) = ("parent_id" is null))
);
create index messaging_messages_conversation_idx on "better_supabase"."messages" ("conversation_id", "sent_at", "id") where "thread_id" is null or "broadcast";
create index messaging_messages_conversation_all_idx on "better_supabase"."messages" ("conversation_id");
create index messaging_messages_thread_idx on "better_supabase"."messages" ("thread_id", "sent_at", "id") where "thread_id" is not null;
create index messaging_messages_parent_idx on "better_supabase"."messages" ("parent_id") where "parent_id" is not null;
create index messaging_messages_author_idx on "better_supabase"."messages" ("author_id");
create index messaging_messages_due_idx on "better_supabase"."messages" ("scheduled_at") where "sent_at" is null;
create index messaging_messages_file_anchor_idx on "better_supabase"."messages" (("anchor" ->> 'attachmentId')) where "anchor" ->> 'kind' = 'file';
create index messaging_messages_pinned_idx on "better_supabase"."messages" ("conversation_id", "pinned_at" desc) where "pinned_at" is not null;
alter table "better_supabase"."messages" enable row level security;
revoke all on "better_supabase"."messages" from public, anon, authenticated;
grant select on "better_supabase"."messages" to authenticated;
grant all on "better_supabase"."messages" to service_role;

-- A message shows to whoever reads its conversation once it is sent; a
-- scheduled one shows to its author only.

create policy bsb_messages_read on "better_supabase"."messages"
  for select to authenticated
  using (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

create table "better_supabase"."message_edits" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."messages" ("id") on delete cascade,
  "body" text not null,
  "document" jsonb,
  "edited_by" uuid,
  "edited_at" timestamptz not null default now()
);
create index messaging_edits_message_idx on "better_supabase"."message_edits" ("message_id", "edited_at");
alter table "better_supabase"."message_edits" enable row level security;
revoke all on "better_supabase"."message_edits" from public, anon, authenticated;
grant select on "better_supabase"."message_edits" to authenticated;
grant all on "better_supabase"."message_edits" to service_role;
create policy bsb_message_edits_read on "better_supabase"."message_edits"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"));

-- Where a user has read to, per conversation (thread null) or per thread
-- root. Members keep the conversation marker on their member row too; a
-- record's thread has no members, so its readers keep it here.
create table "better_supabase"."thread_reads" (
  "org_id" uuid not null,
  "user_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "last_read_at" timestamptz not null default now(),
  unique nulls not distinct ("user_id", "conversation_id", "thread_id")
);
create index messaging_reads_conversation_idx on "better_supabase"."thread_reads" ("conversation_id");
create index messaging_reads_thread_idx on "better_supabase"."thread_reads" ("thread_id");
alter table "better_supabase"."thread_reads" enable row level security;
revoke all on "better_supabase"."thread_reads" from public, anon, authenticated;
grant select on "better_supabase"."thread_reads" to authenticated;
grant all on "better_supabase"."thread_reads" to service_role;
create policy bsb_thread_reads_read on "better_supabase"."thread_reads"
  for select to authenticated
  using ("user_id" = (select auth.uid()));

-- The records a sent message mentions, for a record's backlinks. A row shows
-- with its message; list_record_mentions also asks can_subject on the record.
create table "better_supabase"."message_record_mentions" (
  "org_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."messages" ("id") on delete cascade,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "created_at" timestamptz not null default now(),
  primary key ("message_id", "subject_type", "subject_id")
);
create index messaging_record_mentions_subject_idx on "better_supabase"."message_record_mentions" ("subject_type", "subject_id", "created_at" desc, "message_id");
create index messaging_record_mentions_conversation_idx on "better_supabase"."message_record_mentions" ("conversation_id");
alter table "better_supabase"."message_record_mentions" enable row level security;
revoke all on "better_supabase"."message_record_mentions" from public, anon, authenticated;
grant select on "better_supabase"."message_record_mentions" to authenticated;
grant all on "better_supabase"."message_record_mentions" to service_role;
create policy bsb_message_record_mentions_read on "better_supabase"."message_record_mentions"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"));

-- A thread's or a conversation's summary, which the service role writes
-- through upsert_thread_summary. It shows to whoever reads the conversation.
create table "better_supabase"."thread_summaries" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "conversation_id" uuid not null references "better_supabase"."conversations" ("id") on delete cascade,
  "thread_id" uuid references "better_supabase"."messages" ("id") on delete cascade,
  "summary" text not null constraint bsb_thread_summaries_summary_check check (char_length("summary") >= 1 and char_length("summary") <= 20000),
  "model" text constraint bsb_thread_summaries_model_check check (char_length("model") <= 200),
  "message_count" integer not null default 0 constraint bsb_thread_summaries_message_count_check check ("message_count" >= 0),
  "through_at" timestamptz not null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique nulls not distinct ("conversation_id", "thread_id")
);
create index messaging_thread_summaries_thread_idx on "better_supabase"."thread_summaries" ("thread_id");
alter table "better_supabase"."thread_summaries" enable row level security;
revoke all on "better_supabase"."thread_summaries" from public, anon, authenticated;
grant select on "better_supabase"."thread_summaries" to authenticated;
grant all on "better_supabase"."thread_summaries" to service_role;
create policy bsb_thread_summaries_read on "better_supabase"."thread_summaries"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"));

-- Keeps the thread root's reply count, last reply and first three repliers,
-- and the conversation's last message time, as a reply is sent or deleted.
create or replace function "better_supabase"."messaging_message_written"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new."sent_at" is null then
    return null;
  end if;
  if tg_op = 'INSERT' or old."sent_at" is null then
    update "better_supabase"."conversations" c set "last_message_at" = greatest(coalesce(c."last_message_at", new."sent_at"), new."sent_at"), "updated_at" = now()
    where c."id" = new."conversation_id";
  end if;
  if new."thread_id" is not null and (tg_op = 'INSERT' or old."sent_at" is null or new."archived_at" is distinct from old."archived_at") then
    -- A reply that is sent live and not deleted adds to the root's rollup in
    -- place. A delete, a restore or a reply that is not newer than the rollup's
    -- newest (a copied thread carries its counts, replies of one transaction share
    -- a time) asks the replies again (ADR 0644).
    if new."archived_at" is null and (tg_op = 'INSERT' or old."sent_at" is null) then
      update "better_supabase"."messages" r set
        "reply_count" = r."reply_count" + 1,
        "last_reply_at" = greatest(r."last_reply_at", new."sent_at"),
        "reply_user_ids" = case
          when new."author_id" is null or new."author_id" = any (r."reply_user_ids") or cardinality(r."reply_user_ids") >= 3 then r."reply_user_ids"
          else r."reply_user_ids" || new."author_id"
        end
      where r."id" = new."thread_id"
        and (r."last_reply_at" is null or r."last_reply_at" < new."sent_at");
      if found then
        return null;
      end if;
    end if;
    update "better_supabase"."messages" r set
      "reply_count" = (select count(*) from "better_supabase"."messages" x where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null),
      "last_reply_at" = (select max(x."sent_at") from "better_supabase"."messages" x where x."thread_id" = r."id" and x."archived_at" is null),
      "reply_user_ids" = array(
        select y.u from (
          select x."author_id" as u, min(x."sent_at") as first
          from "better_supabase"."messages" x
          where x."thread_id" = r."id" and x."sent_at" is not null and x."archived_at" is null and x."author_id" is not null
          group by x."author_id"
        ) y order by y.first limit 3
      )
    where r."id" = new."thread_id";
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_written"() from public, anon, authenticated;
create trigger "bsb_messaging_message_written" after insert or update of "sent_at", "archived_at" on "better_supabase"."messages"
  for each row execute function "better_supabase"."messaging_message_written"();




-- The messages of ids the caller may read, as their owner: each distinct
-- conversation of ids is checked once, so a read never weighs every
-- conversation the caller can see. A sent message shows to the
-- conversation's readers, an unsent one to its author.
create or replace function "better_supabase"."messaging_message_rows"(ids uuid[])
returns setof "better_supabase"."messages"
language sql
stable
security definer
set search_path = ''
as $$
  select m.* from "better_supabase"."messages" m
  where m."id" = any (messaging_message_rows.ids)
    and m."conversation_id" = any (array(
      select c."id" from "better_supabase"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from "better_supabase"."messages" v where v."id" = any (messaging_message_rows.ids)))
        and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', c."org_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end))
    ))
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or ((m."sent_at" is not null or m."author_id" = (select auth.uid()))))
$$;
revoke execute on function "better_supabase"."messaging_message_rows"(uuid[]) from public, anon;
grant execute on function "better_supabase"."messaging_message_rows"(uuid[]) to authenticated, service_role;

-- The messages of ids the caller may read, oldest first, each with its
-- author, files and reactions when those modules are installed. The rows
-- come from messaging_message_rows, and the conversations they belong to
-- are read once more under the caller's policies.
create or replace function "better_supabase"."messaging_messages_json"(ids uuid[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  with checked as materialized (
    select m.* from "better_supabase"."messaging_message_rows"(messaging_messages_json.ids) m
  ),
  page_rows as (
    select k.* from checked k
    where k."conversation_id" = any (array(
      select c."id" from "better_supabase"."conversations" c
      where c."id" = any (array(select distinct v."conversation_id" from checked v))
    ))
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x
$$;
revoke execute on function "better_supabase"."messaging_messages_json"(uuid[]) from public, anon;
grant execute on function "better_supabase"."messaging_messages_json"(uuid[]) to authenticated, service_role;

-- messaging_messages_json without any access check, for a security definer
-- function that has already checked the caller reads every conversation of
-- ids. Never grant it to anon or authenticated: it returns any message,
-- sent or not, with its files and reactions.
create or replace function "better_supabase"."messaging_messages_json_unchecked"(ids uuid[])
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with page_rows as (
    select m.* from "better_supabase"."messages" m where m."id" = any (messaging_messages_json_unchecked.ids)
  )
  select coalesce(jsonb_agg(to_jsonb(x) order by coalesce(x."sent_at", x."scheduled_at", x."created_at"), x."id"), '[]'::jsonb)
  from page_rows x
$$;
revoke execute on function "better_supabase"."messaging_messages_json_unchecked"(uuid[]) from public, anon, authenticated;
grant execute on function "better_supabase"."messaging_messages_json_unchecked"(uuid[]) to service_role;

-- Runs once a message is sent (now or when its schedule comes due): the
-- event, the notifications and the after hook.
create or replace function "better_supabase"."messaging_message_sent"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
  v_conv "better_supabase"."conversations";
begin
  select * into v_msg from "better_supabase"."messages" m where m."id" = messaging_message_sent.message;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = v_msg."conversation_id";
  perform "better_supabase"."index_record_mentions"(v_msg."id");
  null;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_send"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_sent"(uuid) from public, anon, authenticated;

-- Whether the caller may act on a conversation: read it, send to it (the send
-- key, and membership unless anyone in the tenant may post), or moderate it.
create or replace function "better_supabase"."can_conversation"(conversation uuid, action text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
begin
  select * into v_conv from "better_supabase"."conversations" c
  where c."id" = can_conversation.conversation
    and (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or (coalesce(better_supabase.can('tenant', c."org_id", 'messages.read'), false)
    and case c."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"(c."id")
      when 'subject' then coalesce("better_supabase"."can_subject"(c."subject_type", c."subject_id", 'read'), false)
      else false
    end));
  if not found then
    return false;
  end if;
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    return true;
  end if;
  case can_conversation.action
    when 'read' then
      return true;
    when 'send' then
      return v_conv."archived_at" is null
        and ((coalesce(better_supabase.can('tenant', v_conv."org_id", 'messages.send'), false)
        and (v_conv."access" <> 'members' or "better_supabase"."is_conversation_member"(v_conv."id"))));
    when 'moderate' then
      return coalesce(better_supabase.can('tenant', v_conv."org_id", 'messages.moderate'), false);
    else
      return false;
  end case;
end;
$$;
revoke execute on function "better_supabase"."can_conversation"(uuid, text) from public, anon;
grant execute on function "better_supabase"."can_conversation"(uuid, text) to authenticated, service_role;

-- Opens a conversation. kind channel: attrs.title, attrs.access ('members'
-- for a private one, 'tenant' for one anyone in the tenant reads). kind dm or
-- group_dm: the caller and members, one conversation per member set. kind
-- subject: attrs.subjectType and attrs.subjectId, one conversation per
-- record, read by whoever reads the record. Returns the conversation.
create or replace function "better_supabase"."open_conversation"(tenant uuid, kind text, attrs jsonb default '{}', members uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_users uuid[];
  v_key text;
  v_id uuid;
  v_access text;
  v_conv "better_supabase"."conversations";
  v_created boolean := false;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(better_supabase.can('tenant', open_conversation.tenant, 'messages.send'), false)) then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  v_users := array(
    select distinct x from unnest(coalesce(open_conversation.members, '{}') || case when auth.uid() is null then '{}'::uuid[] else array[auth.uid()] end) x
    where x is not null order by 1
  );
  if exists (
    select 1 from unnest(v_users) x
    where not coalesce(better_supabase.can_user(x, 'tenant', open_conversation.tenant, 'messages.read'), false)
  ) then
    raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
  end if;
  case open_conversation.kind
    when 'dm', 'group_dm' then
      if open_conversation.kind = 'dm' and cardinality(v_users) not in (1, 2) then
        raise exception 'a direct message has one or two people' using errcode = '22023', hint = 'MESSAGING_DM_MEMBERS';
      end if;
      if open_conversation.kind = 'group_dm' and cardinality(v_users) not between 3 and 9 then
        raise exception 'a group message has three to nine people' using errcode = '22023', hint = 'MESSAGING_GROUP_MEMBERS';
      end if;
      v_key := array_to_string(v_users, ',');
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."org_id" = open_conversation.tenant and c."kind" = open_conversation.kind and c."member_key" = v_key;
      v_access := 'members';
    when 'subject' then
      if nullif(open_conversation.attrs ->> 'subjectType', '') is null or nullif(open_conversation.attrs ->> 'subjectId', '') is null then
        raise exception 'a record conversation needs attrs.subjectType and attrs.subjectId' using errcode = '22023', hint = 'MESSAGING_SUBJECT_REQUIRED';
      end if;
      if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce("better_supabase"."can_subject"(open_conversation.attrs ->> 'subjectType', open_conversation.attrs ->> 'subjectId', 'read'), false)) then
        raise exception 'no such record you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      -- A record with a tenant column takes conversations in its own tenant only.
      if coalesce(null::text <> open_conversation.tenant::text, false) then
        raise exception 'no such record in this organization' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
      end if;
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."org_id" = open_conversation.tenant and c."kind" = 'subject'
        and c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId';
      v_access := 'subject';
      v_users := '{}';
    when 'channel' then
      v_access := coalesce(open_conversation.attrs ->> 'access', 'members');
      if v_access not in ('members', 'tenant') then
        raise exception 'a channel''s access is members or tenant' using errcode = '22023', hint = 'MESSAGING_ACCESS_INVALID';
      end if;
    when 'inbox' then
      if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
        raise exception 'the inbox opens its own conversations' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
      end if;
      v_access := 'members';
    else
      raise exception 'kind is channel, dm, group_dm, subject or inbox' using errcode = '22023', hint = 'MESSAGING_KIND_INVALID';
  end case;
  if v_id is null then
    begin
      insert into "better_supabase"."conversations" ("org_id", "kind", "access", "subject_type", "subject_id", "title", "member_key", "created_by")
      values (open_conversation.tenant, open_conversation.kind, v_access,
        nullif(open_conversation.attrs ->> 'subjectType', ''), nullif(open_conversation.attrs ->> 'subjectId', ''),
        nullif(trim(open_conversation.attrs ->> 'title'), ''), v_key, auth.uid())
      returning "id" into v_id;
      v_created := true;
    exception when unique_violation then
      select c."id" into v_id from "better_supabase"."conversations" c
      where c."org_id" = open_conversation.tenant and c."kind" = open_conversation.kind
        and (c."member_key" = v_key or (c."subject_type" = open_conversation.attrs ->> 'subjectType' and c."subject_id" = open_conversation.attrs ->> 'subjectId'));
    when check_violation then
      raise exception 'a conversation field has an invalid value' using errcode = '22023', hint = 'MESSAGING_CONVERSATION_INVALID';
    end;
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = v_id;
  if v_created then
    insert into "better_supabase"."conversation_members" ("conversation_id", "org_id", "user_id", "role")
    select v_id, open_conversation.tenant, x, case when x = auth.uid() then 'owner' else 'member' end from unnest(v_users) x
    on conflict do nothing;
    null;
  end if;
  return to_jsonb(v_conv);
end;
$$;
revoke execute on function "better_supabase"."open_conversation"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."open_conversation"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Adds members. A member adds others to a members-only conversation, anyone
-- who reads a tenant one joins it (users is the caller), and a moderator adds
-- anyone. Direct messages keep their members. Returns how many joined.
create or replace function "better_supabase"."create_conversation_members"(conversation uuid, users uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_user uuid;
  v_added integer := 0;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = create_conversation_members.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm', 'subject') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or ("better_supabase"."can_conversation"(v_conv."id", 'send') and (v_conv."access" = 'members' or coalesce(create_conversation_members.users <@ array[auth.uid()], false)))
    or (v_conv."access" = 'tenant' and v_conv."archived_at" is null and coalesce(create_conversation_members.users <@ array[auth.uid()], false))) then
    raise exception 'not allowed to add members here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_user in select distinct x from unnest(create_conversation_members.users) x where x is not null loop
    if not coalesce(better_supabase.can_user(v_user, 'tenant', v_conv."org_id", 'messages.read'), false) then
      raise exception 'every member must be able to read messages in the organization' using errcode = '22023', hint = 'MESSAGING_MEMBER_INVALID';
    end if;
    insert into "better_supabase"."conversation_members" ("conversation_id", "org_id", "user_id")
    values (v_conv."id", v_conv."org_id", v_user)
    on conflict do nothing;
    if found then
      v_added := v_added + 1;
      null;
    end if;
  end loop;
  return v_added;
end;
$$;
revoke execute on function "better_supabase"."create_conversation_members"(uuid, uuid[]) from public, anon;
grant execute on function "better_supabase"."create_conversation_members"(uuid, uuid[]) to authenticated, service_role;

-- Removes a member: the member leaves, or a moderator or the conversation's
-- owner removes them.
create or replace function "better_supabase"."delete_conversation_member"(conversation uuid, member uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = delete_conversation_member.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."kind" in ('dm', 'group_dm') then
    raise exception 'this conversation''s members can''t change' using errcode = '22023', hint = 'MESSAGING_MEMBERS_FIXED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or coalesce(delete_conversation_member.member = auth.uid(), false)
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to remove this member' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  delete from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = delete_conversation_member.member;
  if not found then
    return false;
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_conversation_member"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."delete_conversation_member"(uuid, uuid) to authenticated, service_role;

-- Archives a conversation (read-only from then on) or restores it: its owner
-- or a moderator.
create or replace function "better_supabase"."archive_conversation"(conversation uuid, archived boolean default true)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_was timestamptz;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = archive_conversation.conversation;
  v_was := v_conv."archived_at";
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    or "better_supabase"."can_conversation"(v_conv."id", 'moderate')
    or coalesce(v_conv."created_by" = auth.uid(), false)
    or exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = v_conv."id" and k."user_id" = auth.uid() and k."role" = 'owner')) then
    raise exception 'not allowed to archive this conversation' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "better_supabase"."conversations" c
  set "archived_at" = case when archive_conversation.archived then coalesce(c."archived_at", now()) end, "updated_at" = now()
  where c."id" = v_conv."id"
  returning * into v_conv;
  if archive_conversation.archived then
    null;
  elsif v_was is not null then
    null;
  end if;
  return archive_conversation.archived;
end;
$$;
revoke execute on function "better_supabase"."archive_conversation"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."archive_conversation"(uuid, boolean) to authenticated, service_role;

-- The caller's conversations, latest message first: those they are a member
-- of, with kinds when given. Each has unread, the caller's unread top-level
-- messages, and mentions, how many of those mention them.
create or replace function "better_supabase"."list_conversations"(tenant uuid, kinds text[] default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(
    to_jsonb(c) || jsonb_build_object(
      'unread', u.unread,
      'mentions', u.mentions,
      'lastReadAt', k."last_read_at",
      'notify', k."notify"
    ) order by c."last_message_at" desc nulls last, c."id"), '[]'::jsonb)
  from (
    select c.* from "better_supabase"."conversations" c
    join "better_supabase"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
    where c."org_id" = list_conversations.tenant
      and (list_conversations.kinds is null or c."kind" = any (list_conversations.kinds))
    order by c."last_message_at" desc nulls last, c."id"
    limit least(greatest(coalesce(list_conversations.max_rows, 100), 1), 500)
  ) c
  join "better_supabase"."conversation_members" k on k."conversation_id" = c."id" and k."user_id" = auth.uid()
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "better_supabase"."messages" m
    where m."conversation_id" = c."id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
$$;
revoke execute on function "better_supabase"."list_conversations"(uuid, text[], integer) from public, anon;
grant execute on function "better_supabase"."list_conversations"(uuid, text[], integer) to authenticated, service_role;

-- The caller's conversations as a keyset page (ADR 1077), latest message
-- first. filters is { kind (a value or a list; every kind but inbox when
-- left out), search (title), sort (lastMessageAt, createdAt, title),
-- direction, facet (kind), count, limit, after, paged, total,
-- totalCap }. Each row carries unread and mentions as list_conversations does.
create or replace function "better_supabase"."page_conversations"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_conversations.filters, '{}'::jsonb);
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
  if v_filters ? 'offset' then
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('kind') then
      raise exception 'facet is one of kind' using errcode = '22023', hint = 'MESSAGING_INVALID';
    end if;
    with s as (
      select (case v_facet when 'kind' then (x."kind")::text end) as v
      from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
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
      select 1 from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'createdAt', 'title') then
    raise exception 'sort is one of lastMessageAt, createdAt, title' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (coalesce(x."last_message_at", 'epoch'::timestamptz), x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((coalesce(x."last_message_at", 'epoch'::timestamptz))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          coalesce(x."last_message_at", 'epoch'::timestamptz) <= (v_after ->> 0)::timestamptz
          and (
            (coalesce(x."last_message_at", 'epoch'::timestamptz) < (v_after ->> 0)::timestamptz)
            or (coalesce(x."last_message_at", 'epoch'::timestamptz) = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by coalesce(x."last_message_at", 'epoch'::timestamptz) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          x."created_at" <= (v_after ->> 0)::timestamptz
          and (
            (x."created_at" < (v_after ->> 0)::timestamptz)
            or (x."created_at" = (v_after ->> 0)::timestamptz and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by x."created_at" desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (lower(coalesce(x."title", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."title", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'title' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MESSAGING_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid() and m."conversation_id" = x."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
    ) as j, jsonb_build_array((lower(coalesce(x."title", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."title", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."title", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."title", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."title", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."conversations" x
      where x."org_id" = page_conversations.tenant
        and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = x."id" and k."user_id" = auth.uid())
        and (case when not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      ) then true else (
      not (
        v_filters -> 'kind' is not null
        and jsonb_typeof(v_filters -> 'kind') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'kind') = 'array'
          and jsonb_array_length(v_filters -> 'kind') = 0
        )
      )
      or (x."kind")::text = any((case
        when jsonb_typeof(v_filters -> 'kind') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'kind'))
        else array[v_filters ->> 'kind']
      end)::text[])
    ) end)
        and (v_search is null or x."title" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_conversations"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_conversations"(uuid, jsonb) to authenticated, service_role;

-- One conversation the caller is a member of, as list_conversations returns it, or null.
create or replace function "better_supabase"."get_conversation_summary"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(c) || jsonb_build_object(
      'unread', (select count(*) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'mentions', (select count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) from "better_supabase"."messages" m, "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid() and m."conversation_id" = c."id" and (m."thread_id" is null or m."broadcast") and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz) and m."archived_at" is null and m."author_id" is distinct from auth.uid()),
      'lastReadAt', (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid()),
      'notify', (select k."notify" from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
    )
  from "better_supabase"."conversations" c
  where c."id" = get_conversation_summary.conversation
    and exists (select 1 from "better_supabase"."conversation_members" k where k."conversation_id" = c."id" and k."user_id" = auth.uid())
$$;
revoke execute on function "better_supabase"."get_conversation_summary"(uuid) from public, anon;
grant execute on function "better_supabase"."get_conversation_summary"(uuid) to authenticated, service_role;

-- Unread top-level messages and mentions per member conversation of the
-- caller in a tenant: { conversationId: { unread, mentions } }, for badges.
create or replace function "better_supabase"."unread_counts"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_object_agg(k."conversation_id"::text, jsonb_build_object('unread', u.unread, 'mentions', u.mentions)), '{}'::jsonb)
  from "better_supabase"."conversation_members" k
  cross join lateral (
    select count(*) as unread,
      count(*) filter (where auth.uid() = any (m."mentions") or m."mention_scope" is not null) as mentions
    from "better_supabase"."messages" m
    where m."conversation_id" = k."conversation_id"
      and (m."thread_id" is null or m."broadcast")
      and m."sent_at" > coalesce(k."last_read_at", '-infinity'::timestamptz)
      and m."archived_at" is null
      and m."author_id" is distinct from auth.uid()
  ) u
  where k."user_id" = auth.uid()
    and k."org_id" = unread_counts.tenant
    and u.unread > 0
$$;
revoke execute on function "better_supabase"."unread_counts"(uuid) from public, anon;
grant execute on function "better_supabase"."unread_counts"(uuid) to authenticated, service_role;

-- Marks a conversation (thread null) or a thread read up to read_at, default
-- now. A member's conversation marker lives on their member row; everyone
-- else's, and every thread marker, in thread_reads. Markers only move forward.
create or replace function "better_supabase"."mark_read"(conversation uuid, thread uuid default null, read_at timestamptz default null)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant uuid;
  v_at timestamptz := least(coalesce(mark_read.read_at, now()), now());
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'sign in to mark messages read' using errcode = '42501', hint = 'MESSAGING_SIGNED_OUT';
  end if;
  select c."org_id" into v_tenant from "better_supabase"."conversations" c where c."id" = mark_read.conversation;
  if v_tenant is null or not "better_supabase"."can_conversation"(mark_read.conversation, 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if mark_read.thread is null then
    update "better_supabase"."conversation_members" k set "last_read_at" = greatest(coalesce(k."last_read_at", v_at), v_at)
    where k."conversation_id" = mark_read.conversation and k."user_id" = auth.uid();
    if found then
      return v_at;
    end if;
  elsif not exists (select 1 from "better_supabase"."messages" m where m."id" = mark_read.thread and m."conversation_id" = mark_read.conversation and m."thread_id" is null) then
    raise exception 'no such thread in this conversation' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  insert into "better_supabase"."thread_reads" ("org_id", "user_id", "conversation_id", "thread_id", "last_read_at")
  values (v_tenant, auth.uid(), mark_read.conversation, mark_read.thread, v_at)
  on conflict ("user_id", "conversation_id", "thread_id")
  do update set "last_read_at" = greatest("better_supabase"."thread_reads"."last_read_at", excluded."last_read_at");
  return v_at;
end;
$$;
revoke execute on function "better_supabase"."mark_read"(uuid, uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."mark_read"(uuid, uuid, timestamptz) to authenticated, service_role;

-- Where user (default the caller) has read a conversation to: the member
-- marker, else the thread_reads one. For counters such as record_summary.
create or replace function "better_supabase"."conversation_read_at"(conversation uuid, member uuid default null)
returns timestamptz
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(
    (select k."last_read_at" from "better_supabase"."conversation_members" k where k."conversation_id" = conversation_read_at.conversation and k."user_id" = coalesce(conversation_read_at.member, auth.uid())),
    (select r."last_read_at" from "better_supabase"."thread_reads" r where r."conversation_id" = conversation_read_at.conversation and r."user_id" = coalesce(conversation_read_at.member, auth.uid()) and r."thread_id" is null)
  )
$$;
revoke execute on function "better_supabase"."conversation_read_at"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."conversation_read_at"(uuid, uuid) to authenticated, service_role;

-- Sets how a member hears of a conversation: all, mentions or none.
create or replace function "better_supabase"."set_conversation_notify"(conversation uuid, level text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if set_conversation_notify.level not in ('all', 'mentions', 'none') then
    raise exception 'level is all, mentions or none' using errcode = '22023', hint = 'MESSAGING_NOTIFY_INVALID';
  end if;
  update "better_supabase"."conversation_members" k set "notify" = set_conversation_notify.level
  where k."conversation_id" = set_conversation_notify.conversation and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."set_conversation_notify"(uuid, text) from public, anon;
grant execute on function "better_supabase"."set_conversation_notify"(uuid, text) to authenticated, service_role;

-- Broadcasts that the caller is typing (or stopped) on the conversation's
-- private topic, for clients that don't send the broadcast themselves. The
-- service names who types in actor (a bot's name), default 'bot'.

create or replace function "better_supabase"."set_typing"(conversation uuid, typing boolean default true, actor text default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_who text;
begin
  if coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    v_who := coalesce(set_typing.actor, 'bot');
  elsif auth.uid() is null or not "better_supabase"."can_conversation"(set_typing.conversation, 'send') then
    return false;
  else
    v_who := auth.uid()::text;
  end if;
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is null then
    return false;
  end if;
  perform realtime.send(
    jsonb_build_object('conversationId', set_typing.conversation, 'userId', v_who, 'typing', coalesce(set_typing.typing, true)),
    'typing',
    'messages:' || set_typing.conversation::text,
    true
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."set_typing"(uuid, boolean, text) from public, anon;
grant execute on function "better_supabase"."set_typing"(uuid, boolean, text) to authenticated, service_role;


-- The mentions in a body: @[Name](user:<id>) or @[Name](<id>) users,
-- @[Name](subject:<type>/<id>) records, and @channel or @here.
create or replace function "better_supabase"."parse_mentions"(body text)
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select jsonb_build_object(
    'users', coalesce((
      select jsonb_agg(distinct lower(m[1]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\((?:user:)?([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\)', 'gi') m
    ), '[]'::jsonb),
    'subjects', coalesce((
      select jsonb_agg(distinct jsonb_build_object('type', m[1], 'id', m[2]))
      from regexp_matches(parse_mentions.body, '@\[[^\]\n]{1,100}\]\(subject:([a-z][a-z0-9_-]{0,62})/([^)\s]{1,200})\)', 'g') m
    ), '[]'::jsonb),
    'scope', case
      when parse_mentions.body ~ '(^|[^\w@])@channel\M' then 'channel'
      when parse_mentions.body ~ '(^|[^\w@])@here\M' then 'here'
    end
  )
$$;
revoke execute on function "better_supabase"."parse_mentions"(text) from public, anon;
grant execute on function "better_supabase"."parse_mentions"(text) to authenticated, service_role;

-- Whether a file anchor has a valid shape: an attachmentId, and optionally a
-- page from 1, a region as fractions of the page or frame (x, y, width,
-- height, inside 0 to 1), and a time span in seconds (start from 0, end
-- after start).
create or replace function "better_supabase"."messaging_file_anchor_valid"(anchor jsonb)
returns boolean
language sql
immutable
set search_path = ''
as $$
  select coalesce(
    jsonb_typeof(anchor) = 'object'
    and anchor ->> 'kind' = 'file'
    and coalesce(anchor ->> 'attachmentId', '') ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'
    and (anchor -> 'page' is null
      or (jsonb_typeof(anchor -> 'page') = 'number' and (anchor ->> 'page')::numeric >= 1
        and (anchor ->> 'page')::numeric = trunc((anchor ->> 'page')::numeric)))
    and (anchor -> 'region' is null
      or (jsonb_typeof(anchor -> 'region') = 'object'
        and jsonb_typeof(anchor -> 'region' -> 'x') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'y') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'width') = 'number'
        and jsonb_typeof(anchor -> 'region' -> 'height') = 'number'
        and (anchor -> 'region' ->> 'x')::numeric >= 0
        and (anchor -> 'region' ->> 'y')::numeric >= 0
        and (anchor -> 'region' ->> 'width')::numeric > 0
        and (anchor -> 'region' ->> 'height')::numeric > 0
        and (anchor -> 'region' ->> 'x')::numeric + (anchor -> 'region' ->> 'width')::numeric <= 1
        and (anchor -> 'region' ->> 'y')::numeric + (anchor -> 'region' ->> 'height')::numeric <= 1))
    and (anchor -> 'start' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and (anchor ->> 'start')::numeric >= 0))
    and (anchor -> 'end' is null
      or (jsonb_typeof(anchor -> 'start') = 'number' and jsonb_typeof(anchor -> 'end') = 'number'
        and (anchor ->> 'end')::numeric > (anchor ->> 'start')::numeric)),
    false)
$$;
revoke execute on function "better_supabase"."messaging_file_anchor_valid"(jsonb) from public, anon;
grant execute on function "better_supabase"."messaging_file_anchor_valid"(jsonb) to authenticated, service_role;

-- Stores the records a sent message mentions, at most 20 of registered
-- subject types, in place of the ones stored before. A deleted or unsent
-- message keeps none.
create or replace function "better_supabase"."index_record_mentions"(message uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from "better_supabase"."message_record_mentions" x where x."message_id" = index_record_mentions.message;
  insert into "better_supabase"."message_record_mentions" ("org_id", "message_id", "conversation_id", "subject_type", "subject_id", "created_at")
  select m."org_id", m."id", m."conversation_id", r.subject_type, r.subject_id, m."sent_at"
  from "better_supabase"."messages" m
  cross join lateral (
    select s ->> 'type' as subject_type, s ->> 'id' as subject_id
    from jsonb_array_elements("better_supabase"."parse_mentions"(m."body") -> 'subjects') s
    where s ->> 'type' = any ("better_supabase"."subject_types"())
    limit 20
  ) r
  where m."id" = index_record_mentions.message
    and m."sent_at" is not null and m."archived_at" is null
  on conflict do nothing;
end;
$$;
revoke execute on function "better_supabase"."index_record_mentions"(uuid) from public, anon, authenticated;

-- The sent messages that mention a record, newest first: before
-- (before, before_id) when given. Each item has the message and its
-- conversation's id, kind, title and record. Runs as the caller, so it lists
-- the messages they read, and nothing when they can't read the record.
create or replace function "better_supabase"."list_record_mentions"(subject_type text, subject_id text, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select case when not coalesce("better_supabase"."can_subject"(list_record_mentions.subject_type, list_record_mentions.subject_id, 'read'), false)
    then '[]'::jsonb
    else coalesce((
      with p as materialized (
        select x."message_id" as message, x."conversation_id" as conversation, x."created_at" as created_at
        from "better_supabase"."message_record_mentions" x
        where x."subject_type" = list_record_mentions.subject_type and x."subject_id" = list_record_mentions.subject_id
          and (list_record_mentions.before is null
            or (x."created_at", x."message_id") < (list_record_mentions.before, coalesce(list_record_mentions.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
        order by x."created_at" desc, x."message_id" desc
        limit least(greatest(coalesce(list_record_mentions.max_rows, 20), 1), 100)
      ),
      j as materialized (
        select e.row from jsonb_array_elements("better_supabase"."messaging_messages_json"(array(select p.message from p))) e(row)
      )
      select jsonb_agg(jsonb_build_object(
        'message', j.row,
        'conversation', jsonb_build_object('id', c."id", 'kind', c."kind", 'title', c."title", 'subject_type', c."subject_type", 'subject_id', c."subject_id")
      ) order by p.created_at desc, p.message desc)
      from p
      join "better_supabase"."conversations" c on c."id" = p.conversation
      left join j on (j.row ->> 'id')::uuid = p.message
    ), '[]'::jsonb)
  end
$$;
revoke execute on function "better_supabase"."list_record_mentions"(text, text, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_record_mentions"(text, text, timestamptz, uuid, integer) to authenticated, service_role;

-- Sends a message. attrs: parentId (a reply), document (rich text next to
-- body as plain text), anchor (where on the record a top-level message
-- points, such as a text range), mentions (user ids, merged with the body's
-- markup), broadcast (a reply also shown in the conversation), scheduledFor (sends
-- later) and fields (the extra columns). attachments: ids of files the caller
-- uploaded to the conversation. Returns the message.
create or replace function "better_supabase"."send_message"(conversation uuid, body text, attrs jsonb default '{}', attachments uuid[] default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conv "better_supabase"."conversations";
  v_id uuid;
  v_parent uuid := nullif(send_message.attrs ->> 'parentId', '')::uuid;
  v_root uuid;
  v_parsed jsonb := "better_supabase"."parse_mentions"(send_message.body);
  v_mentions uuid[];
  v_scheduled timestamptz := nullif(send_message.attrs ->> 'scheduledFor', '')::timestamptz;
  v_count integer;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_conv from "better_supabase"."conversations" c where c."id" = send_message.conversation;
  if not found or not "better_supabase"."can_conversation"(v_conv."id", 'read') then
    raise exception 'no such conversation you can read' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_conv."access" = 'tenant' and not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') and v_conv."archived_at" is null
    and coalesce(better_supabase.can('tenant', v_conv."org_id", 'messages.send'), false) then
    perform "better_supabase"."create_conversation_members"(v_conv."id", array[auth.uid()]);
  end if;
  if not "better_supabase"."can_conversation"(v_conv."id", 'send') then
    raise exception 'not allowed to send messages here' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if nullif(trim(coalesce(send_message.body, '')), '') is null and cardinality(coalesce(send_message.attachments, '{}')) = 0 then
    raise exception 'a message needs a body or a file' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  if v_parent is not null then
    select m."thread_id" into v_root from "better_supabase"."messages" m
    where m."id" = v_parent and m."conversation_id" = v_conv."id"
      and m."sent_at" is not null and m."archived_at" is null;
    if not found then
      raise exception 'reply to a sent message in the same conversation' using errcode = '22023', hint = 'MESSAGING_PARENT_INVALID';
    end if;
    -- One level of threads: a reply to a reply joins the root's thread.
    v_parent := coalesce(v_root, v_parent);
  end if;
  if v_parent is null and send_message.attrs -> 'anchor' ->> 'kind' = 'file' then
    if not "better_supabase"."messaging_file_anchor_valid"(send_message.attrs -> 'anchor') then
      raise exception 'a file anchor needs an attachmentId, a page from 1, a region inside 0 to 1 and a time span from 0' using errcode = '22023', hint = 'MESSAGING_ANCHOR_INVALID';
    end if;
    raise exception 'install the attachments block to anchor a message to a file' using errcode = '22023', hint = 'MESSAGING_ATTACHMENTS_UNAVAILABLE';
  end if;
  if v_scheduled is not null and v_scheduled <= now() then
    v_scheduled := null;
  end if;
  v_mentions := array(
    select distinct x from (
      select (jsonb_array_elements_text(coalesce(send_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
      union
      select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
    ) s
  );
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_send"(uuid, text, jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text, $3::jsonb)', v_hook::oid::regproc)
        using send_message.conversation, send_message.body, send_message.attrs;
    end if;
  end;
  begin
    insert into "better_supabase"."messages" ("org_id", "conversation_id", "parent_id", "thread_id", "author_id", "author_kind", "author_name", "body", "document", "anchor",
      "mentions", "mention_scope", "broadcast", "scheduled_at", "sent_at")
    values (v_conv."org_id", v_conv."id", v_parent, case when v_parent is null then null else coalesce(v_root, v_parent) end,
      auth.uid(), case
      when send_message.attrs -> 'actor' ->> 'kind' ~ '^[a-z][a-z_-]{0,31}$' then send_message.attrs -> 'actor' ->> 'kind'
      when auth.jwt() -> 'act' ->> 'kind' = 'agent' then 'agent'
      when auth.role() = 'service_role' then 'service'
      when auth.uid() is null then 'system'
      else 'user' end, left(coalesce(nullif(send_message.attrs -> 'actor' ->> 'name', ''), auth.jwt() -> 'act' ->> 'name'), 120), coalesce(send_message.body, ''), send_message.attrs -> 'document',
      case when v_parent is null then send_message.attrs -> 'anchor' end, v_mentions,
      case when v_conv."access" = 'subject' then null else v_parsed ->> 'scope' end,
      v_parent is not null and coalesce((send_message.attrs ->> 'broadcast')::boolean, false),
      v_scheduled, case when v_scheduled is null then now() end)
    returning "id" into v_id;
  exception when check_violation or invalid_text_representation or datetime_field_overflow then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if cardinality(coalesce(send_message.attachments, '{}')) > 0 then
    raise exception 'install the attachments block to send files' using errcode = '22023', hint = 'MESSAGING_ATTACHMENTS_UNAVAILABLE';
  end if;
  if v_scheduled is null then
    perform "better_supabase"."messaging_message_sent"(v_id);
  else
    null;
  end if;
  return "better_supabase"."messaging_messages_json"(array[v_id]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."send_message"(uuid, text, jsonb, uuid[]) from public, anon;
grant execute on function "better_supabase"."send_message"(uuid, text, jsonb, uuid[]) to authenticated, service_role;

-- Sends the scheduled messages that are due, oldest first, at most max_rows.
-- The jobs queue (options.scheduleQueue) or a cron calls it as the service
-- role. Returns how many it sent.
create or replace function "better_supabase"."publish_due_messages"(max_rows integer default 100)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
  v_sent integer := 0;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'publish_due_messages runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  for v_id in
    select m."id" from "better_supabase"."messages" m
    where m."sent_at" is null and m."archived_at" is null and m."scheduled_at" <= now()
    order by m."scheduled_at", m."id"
    limit least(greatest(coalesce(publish_due_messages.max_rows, 100), 1), 1000)
    for update skip locked
  loop
    update "better_supabase"."messages" m set "sent_at" = now() where m."id" = v_id;
    perform "better_supabase"."messaging_message_sent"(v_id);
    v_sent := v_sent + 1;
  end loop;
  return v_sent;
end;
$$;
revoke execute on function "better_supabase"."publish_due_messages"(integer) from public, anon, authenticated;
grant execute on function "better_supabase"."publish_due_messages"(integer) to service_role;

-- Edits the caller's own message; the old body goes to
-- message_edits. attrs: document (null removes it), mentions, fields.
create or replace function "better_supabase"."edit_message"(message uuid, body text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
  v_parsed jsonb := "better_supabase"."parse_mentions"(edit_message.body);
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = edit_message.message and m."author_id" = auth.uid() and m."archived_at" is null
    and "better_supabase"."can_conversation"(m."conversation_id", 'read');
  if not found then
    raise exception 'no message of yours has this id' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  if v_msg."sent_at" is not null and not (true) then
    raise exception 'this message can no longer be edited' using errcode = '55000', hint = 'MESSAGING_EDIT_CLOSED';
  end if;
  if nullif(trim(coalesce(edit_message.body, '')), '') is null then
    raise exception 'a message needs a body' using errcode = '23502', hint = 'MESSAGING_BODY_REQUIRED';
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_message_edit"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using edit_message.message, edit_message.body;
    end if;
  end;
  insert into "better_supabase"."message_edits" ("org_id", "message_id", "body", "document", "edited_by")
  values (v_msg."org_id", v_msg."id", v_msg."body", v_msg."document", auth.uid());
  begin
    update "better_supabase"."messages" m set
      "body" = edit_message.body,
      "document" = case when edit_message.attrs ? 'document' then edit_message.attrs -> 'document' else m."document" end,
      "mentions" = array(
        select distinct x from (
          select (jsonb_array_elements_text(coalesce(edit_message.attrs -> 'mentions', '[]'::jsonb)))::uuid as x
          union
          select (jsonb_array_elements_text(v_parsed -> 'users'))::uuid
        ) s
      ),
      "edited_at" = now()
    where m."id" = v_msg."id"
    returning * into v_msg;
  exception when check_violation or invalid_text_representation then
    raise exception 'a message field has an invalid value' using errcode = '22023', hint = 'MESSAGING_MESSAGE_INVALID';
  end;
  if v_msg."sent_at" is not null then
    perform "better_supabase"."index_record_mentions"(v_msg."id");
    null;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_message_edit"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_msg."id";
    end if;
  end;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."edit_message"(uuid, text, jsonb) from public, anon;
grant execute on function "better_supabase"."edit_message"(uuid, text, jsonb) to authenticated, service_role;

-- Deletes a message: its author or a moderator. It stays as a placeholder
-- (empty body, archived_at) so its thread keeps its place, and its files go.
create or replace function "better_supabase"."delete_message"(message uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = delete_message.message and m."archived_at" is null
    and "better_supabase"."can_conversation"(m."conversation_id", 'read');
  if not found then
    return false;
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') or coalesce(v_msg."author_id" = auth.uid(), false) or "better_supabase"."can_conversation"(v_msg."conversation_id", 'moderate')) then
    raise exception 'not allowed to delete this message' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  update "better_supabase"."messages" m set "body" = '', "document" = null, "mentions" = '{}', "mention_scope" = null,
    "pinned_at" = null, "pinned_by" = null, "archived_at" = now()
  where m."id" = v_msg."id"
  returning * into v_msg;
  delete from "better_supabase"."message_edits" x where x."message_id" = v_msg."id";
  delete from "better_supabase"."message_record_mentions" x where x."message_id" = v_msg."id";
  if v_msg."sent_at" is not null then
    null;
  end if;
  return true;
end;
$$;
revoke execute on function "better_supabase"."delete_message"(uuid) from public, anon;
grant execute on function "better_supabase"."delete_message"(uuid) to authenticated, service_role;

-- Pins or unpins a message: anyone who may send to the conversation.
create or replace function "better_supabase"."pin_message"(message uuid, pinned boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = pin_message.message and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "better_supabase"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such message you can pin' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "better_supabase"."messages" m
  set "pinned_at" = case when pin_message.pinned then coalesce(m."pinned_at", now()) end,
    "pinned_by" = case when pin_message.pinned then coalesce(m."pinned_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  null;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."pin_message"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."pin_message"(uuid, boolean) to authenticated, service_role;

-- Resolves a thread (its root message) or opens it again: the root's author,
-- or anyone who may send to the conversation.
create or replace function "better_supabase"."resolve_message"(message uuid, resolved boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_msg "better_supabase"."messages";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_msg from "better_supabase"."messages" m
  where m."id" = resolve_message.message and m."thread_id" is null and m."archived_at" is null and m."sent_at" is not null;
  if not found or not "better_supabase"."can_conversation"(v_msg."conversation_id", 'send') then
    raise exception 'no such thread you can resolve' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  update "better_supabase"."messages" m
  set "resolved_at" = case when resolve_message.resolved then coalesce(m."resolved_at", now()) end,
    "resolved_by" = case when resolve_message.resolved then coalesce(m."resolved_by", auth.uid()) end
  where m."id" = v_msg."id"
  returning * into v_msg;
  null;
  return "better_supabase"."messaging_messages_json"(array[v_msg."id"]) -> 0;
end;
$$;
revoke execute on function "better_supabase"."resolve_message"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."resolve_message"(uuid, boolean) to authenticated, service_role;

-- A page of a conversation's top-level messages (and replies sent to it too),
-- oldest first: the newest max_rows before (before, before_id), or with
-- after, the oldest after (after, after_id). Scheduled messages show to their
-- author only, after the sent ones.
create or replace function "better_supabase"."list_messages"(conversation uuid, after timestamptz default null, after_id uuid default null, before timestamptz default null, before_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select p."id" from (
      select m."id" from "better_supabase"."messages" m
      where m."conversation_id" = list_messages.conversation
        and (m."thread_id" is null or m."broadcast")
        and m."sent_at" is not null
        and (list_messages.after is null
          or (m."sent_at", m."id") > (list_messages.after, coalesce(list_messages.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
        and (list_messages.before is null
          or (m."sent_at", m."id") < (list_messages.before, coalesce(list_messages.before_id, 'ffffffff-ffff-ffff-ffff-ffffffffffff'::uuid)))
      order by
        case when list_messages.after is null then m."sent_at" end desc,
        case when list_messages.after is null then m."id" end desc,
        m."sent_at", m."id"
      limit least(greatest(coalesce(list_messages.max_rows, 50), 1), 200)
    ) p
    union all
    select m."id" from "better_supabase"."messages" m
    where m."conversation_id" = list_messages.conversation
      and m."sent_at" is null and m."archived_at" is null
      and m."author_id" = auth.uid()
      and list_messages.after is null and list_messages.before is null
  ))
$$;
revoke execute on function "better_supabase"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_messages"(uuid, timestamptz, uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- A thread's replies, oldest first, after (after, after_id) when given.
create or replace function "better_supabase"."list_replies"(message uuid, after timestamptz default null, after_id uuid default null, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."thread_id" = list_replies.message
      and (m."sent_at" is not null or m."author_id" = auth.uid())
      and (list_replies.after is null
        or (m."sent_at", m."id") > (list_replies.after, coalesce(list_replies.after_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by m."sent_at" nulls last, m."id"
    limit least(greatest(coalesce(list_replies.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "better_supabase"."list_replies"(uuid, timestamptz, uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_replies"(uuid, timestamptz, uuid, integer) to authenticated, service_role;

-- The top-level messages anchored to a file, oldest first: the comments on
-- its pages, regions and moments. Only the conversations the caller can read.
create or replace function "better_supabase"."list_file_anchors"(attachment uuid, max_rows integer default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."anchor" ->> 'kind' = 'file'
      and m."anchor" ->> 'attachmentId' = list_file_anchors.attachment::text
      and m."sent_at" is not null and m."archived_at" is null
    order by m."sent_at", m."id"
    limit least(greatest(coalesce(list_file_anchors.max_rows, 100), 1), 500)
  ))
$$;
revoke execute on function "better_supabase"."list_file_anchors"(uuid, integer) from public, anon;
grant execute on function "better_supabase"."list_file_anchors"(uuid, integer) to authenticated, service_role;

-- One message the caller can read, or null: for a Realtime ping's id.
create or replace function "better_supabase"."get_message"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array[get_message.message]) -> 0
$$;
revoke execute on function "better_supabase"."get_message"(uuid) from public, anon;
grant execute on function "better_supabase"."get_message"(uuid) to authenticated, service_role;

-- A message's earlier versions, newest first.
create or replace function "better_supabase"."list_message_edits"(message uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x."edited_at" desc), '[]'::jsonb)
  from "better_supabase"."message_edits" x where x."message_id" = list_message_edits.message
$$;
revoke execute on function "better_supabase"."list_message_edits"(uuid) from public, anon;
grant execute on function "better_supabase"."list_message_edits"(uuid) to authenticated, service_role;

-- Pinned messages of a conversation, latest pin first.
create or replace function "better_supabase"."list_pinned_messages"(conversation uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select "better_supabase"."messaging_messages_json"(array(
    select m."id" from "better_supabase"."messages" m
    where m."conversation_id" = list_pinned_messages.conversation and m."pinned_at" is not null
    order by m."pinned_at" desc limit 100
  ))
$$;
revoke execute on function "better_supabase"."list_pinned_messages"(uuid) from public, anon;
grant execute on function "better_supabase"."list_pinned_messages"(uuid) to authenticated, service_role;


-- The summary of a thread (by its root message) or of a conversation's
-- top-level messages (thread null), or null. stale is true once a message in
-- scope was sent after through_at, or edited or deleted after the summary was
-- saved. Notes never count. Runs as the caller, so it shows only summaries of
-- conversations they read.
create or replace function "better_supabase"."thread_summary"(conversation uuid default null, thread uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(s) || jsonb_build_object(
    'stale', exists (
      select 1 from "better_supabase"."messages" m
      where m."conversation_id" = s."conversation_id"
        and m."kind" = 'message' and m."sent_at" is not null
        and case when s."thread_id" is null then m."thread_id" is null
          else m."id" = s."thread_id" or m."thread_id" = s."thread_id" end
        and (m."sent_at" > s."through_at"
          or m."edited_at" > s."updated_at"
          or m."archived_at" > s."updated_at")
    )
  )
  from "better_supabase"."thread_summaries" s
  where s."conversation_id" = coalesce(thread_summary.conversation,
      (select m."conversation_id" from "better_supabase"."messages" m where m."id" = thread_summary.thread))
    and s."thread_id" is not distinct from thread_summary.thread
$$;
revoke execute on function "better_supabase"."thread_summary"(uuid, uuid) from public, anon;
grant execute on function "better_supabase"."thread_summary"(uuid, uuid) to authenticated, service_role;

-- Saves the summary of a thread (by its sent root message) or of a
-- conversation (thread null), in place of the one saved before. attrs: model,
-- messageCount and throughAt (when the newest summarized message was sent).
-- The service role calls it after the app read the messages as the user.
-- Returns the summary as thread_summary does.
create or replace function "better_supabase"."upsert_thread_summary"(conversation uuid, thread uuid, summary text, attrs jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conversation uuid;
  v_tenant uuid;
  v_count integer;
begin
  if not coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin') then
    raise exception 'upsert_thread_summary runs as the service role' using errcode = '42501', hint = 'MESSAGING_FORBIDDEN';
  end if;
  if upsert_thread_summary.thread is null then
    select c."id", c."org_id" into v_conversation, v_tenant
    from "better_supabase"."conversations" c where c."id" = upsert_thread_summary.conversation;
  else
    select m."conversation_id", m."org_id" into v_conversation, v_tenant
    from "better_supabase"."messages" m
    where m."id" = upsert_thread_summary.thread and m."thread_id" is null and m."sent_at" is not null
      and (upsert_thread_summary.conversation is null or m."conversation_id" = upsert_thread_summary.conversation);
  end if;
  if v_conversation is null then
    raise exception 'no such conversation or thread root' using errcode = 'P0002', hint = 'MESSAGING_NOT_FOUND';
  end if;
  begin
    v_count := coalesce((upsert_thread_summary.attrs ->> 'messageCount')::integer, 0);
  exception when invalid_text_representation or numeric_value_out_of_range then
    v_count := -1;
  end;
  if char_length(btrim(coalesce(upsert_thread_summary.summary, ''))) not between 1 and 20000
    or char_length(upsert_thread_summary.attrs ->> 'model') > 200
    or v_count < 0
    or upsert_thread_summary.attrs ->> 'throughAt' is null then
    raise exception 'a summary needs 1 to 20000 characters, a message count and throughAt' using errcode = '22023', hint = 'MESSAGING_SUMMARY_INVALID';
  end if;
  insert into "better_supabase"."thread_summaries" ("org_id", "conversation_id", "thread_id", "summary", "model", "message_count", "through_at")
  values (v_tenant, v_conversation, upsert_thread_summary.thread, btrim(upsert_thread_summary.summary),
    upsert_thread_summary.attrs ->> 'model', v_count, (upsert_thread_summary.attrs ->> 'throughAt')::timestamptz)
  on conflict ("conversation_id", "thread_id") do update
  set "summary" = excluded."summary",
    "model" = excluded."model",
    "message_count" = excluded."message_count",
    "through_at" = excluded."through_at",
    "updated_at" = now();
  return "better_supabase"."thread_summary"(v_conversation, upsert_thread_summary.thread);
end;
$$;
revoke execute on function "better_supabase"."upsert_thread_summary"(uuid, uuid, text, jsonb) from public, anon, authenticated;
grant execute on function "better_supabase"."upsert_thread_summary"(uuid, uuid, text, jsonb) to service_role;



-- Whether the caller reads conversation `id` (text, from a topic name).
create or replace function "better_supabase"."conversation_topic_allowed"(id text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select case
    when conversation_topic_allowed.id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
      then exists (select 1 from "better_supabase"."conversations" c where c."id" = conversation_topic_allowed.id::uuid)
    else false
  end
$$;
revoke execute on function "better_supabase"."conversation_topic_allowed"(text) from public, anon;
grant execute on function "better_supabase"."conversation_topic_allowed"(text) to authenticated, service_role;

create or replace function "better_supabase"."messaging_message_broadcast"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if to_regprocedure('realtime.send(jsonb, text, text, boolean)') is not null and new."sent_at" is not null then
    perform realtime.send(
      jsonb_build_object('conversationId', new."conversation_id", 'messageId', new."id", 'threadId', new."thread_id"),
      case when tg_op = 'INSERT' or old."sent_at" is null then 'message' when new."archived_at" is not null then 'message_deleted' else 'message_updated' end,
      'messages:' || new."conversation_id"::text,
      true
    );
  end if;
  return null;
end;
$$;
revoke execute on function "better_supabase"."messaging_message_broadcast"() from public, anon, authenticated;
create trigger "bsb_messaging_message_broadcast" after insert or update on "better_supabase"."messages"
  for each row execute function "better_supabase"."messaging_message_broadcast"();

create policy bsb_messaging_receive on realtime.messages
  for select to authenticated
  using (realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "better_supabase"."conversation_topic_allowed"(substr((select realtime.topic()), 10)));
create policy bsb_messaging_broadcast on realtime.messages
  for insert to authenticated
  with check ((realtime.messages.extension in ('broadcast', 'presence')
        and (select realtime.topic()) like 'messages:' || '%'
        and "better_supabase"."conversation_topic_allowed"(substr((select realtime.topic()), 10))) and (select better_supabase.actor_may_write()));

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."conversations" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (("better_supabase"."conversations"."org_id" = any(array(select better_supabase.tenant_ids_with('messages.read')))
    and case "better_supabase"."conversations"."access"
      when 'tenant' then true
      when 'members' then "better_supabase"."is_conversation_member"("better_supabase"."conversations"."id")
      when 'subject' then coalesce("better_supabase"."can_subject"("better_supabase"."conversations"."subject_type", "better_supabase"."conversations"."subject_id", 'read'), false)
      else false
    end))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."conversations" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."conversations" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."conversations" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."conversation_members" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid())
  or exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."conversation_members" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."conversation_members" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."conversation_members" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."messages" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (("sent_at" is not null or "author_id" = (select auth.uid()))
  and exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."messages" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."messages" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."messages" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."message_edits" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."message_edits" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."message_edits" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."message_edits" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."thread_reads" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."thread_reads" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."thread_reads" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."thread_reads" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."message_record_mentions" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."messages" m where m."id" = "message_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."message_record_mentions" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."message_record_mentions" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."message_record_mentions" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."thread_summaries" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."conversations" c where c."id" = "conversation_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."thread_summaries" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."thread_summaries" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."thread_summaries" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "conversation_members_tenant_idx" on "better_supabase"."conversation_members" ("org_id");
create index "messages_tenant_idx" on "better_supabase"."messages" ("org_id");
create index "message_edits_tenant_idx" on "better_supabase"."message_edits" ("org_id");
create index "thread_reads_tenant_idx" on "better_supabase"."thread_reads" ("org_id");
create index "message_record_mentions_tenant_idx" on "better_supabase"."message_record_mentions" ("org_id");
create index "thread_summaries_tenant_idx" on "better_supabase"."thread_summaries" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."conversations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."thread_summaries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_129_messaging.sql
-- better-supabase module: messaging
-- @bsb-block-data messaging
-- @bsb-hash sha256:0e83164dcae527ea8ccd68b098e66804716ec959ac685c126b9100c721b4a768
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('messaging', 2, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
