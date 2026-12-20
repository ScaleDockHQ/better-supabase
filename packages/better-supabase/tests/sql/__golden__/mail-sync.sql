-- ==== alone: schema supabase/schemas/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block mail-sync@3 managed
-- @bsb-hash sha256:c131a426b435da0ce33640bbfcff378ecb6b2b0b6c4923d06958341b975f24c5
-- Gmail, Outlook and other mailboxes synced per member through their own OAuth grant: threads and messages linked to the people and companies they involve, logged as email activities, and a record of the mail members send, with opens and clicks per message and per template version.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Gmail, Outlook and other mailboxes synced per member: threads and messages
-- linked to the people and companies they involve, logged as activities.
create table "better_supabase"."mail_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "provider" text not null constraint bsb_mail_accounts_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$'),
  "address" text not null constraint bsb_mail_accounts_address_check check ("address" = lower("address") and "address" ~ '^[^@[:space:]]+@[^@[:space:]]+$'),
  "credential_ref" jsonb not null constraint bsb_mail_accounts_credential_ref_check check (jsonb_typeof("credential_ref") = 'object'),
  "share" text not null default 'records' constraint bsb_mail_accounts_share_check check ("share" in ('records', 'private')),
  "status" text not null default 'active' constraint bsb_mail_accounts_status_check check ("status" in ('active', 'paused', 'error', 'disconnected')),
  "sync_cursor" text,
  "last_synced_at" timestamptz,
  "last_error" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "user_id", "address")
);
create index mail_accounts_user_idx on "better_supabase"."mail_accounts" ("user_id");
create index mail_accounts_due_idx on "better_supabase"."mail_accounts" ("last_synced_at" nulls first) where "status" = 'active';
alter table "better_supabase"."mail_accounts" enable row level security;
revoke all on "better_supabase"."mail_accounts" from public, anon, authenticated;
grant select on "better_supabase"."mail_accounts" to authenticated;
grant all on "better_supabase"."mail_accounts" to service_role;
create table "better_supabase"."mail_threads" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null references "better_supabase"."mail_accounts" ("id") on delete cascade,
  "external_id" text not null,
  "subject" text,
  "snippet" text,
  "last_message_at" timestamptz,
  "message_count" integer not null default 0,
  "activity_id" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("account_id", "external_id")
);
create index mail_threads_tenant_recent_idx on "better_supabase"."mail_threads" ("tenant_id", "last_message_at" desc, "id" desc);
create index mail_threads_activity_idx on "better_supabase"."mail_threads" ("activity_id") where "activity_id" is not null;
alter table "better_supabase"."mail_threads" enable row level security;
revoke all on "better_supabase"."mail_threads" from public, anon, authenticated;
grant select on "better_supabase"."mail_threads" to authenticated;
grant all on "better_supabase"."mail_threads" to service_role;
create table "better_supabase"."mail_messages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null references "better_supabase"."mail_accounts" ("id") on delete cascade,
  "thread_id" uuid not null references "better_supabase"."mail_threads" ("id") on delete cascade,
  "external_id" text not null,
  "rfc_message_id" text,
  "direction" text not null constraint bsb_mail_messages_direction_check check ("direction" in ('inbound', 'outbound')),
  "from_address" text,
  "from_name" text,
  "to_addresses" text[] not null default '{}',
  "cc_addresses" text[] not null default '{}',
  "subject" text,
  "snippet" text,
  "body_text" text,
  "body_html" text,
  "sent_at" timestamptz not null,
  "template_version_id" uuid,
  "tracking_hash" text constraint bsb_mail_messages_tracking_hash_check check ("tracking_hash" ~ '^[0-9a-f]{64}$'),
  "opened_at" timestamptz,
  "open_count" integer not null default 0,
  "clicked_at" timestamptz,
  "click_count" integer not null default 0,
  "created_at" timestamptz not null default now(),
  unique ("account_id", "external_id")
);
create index mail_messages_thread_idx on "better_supabase"."mail_messages" ("thread_id", "sent_at");
create index mail_messages_rfc_idx on "better_supabase"."mail_messages" ("account_id", "rfc_message_id") where "rfc_message_id" is not null;
create unique index mail_messages_tracking_idx on "better_supabase"."mail_messages" ("tracking_hash") where "tracking_hash" is not null;
create index mail_messages_template_idx on "better_supabase"."mail_messages" ("tenant_id", "template_version_id") where "template_version_id" is not null;
alter table "better_supabase"."mail_messages" enable row level security;
revoke all on "better_supabase"."mail_messages" from public, anon, authenticated;
grant select on "better_supabase"."mail_messages" to authenticated;
grant all on "better_supabase"."mail_messages" to service_role;
create table "better_supabase"."mail_tracked_links" (
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."mail_messages" ("id") on delete cascade,
  "position" integer not null constraint bsb_mail_tracked_links_position_check check ("position" >= 0),
  "url" text not null constraint bsb_mail_tracked_links_url_check check ("url" ~* '^https?://' and length("url") <= 2048),
  "click_count" integer not null default 0,
  "created_at" timestamptz not null default now(),
  primary key ("message_id", "position")
);
alter table "better_supabase"."mail_tracked_links" enable row level security;
revoke all on "better_supabase"."mail_tracked_links" from public, anon, authenticated;
grant select on "better_supabase"."mail_tracked_links" to authenticated;
grant all on "better_supabase"."mail_tracked_links" to service_role;
create table "better_supabase"."mail_tracking_events" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."mail_messages" ("id") on delete cascade,
  "kind" text not null constraint bsb_mail_tracking_events_kind_check check ("kind" in ('open', 'click')),
  "position" integer,
  "user_agent" text constraint bsb_mail_tracking_events_user_agent_check check (length("user_agent") <= 300),
  "occurred_at" timestamptz not null default now()
);
create index mail_tracking_events_message_idx on "better_supabase"."mail_tracking_events" ("message_id", "occurred_at");
alter table "better_supabase"."mail_tracking_events" enable row level security;
revoke all on "better_supabase"."mail_tracking_events" from public, anon, authenticated;
grant select on "better_supabase"."mail_tracking_events" to authenticated;
grant all on "better_supabase"."mail_tracking_events" to service_role;
create table "better_supabase"."mail_thread_subjects" (
  "tenant_id" uuid not null,
  "thread_id" uuid not null references "better_supabase"."mail_threads" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "source" text not null default 'match' constraint bsb_mail_thread_subjects_source_check check ("source" in ('match', 'manual')),
  "created_at" timestamptz not null default now(),
  primary key ("thread_id", "subject_type", "subject_id")
);
create index mail_thread_subjects_subject_idx on "better_supabase"."mail_thread_subjects" ("subject_type", "subject_id");
alter table "better_supabase"."mail_thread_subjects" enable row level security;
revoke all on "better_supabase"."mail_thread_subjects" from public, anon, authenticated;
grant select on "better_supabase"."mail_thread_subjects" to authenticated;
grant all on "better_supabase"."mail_thread_subjects" to service_role;

-- Whether the caller may read a thread: its mailbox is theirs, or the mailbox
-- shares with records and the caller can read one of the thread's records.
create or replace function "better_supabase"."mail_thread_visible"(thread uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."mail_threads" x
    join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
    where x."id" = $1
      and (k."user_id" = auth.uid() or (
        k."share" = 'records'
        and coalesce(better_supabase.can('tenant', x."tenant_id", 'mail_sync.read'), false)
        and exists (
          select 1 from "better_supabase"."mail_thread_subjects" s
          where s."thread_id" = x."id"
            and "better_supabase"."can_subject"(s."subject_type", s."subject_id", 'read')
        )
      ))
  )
$$;
revoke execute on function "better_supabase"."mail_thread_visible"(uuid) from public, anon;
grant execute on function "better_supabase"."mail_thread_visible"(uuid) to authenticated, service_role;

create policy bsb_mail_accounts_read on "better_supabase"."mail_accounts"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))));
create policy bsb_mail_threads_read on "better_supabase"."mail_threads"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("id"));
create policy bsb_mail_messages_read on "better_supabase"."mail_messages"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("thread_id"));
create policy bsb_mail_thread_subjects_read on "better_supabase"."mail_thread_subjects"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("thread_id"));
create policy bsb_mail_tracked_links_read on "better_supabase"."mail_tracked_links"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")));
create policy bsb_mail_tracking_events_read on "better_supabase"."mail_tracking_events"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")));

alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_from_lower"
  check ("from_address" = lower("from_address"));
alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_to_lower"
  check ("to_addresses"::text = lower("to_addresses"::text));
alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_cc_lower"
  check ("cc_addresses"::text = lower("cc_addresses"::text));

-- Stores a message on its account: message is { externalId, threadId,
-- messageId, direction, from: { address, name }, to, cc, subject, snippet,
-- text, html, sentAt, templateVersionId, trackingHash }. Returns { id, threadId, created, direction }.
create or replace function "better_supabase"."store_mail_message"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account record;
  v_external text := nullif(trim(store_mail_message.message ->> 'externalId'), '');
  v_thread_ref text := coalesce(nullif(trim(store_mail_message.message ->> 'threadId'), ''), nullif(trim(store_mail_message.message ->> 'externalId'), ''));
  v_rfc text := nullif(trim(store_mail_message.message ->> 'messageId'), '');
  v_from text := lower(coalesce(nullif(trim(store_mail_message.message -> 'from' ->> 'address'), ''), case when jsonb_typeof(store_mail_message.message -> 'from') = 'string' then nullif(trim(store_mail_message.message ->> 'from'), '') end));
  v_direction text := nullif(trim(store_mail_message.message ->> 'direction'), '');
  v_template text := nullif(trim(store_mail_message.message ->> 'templateVersionId'), '');
  v_hash text := lower(nullif(trim(store_mail_message.message ->> 'trackingHash'), ''));
  v_sent timestamptz;
  v_thread uuid;
  v_id uuid;
begin
  select k."id" as id, k."tenant_id" as tenant, k."address" as address into v_account
  from "better_supabase"."mail_accounts" k where k."id" = store_mail_message.account;
  if jsonb_typeof(store_mail_message.message) <> 'object' or v_external is null or nullif(trim(store_mail_message.message ->> 'sentAt'), '') is null then
    raise exception 'a message needs an externalId and a sentAt' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if v_template is not null and v_template !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'templateVersionId is a uuid' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  v_sent := (nullif(trim(store_mail_message.message ->> 'sentAt'), ''))::timestamptz;
  v_direction := coalesce(v_direction, case when v_from = v_account.address then 'outbound' else 'inbound' end);
  if v_direction not in ('inbound', 'outbound') then
    raise exception 'direction is inbound or outbound' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  insert into "better_supabase"."mail_threads" ("tenant_id", "account_id", "external_id")
  values (v_account.tenant, v_account.id, v_thread_ref)
  on conflict ("account_id", "external_id") do update set "updated_at" = now()
  returning "id" into v_thread;
  select y."id" into v_id from "better_supabase"."mail_messages" y
  where y."account_id" = v_account.id
    and (y."external_id" = v_external or (v_rfc is not null and y."rfc_message_id" = v_rfc))
  order by y."external_id" = v_external desc
  limit 1;
  if v_id is not null then
    update "better_supabase"."mail_messages" y set "external_id" = v_external, "rfc_message_id" = coalesce(v_rfc, y."rfc_message_id")
    where y."id" = v_id
      and not exists (select 1 from "better_supabase"."mail_messages" z where z."account_id" = v_account.id and z."external_id" = v_external and z."id" <> v_id);
    return jsonb_build_object('id', v_id, 'threadId', (select y."thread_id" from "better_supabase"."mail_messages" y where y."id" = v_id), 'created', false, 'direction', v_direction);
  end if;
  insert into "better_supabase"."mail_messages" ("tenant_id", "account_id", "thread_id", "external_id", "rfc_message_id", "direction",
    "from_address", "from_name", "to_addresses", "cc_addresses", "subject", "snippet", "body_text", "body_html", "sent_at",
    "template_version_id", "tracking_hash")
  values (v_account.tenant, v_account.id, v_thread, v_external, v_rfc, v_direction,
    v_from, nullif(trim(store_mail_message.message -> 'from' ->> 'name'), ''), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'to') = 'array' then store_mail_message.message -> 'to' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'cc') = 'array' then store_mail_message.message -> 'cc' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'),
    nullif(trim(store_mail_message.message ->> 'subject'), ''), left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500), store_mail_message.message ->> 'text', store_mail_message.message ->> 'html', v_sent,
    v_template::uuid, case when v_direction = 'outbound' then v_hash end)
  returning "id" into v_id;
  update "better_supabase"."mail_threads" x set
    "subject" = coalesce(x."subject", nullif(trim(store_mail_message.message ->> 'subject'), '')),
    "snippet" = case when x."last_message_at" is null or v_sent >= x."last_message_at" then left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500) else x."snippet" end,
    "last_message_at" = greatest(x."last_message_at", v_sent),
    "message_count" = x."message_count" + 1,
    "updated_at" = now()
  where x."id" = v_thread;
  return jsonb_build_object('id', v_id, 'threadId', v_thread, 'created', true, 'direction', v_direction);
end;
$$;
revoke execute on function "better_supabase"."store_mail_message"(uuid, jsonb) from public, anon, authenticated;

-- Connects the caller's mailbox: credential_ref names the OAuth grant the
-- app stored for them. share is records (members who can read a linked
-- record see its threads) or private. Connecting again updates the grant.
create or replace function "better_supabase"."connect_mail_account"(tenant uuid, provider text, address text, credential_ref jsonb, share text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."mail_accounts";
  v_address text := lower(trim(connect_mail_account.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null or not coalesce(better_supabase.can('tenant', connect_mail_account.tenant, 'mail_sync.connect'), false) then
    raise exception 'not allowed to connect a mailbox' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if connect_mail_account.provider is null or connect_mail_account.provider !~ '^[a-z][a-z0-9-]{0,39}$' then
    raise exception 'provider is a lowercase name' using errcode = '22023', hint = 'MAIL_PROVIDER_INVALID';
  end if;
  if v_address is null or v_address !~ '^[^@[:space:]]+@[^@[:space:]]+$' then
    raise exception 'address is an email address' using errcode = '22023', hint = 'MAIL_ADDRESS_INVALID';
  end if;
  if coalesce(connect_mail_account.share, 'records') not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  if jsonb_typeof(connect_mail_account.credential_ref) is distinct from 'object' then
    raise exception 'credential_ref is a credential reference' using errcode = '22023', hint = 'MAIL_CREDENTIAL_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and connect_mail_account.credential_ref is not null and jsonb_typeof(connect_mail_account.credential_ref) <> 'null'
    and (jsonb_typeof(connect_mail_account.credential_ref -> 'tenant') is distinct from 'string' or (connect_mail_account.credential_ref ->> 'tenant') is distinct from (connect_mail_account.tenant)::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', connect_mail_account.tenant
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  insert into "better_supabase"."mail_accounts" as x ("tenant_id", "user_id", "provider", "address", "credential_ref", "share")
  values (connect_mail_account.tenant, auth.uid(), connect_mail_account.provider, v_address, connect_mail_account.credential_ref, coalesce(connect_mail_account.share, 'records'))
  on conflict ("tenant_id", "user_id", "address") do update set
    "provider" = excluded."provider",
    "credential_ref" = excluded."credential_ref",
    "share" = excluded."share",
    "status" = 'active',
    "sync_cursor" = case when x."provider" = excluded."provider" then x."sync_cursor" end,
    "last_error" = null,
    "updated_at" = now()
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."connect_mail_account"(uuid, text, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."connect_mail_account"(uuid, text, text, jsonb, text) to authenticated, service_role;

-- Changes who sees a mailbox's threads (share) and pauses or resumes its
-- sync; null leaves a setting as it is. Only the mailbox's member may.
create or replace function "better_supabase"."update_mail_account"(account uuid, share text, paused boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if update_mail_account.share is not null and update_mail_account.share not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  update "better_supabase"."mail_accounts" x set
    "share" = coalesce(update_mail_account.share, x."share"),
    "status" = case
      when update_mail_account.paused then 'paused'
      when update_mail_account.paused = false and x."status" = 'paused' then 'active'
      else x."status" end,
    "updated_at" = now()
  where x."id" = update_mail_account.account and x."user_id" = auth.uid() and x."status" <> 'disconnected'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."update_mail_account"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."update_mail_account"(uuid, text, boolean) to authenticated, service_role;

-- Stops syncing a mailbox. Its member or a member with mail.manage may.
-- purge deletes the mailbox with its threads and messages.
create or replace function "better_supabase"."disconnect_mail_account"(account uuid, purge boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."mail_accounts" x
  where x."id" = disconnect_mail_account.account
    and (x."user_id" = auth.uid() or coalesce(better_supabase.can('tenant', x."tenant_id", 'mail_sync.manage'), false));
  if v_row."id" is null then
    return false;
  end if;
  if coalesce(disconnect_mail_account.purge, false) then
    delete from "better_supabase"."mail_accounts" x where x."id" = v_row."id";
  else
    update "better_supabase"."mail_accounts" x set "status" = 'disconnected', "sync_cursor" = null, "updated_at" = now()
    where x."id" = v_row."id";
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."disconnect_mail_account"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."disconnect_mail_account"(uuid, boolean) to authenticated, service_role;

-- The caller's mailboxes in a tenant; with mail.manage, every member's.
create or replace function "better_supabase"."mail_accounts_of"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."mail_accounts" x
  where x."tenant_id" = mail_accounts_of.tenant
$$;
revoke execute on function "better_supabase"."mail_accounts_of"(uuid) from public, anon;
grant execute on function "better_supabase"."mail_accounts_of"(uuid) to authenticated, service_role;

-- One mailbox the caller can see, or null.
create or replace function "better_supabase"."get_mail_account"(account uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) from "better_supabase"."mail_accounts" x where x."id" = get_mail_account.account
$$;
revoke execute on function "better_supabase"."get_mail_account"(uuid) from public, anon;
grant execute on function "better_supabase"."get_mail_account"(uuid) to authenticated, service_role;

-- For the sync job: active mailboxes not synced within stale_after, the
-- longest waiting first, with their grant and cursor.
create or replace function "better_supabase"."due_mail_accounts"(max_count integer, stale_after interval)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(p) order by p."last_synced_at" nulls first, p."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."status" = 'active'
        and (x."last_synced_at" is null or x."last_synced_at" < now() - coalesce(due_mail_accounts.stale_after, interval '5 minutes'))
      order by x."last_synced_at" nulls first, x."id"
      limit least(greatest(coalesce(due_mail_accounts.max_count, 25), 1), 500)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."due_mail_accounts"(integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."due_mail_accounts"(integer, interval) to service_role;

-- For the sync job: marks a mailbox active, paused or failed with an error
-- (a failed one waits for its member to connect it again).
create or replace function "better_supabase"."set_mail_account_status"(account uuid, status text, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if set_mail_account_status.status not in ('active', 'paused', 'error') then
    raise exception 'status is active, paused or error' using errcode = '22023', hint = 'MAIL_STATUS_INVALID';
  end if;
  update "better_supabase"."mail_accounts" x set
    "status" = set_mail_account_status.status,
    "last_error" = left(set_mail_account_status.error, 1000),
    "last_synced_at" = now(),
    "updated_at" = now()
  where x."id" = set_mail_account_status.account and x."status" <> 'disconnected';
  return found;
end;
$$;
revoke execute on function "better_supabase"."set_mail_account_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."set_mail_account_status"(uuid, text, text) to service_role;

-- For the sync job: stores up to 500 provider messages on a mailbox,
-- links their threads to records and logs them, then saves the cursor the
-- next sync starts from. Returns { stored, threads }.
create or replace function "better_supabase"."ingest_mail"(account uuid, messages jsonb, next_cursor text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_item jsonb;
  v_stored jsonb;
  v_new jsonb := '[]'::jsonb;
  v_threads uuid[] := '{}';
  v_thread uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  select k."id" as id, k."tenant_id" as tenant, k."user_id" as owner into v_account
  from "better_supabase"."mail_accounts" k where k."id" = ingest_mail.account and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such connected mailbox' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(ingest_mail.messages, '[]')) <> 'array' then
    raise exception 'messages is a list' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if jsonb_array_length(coalesce(ingest_mail.messages, '[]')) > 500 then
    raise exception 'at most 500 messages per call' using errcode = '22023', hint = 'MAIL_BATCH_TOO_LARGE';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(ingest_mail.messages, '[]')) loop
    v_stored := "better_supabase"."store_mail_message"(v_account.id, v_item);
    if not ((v_stored ->> 'threadId')::uuid = any (v_threads)) then
      v_threads := v_threads || (v_stored ->> 'threadId')::uuid;
    end if;
    if (v_stored ->> 'created')::boolean then
      v_new := v_new || jsonb_build_array(v_stored || jsonb_build_object('fromAddress', lower(coalesce(v_item -> 'from' ->> 'address', v_item ->> 'from'))));
    end if;
  end loop;
  foreach v_thread in array v_threads loop
    null;
    null;
  end loop;
  for v_stored in select value from jsonb_array_elements(v_new) loop
    if v_stored ->> 'direction' = 'outbound' then
      null;
    else
      null;
    end if;
  end loop;
  update "better_supabase"."mail_accounts" x set
    "sync_cursor" = coalesce(ingest_mail.next_cursor, x."sync_cursor"),
    "last_synced_at" = now(),
    "status" = case when x."status" = 'error' then 'active' else x."status" end,
    "last_error" = null,
    "updated_at" = now()
  where x."id" = v_account.id;
  return jsonb_build_object('stored', jsonb_array_length(v_new), 'threads', coalesce(array_length(v_threads, 1), 0));
end;
$$;
revoke execute on function "better_supabase"."ingest_mail"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."ingest_mail"(uuid, jsonb, text) to service_role;

-- Records a message the caller sent from their mailbox through the provider
-- (the block's send does both), so it shows on the thread before the next
-- sync. The service role records for any mailbox, as a server-side sender
-- such as the sequences runner does. Returns the stored message.
create or replace function "better_supabase"."record_sent_mail"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_stored jsonb;
  v_thread uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select k."id" as id, k."tenant_id" as tenant, k."user_id" as owner into v_account
  from "better_supabase"."mail_accounts" k
  where k."id" = record_sent_mail.account and (k."user_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_account.tenant, 'mail_sync.send'), false) then
    raise exception 'not allowed to send mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  v_stored := "better_supabase"."store_mail_message"(v_account.id, coalesce(record_sent_mail.message, '{}'::jsonb) || '{"direction": "outbound"}'::jsonb);
  v_thread := (v_stored ->> 'threadId')::uuid;
  
  
  if (v_stored ->> 'created')::boolean then
    if jsonb_typeof(record_sent_mail.message -> 'trackedLinks') = 'array' then
      insert into "better_supabase"."mail_tracked_links" ("tenant_id", "message_id", "position", "url")
      select v_account.tenant, (v_stored ->> 'id')::uuid, (u.ord - 1)::integer, u.value #>> '{}'
      from jsonb_array_elements(record_sent_mail.message -> 'trackedLinks') with ordinality u (value, ord);
    end if;
    v_stored := v_stored || jsonb_build_object('fromAddress', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = v_account.id));
    null;
  end if;
  return (select to_jsonb(y) from "better_supabase"."mail_messages" y where y."id" = (v_stored ->> 'id')::uuid);
end;
$$;
revoke execute on function "better_supabase"."record_sent_mail"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."record_sent_mail"(uuid, jsonb) to authenticated, service_role;

-- Links a thread of the caller's mailbox to records ([{ type, id }]) by
-- hand, for senders no person matches, and logs it on them.
create or replace function "better_supabase"."link_mail_thread"(thread uuid, subjects jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_thread uuid := link_mail_thread.thread;
  v_tenant uuid;
  v_item jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant
  from "better_supabase"."mail_threads" x join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
  where x."id" = v_thread and k."user_id" = auth.uid();
  if v_tenant is null then
    raise exception 'no such thread in your mailbox' using errcode = 'P0002', hint = 'MAIL_THREAD_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(link_mail_thread.subjects, '[]')) <> 'array' then
    raise exception 'subjects must be a list of { type, id }' using errcode = '22023', hint = 'MAIL_SUBJECTS_INVALID';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(link_mail_thread.subjects, '[]')) loop
    if not false then
      raise exception 'a subject is unknown or not readable in this organization' using errcode = '42501', hint = 'MAIL_SUBJECT_FORBIDDEN';
    end if;
    insert into "better_supabase"."mail_thread_subjects" ("tenant_id", "thread_id", "subject_type", "subject_id", "source")
    values (v_tenant, v_thread, v_item ->> 'type', v_item ->> 'id', 'manual')
    on conflict ("thread_id", "subject_type", "subject_id") do update set "source" = 'manual';
  end loop;
  
  return (select to_jsonb(x) || jsonb_build_object('subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) from "better_supabase"."mail_threads" x where x."id" = v_thread);
end;
$$;
revoke execute on function "better_supabase"."link_mail_thread"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."link_mail_thread"(uuid, jsonb) to authenticated, service_role;

-- Removes a record from a thread of the caller's mailbox.
create or replace function "better_supabase"."unlink_mail_thread"(thread uuid, subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."mail_thread_subjects" s
  using "better_supabase"."mail_threads" x, "better_supabase"."mail_accounts" k
  where s."thread_id" = unlink_mail_thread.thread
    and s."subject_type" = unlink_mail_thread.subject_type and s."subject_id" = unlink_mail_thread.subject_id
    and x."id" = s."thread_id" and k."id" = x."account_id" and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."unlink_mail_thread"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."unlink_mail_thread"(uuid, text, text) to authenticated, service_role;

-- The threads the caller can see in a tenant as a keyset page, the latest
-- message first (ADR 1077). It runs as the caller. filters is { accountId
-- (a value or a list), subjectType and subjectId (the records a thread is
-- linked to), search (subject, snippet), sort (lastMessageAt, subject,
-- messageCount), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_mail_threads"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_threads.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 25), 1), 100);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('accountId') then
      raise exception 'facet is one of accountId' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'accountId' then (x."account_id"::text)::text end) as v
      from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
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
      select 1 from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'subject', 'messageCount') then
    raise exception 'sort is one of lastMessageAt, subject, messageCount' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (lower(coalesce(x."subject", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."subject", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."subject", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."subject", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."subject", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."subject", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."message_count" >= (v_after ->> 0)::integer
          and (
            (x."message_count" > (v_after ->> 0)::integer)
            or (x."message_count" = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."message_count" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."message_count", x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by x."message_count" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_mail_threads"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_mail_threads"(uuid, jsonb) to authenticated, service_role;

-- The caller's mailboxes in a tenant as a keyset page, by address; with
-- mail.manage, every member's (ADR 1077). It runs as the caller. filters is
-- { status, provider, share, userId (each a value or a list), search
-- (address), sort (address, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "better_supabase"."page_mail_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_accounts.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider', 'share') then
      raise exception 'facet is one of status, provider, share' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text when 'share' then (x."share")::text end) as v
      from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
      select 1 from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('address', 'createdAt') then
    raise exception 'sort is one of address, createdAt' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_mail_accounts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_mail_accounts"(uuid, jsonb) to authenticated, service_role;

-- A record's threads the caller can see, the latest message first. before
-- and before_id (the last thread's lastMessageAt and id) continue after the
-- last thread of the previous page.

create or replace function "better_supabase"."mail_threads_of"(subject_type text, subject_id text, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "better_supabase"."mail_threads" x
    join "better_supabase"."mail_thread_subjects" s on s."thread_id" = x."id"
    where s."subject_type" = mail_threads_of.subject_type and s."subject_id" = mail_threads_of.subject_id
      and (mail_threads_of.before is null or (x."last_message_at", x."id") < (mail_threads_of.before, coalesce(mail_threads_of.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(mail_threads_of.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "better_supabase"."mail_threads_of"(text, text, timestamptz, integer, uuid) from public, anon;
grant execute on function "better_supabase"."mail_threads_of"(text, text, timestamptz, integer, uuid) to authenticated, service_role;

-- The threads the caller can see in a tenant, or in one mailbox, the
-- latest message first; before and before_id page back as in mail_threads_of.

create or replace function "better_supabase"."list_mail_threads"(tenant uuid, account uuid, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "better_supabase"."mail_threads" x
    where x."tenant_id" = list_mail_threads.tenant
      and (list_mail_threads.account is null or x."account_id" = list_mail_threads.account)
      and (list_mail_threads.before is null or (x."last_message_at", x."id") < (list_mail_threads.before, coalesce(list_mail_threads.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(list_mail_threads.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "better_supabase"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) from public, anon;
grant execute on function "better_supabase"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) to authenticated, service_role;

-- A thread with its messages, oldest first; null when the caller can't see it.
create or replace function "better_supabase"."get_mail_thread"(thread uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) || jsonb_build_object('messages', coalesce((
    select jsonb_agg(to_jsonb(y) order by y."sent_at", y."id")
    from "better_supabase"."mail_messages" y where y."thread_id" = x."id"
  ), '[]'::jsonb))
  from "better_supabase"."mail_threads" x
  where x."id" = get_mail_thread.thread
$$;
revoke execute on function "better_supabase"."get_mail_thread"(uuid) from public, anon;
grant execute on function "better_supabase"."get_mail_thread"(uuid) to authenticated, service_role;

-- For the tracking route: records an open of the tracked message whose token
-- hashes to hash, or a click on its link at index link. Returns { messageId,
-- url } (url, the stored link, for a click), or null for an unknown token.
create or replace function "better_supabase"."track_mail"(hash text, kind text, link integer, user_agent text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_message record;
  v_url text;
  v_event uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role records tracking' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if track_mail.kind is null or track_mail.kind not in ('open', 'click') then
    raise exception 'kind is open or click' using errcode = '22023', hint = 'MAIL_TRACKING_INVALID';
  end if;
  select y."id" as id, y."tenant_id" as tenant, y."account_id" as account, y."thread_id" as thread,
    y."template_version_id" as template, y."opened_at" as opened, x."user_id" as owner
  into v_message
  from "better_supabase"."mail_messages" y join "better_supabase"."mail_accounts" x on x."id" = y."account_id"
  where y."tracking_hash" = lower(track_mail.hash) and y."direction" = 'outbound';
  if v_message.id is null then
    return null;
  end if;
  if track_mail.kind = 'click' then
    update "better_supabase"."mail_tracked_links" u set "click_count" = u."click_count" + 1
    where u."message_id" = v_message.id and u."position" = track_mail.link
    returning u."url" into v_url;
    if v_url is null then
      return null;
    end if;
  end if;
  insert into "better_supabase"."mail_tracking_events" ("tenant_id", "message_id", "kind", "position", "user_agent")
  values (v_message.tenant, v_message.id, track_mail.kind, case when track_mail.kind = 'click' then track_mail.link end, left(track_mail.user_agent, 300))
  returning "id" into v_event;
  update "better_supabase"."mail_messages" y set
    "opened_at" = coalesce(y."opened_at", now()),
    "open_count" = y."open_count" + case when track_mail.kind = 'open' then 1 else 0 end,
    "clicked_at" = case when track_mail.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
    "click_count" = y."click_count" + case when track_mail.kind = 'click' then 1 else 0 end
  where y."id" = v_message.id;
  if track_mail.kind = 'click' then
    null;
  elsif v_message.opened is null then
    null;
  end if;
  return jsonb_build_object('messageId', v_message.id, 'url', v_url);
end;
$$;
revoke execute on function "better_supabase"."track_mail"(text, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."track_mail"(text, text, integer, text) to service_role;

-- Per template version, how many messages members sent from shared
-- mailboxes since a time, and how many were opened, clicked and replied to.
create or replace function "better_supabase"."mail_template_stats"(tenant uuid, since timestamptz)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', mail_template_stats.tenant, 'mail_sync.read'), false) then
    raise exception 'not allowed to read mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('templateVersionId', p.template, 'sent', p.sent, 'opened', p.opened, 'clicked', p.clicked, 'replied', p.replied) order by p.sent desc, p.template), '[]'::jsonb)
    from (
      select y."template_version_id" as template, count(*) as sent, count(y."opened_at") as opened, count(y."clicked_at") as clicked,
        count(*) filter (where exists (
          select 1 from "better_supabase"."mail_messages" r
          where r."thread_id" = y."thread_id" and r."direction" = 'inbound' and r."sent_at" > y."sent_at"
        )) as replied
      from "better_supabase"."mail_messages" y join "better_supabase"."mail_accounts" x on x."id" = y."account_id"
      where y."tenant_id" = mail_template_stats.tenant and y."direction" = 'outbound'
        and y."template_version_id" is not null
        and (x."share" = 'records' or x."user_id" = auth.uid())
        and (mail_template_stats.since is null or y."sent_at" >= mail_template_stats.since)
      group by y."template_version_id"
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."mail_template_stats"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."mail_template_stats"(uuid, timestamptz) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."mail_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_threads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_threads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_threads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_threads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_messages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_messages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_messages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_messages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_tracked_links" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_tracked_links" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_tracked_links" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_tracked_links" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_tracking_events" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_tracking_events" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_tracking_events" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_tracking_events" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_thread_subjects" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_thread_subjects" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_thread_subjects" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_thread_subjects" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "mail_messages_tenant_idx" on "better_supabase"."mail_messages" ("tenant_id");
create index "mail_tracked_links_tenant_idx" on "better_supabase"."mail_tracked_links" ("tenant_id");
create index "mail_tracking_events_tenant_idx" on "better_supabase"."mail_tracking_events" ("tenant_id");
create index "mail_thread_subjects_tenant_idx" on "better_supabase"."mail_thread_subjects" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."mail_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."mail_threads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block-data mail-sync
-- @bsb-hash sha256:aab0799680301f4c069c433816d1bf08c74a3b113b05b9e2fe6c09f0263afe71
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mail-sync', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block mail-sync@3 managed
-- @bsb-hash sha256:befea94314d340eb4af39347f0f613642c33ad4b616a08be84fd29e2cdea10e5
-- Gmail, Outlook and other mailboxes synced per member through their own OAuth grant: threads and messages linked to the people and companies they involve, logged as email activities, and a record of the mail members send, with opens and clicks per message and per template version.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Gmail, Outlook and other mailboxes synced per member: threads and messages
-- linked to the people and companies they involve, logged as activities.
create table "better_supabase"."mail_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "provider" text not null constraint bsb_mail_accounts_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$'),
  "address" text not null constraint bsb_mail_accounts_address_check check ("address" = lower("address") and "address" ~ '^[^@[:space:]]+@[^@[:space:]]+$'),
  "credential_ref" jsonb not null constraint bsb_mail_accounts_credential_ref_check check (jsonb_typeof("credential_ref") = 'object'),
  "share" text not null default 'records' constraint bsb_mail_accounts_share_check check ("share" in ('records', 'private')),
  "status" text not null default 'active' constraint bsb_mail_accounts_status_check check ("status" in ('active', 'paused', 'error', 'disconnected')),
  "sync_cursor" text,
  "last_synced_at" timestamptz,
  "last_error" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "user_id", "address")
);
create index mail_accounts_user_idx on "better_supabase"."mail_accounts" ("user_id");
create index mail_accounts_due_idx on "better_supabase"."mail_accounts" ("last_synced_at" nulls first) where "status" = 'active';
alter table "better_supabase"."mail_accounts" enable row level security;
revoke all on "better_supabase"."mail_accounts" from public, anon, authenticated;
grant select on "better_supabase"."mail_accounts" to authenticated;
grant all on "better_supabase"."mail_accounts" to service_role;
create table "better_supabase"."mail_threads" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null references "better_supabase"."mail_accounts" ("id") on delete cascade,
  "external_id" text not null,
  "subject" text,
  "snippet" text,
  "last_message_at" timestamptz,
  "message_count" integer not null default 0,
  "activity_id" uuid references "better_supabase"."activities" ("id") on delete set null,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("account_id", "external_id")
);
create index mail_threads_tenant_recent_idx on "better_supabase"."mail_threads" ("tenant_id", "last_message_at" desc, "id" desc);
create index mail_threads_activity_idx on "better_supabase"."mail_threads" ("activity_id") where "activity_id" is not null;
alter table "better_supabase"."mail_threads" enable row level security;
revoke all on "better_supabase"."mail_threads" from public, anon, authenticated;
grant select on "better_supabase"."mail_threads" to authenticated;
grant all on "better_supabase"."mail_threads" to service_role;
create table "better_supabase"."mail_messages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null references "better_supabase"."mail_accounts" ("id") on delete cascade,
  "thread_id" uuid not null references "better_supabase"."mail_threads" ("id") on delete cascade,
  "external_id" text not null,
  "rfc_message_id" text,
  "direction" text not null constraint bsb_mail_messages_direction_check check ("direction" in ('inbound', 'outbound')),
  "from_address" text,
  "from_name" text,
  "to_addresses" text[] not null default '{}',
  "cc_addresses" text[] not null default '{}',
  "subject" text,
  "snippet" text,
  "body_text" text,
  "body_html" text,
  "sent_at" timestamptz not null,
  "template_version_id" uuid,
  "tracking_hash" text constraint bsb_mail_messages_tracking_hash_check check ("tracking_hash" ~ '^[0-9a-f]{64}$'),
  "opened_at" timestamptz,
  "open_count" integer not null default 0,
  "clicked_at" timestamptz,
  "click_count" integer not null default 0,
  "created_at" timestamptz not null default now(),
  unique ("account_id", "external_id")
);
create index mail_messages_thread_idx on "better_supabase"."mail_messages" ("thread_id", "sent_at");
create index mail_messages_rfc_idx on "better_supabase"."mail_messages" ("account_id", "rfc_message_id") where "rfc_message_id" is not null;
create unique index mail_messages_tracking_idx on "better_supabase"."mail_messages" ("tracking_hash") where "tracking_hash" is not null;
create index mail_messages_template_idx on "better_supabase"."mail_messages" ("tenant_id", "template_version_id") where "template_version_id" is not null;
alter table "better_supabase"."mail_messages" enable row level security;
revoke all on "better_supabase"."mail_messages" from public, anon, authenticated;
grant select on "better_supabase"."mail_messages" to authenticated;
grant all on "better_supabase"."mail_messages" to service_role;
create table "better_supabase"."mail_tracked_links" (
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."mail_messages" ("id") on delete cascade,
  "position" integer not null constraint bsb_mail_tracked_links_position_check check ("position" >= 0),
  "url" text not null constraint bsb_mail_tracked_links_url_check check ("url" ~* '^https?://' and length("url") <= 2048),
  "click_count" integer not null default 0,
  "created_at" timestamptz not null default now(),
  primary key ("message_id", "position")
);
alter table "better_supabase"."mail_tracked_links" enable row level security;
revoke all on "better_supabase"."mail_tracked_links" from public, anon, authenticated;
grant select on "better_supabase"."mail_tracked_links" to authenticated;
grant all on "better_supabase"."mail_tracked_links" to service_role;
create table "better_supabase"."mail_tracking_events" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."mail_messages" ("id") on delete cascade,
  "kind" text not null constraint bsb_mail_tracking_events_kind_check check ("kind" in ('open', 'click')),
  "position" integer,
  "user_agent" text constraint bsb_mail_tracking_events_user_agent_check check (length("user_agent") <= 300),
  "occurred_at" timestamptz not null default now()
);
create index mail_tracking_events_message_idx on "better_supabase"."mail_tracking_events" ("message_id", "occurred_at");
alter table "better_supabase"."mail_tracking_events" enable row level security;
revoke all on "better_supabase"."mail_tracking_events" from public, anon, authenticated;
grant select on "better_supabase"."mail_tracking_events" to authenticated;
grant all on "better_supabase"."mail_tracking_events" to service_role;
create table "better_supabase"."mail_thread_subjects" (
  "tenant_id" uuid not null,
  "thread_id" uuid not null references "better_supabase"."mail_threads" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "source" text not null default 'match' constraint bsb_mail_thread_subjects_source_check check ("source" in ('match', 'manual')),
  "created_at" timestamptz not null default now(),
  primary key ("thread_id", "subject_type", "subject_id")
);
create index mail_thread_subjects_subject_idx on "better_supabase"."mail_thread_subjects" ("subject_type", "subject_id");
alter table "better_supabase"."mail_thread_subjects" enable row level security;
revoke all on "better_supabase"."mail_thread_subjects" from public, anon, authenticated;
grant select on "better_supabase"."mail_thread_subjects" to authenticated;
grant all on "better_supabase"."mail_thread_subjects" to service_role;

-- Whether the caller may read a thread: its mailbox is theirs, or the mailbox
-- shares with records and the caller can read one of the thread's records.
create or replace function "better_supabase"."mail_thread_visible"(thread uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."mail_threads" x
    join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
    where x."id" = $1
      and (k."user_id" = auth.uid() or (
        k."share" = 'records'
        and coalesce(better_supabase.can('tenant', x."tenant_id", 'mail_sync.read'), false)
        and exists (
          select 1 from "better_supabase"."mail_thread_subjects" s
          where s."thread_id" = x."id"
            and "better_supabase"."can_subject"(s."subject_type", s."subject_id", 'read')
        )
      ))
  )
$$;
revoke execute on function "better_supabase"."mail_thread_visible"(uuid) from public, anon;
grant execute on function "better_supabase"."mail_thread_visible"(uuid) to authenticated, service_role;

create policy bsb_mail_accounts_read on "better_supabase"."mail_accounts"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))));
create policy bsb_mail_threads_read on "better_supabase"."mail_threads"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("id"));
create policy bsb_mail_messages_read on "better_supabase"."mail_messages"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("thread_id"));
create policy bsb_mail_thread_subjects_read on "better_supabase"."mail_thread_subjects"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("thread_id"));
create policy bsb_mail_tracked_links_read on "better_supabase"."mail_tracked_links"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")));
create policy bsb_mail_tracking_events_read on "better_supabase"."mail_tracking_events"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")));

alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_from_lower"
  check ("from_address" = lower("from_address"));
alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_to_lower"
  check ("to_addresses"::text = lower("to_addresses"::text));
alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_cc_lower"
  check ("cc_addresses"::text = lower("cc_addresses"::text));

-- Stores a message on its account: message is { externalId, threadId,
-- messageId, direction, from: { address, name }, to, cc, subject, snippet,
-- text, html, sentAt, templateVersionId, trackingHash }. Returns { id, threadId, created, direction }.
create or replace function "better_supabase"."store_mail_message"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account record;
  v_external text := nullif(trim(store_mail_message.message ->> 'externalId'), '');
  v_thread_ref text := coalesce(nullif(trim(store_mail_message.message ->> 'threadId'), ''), nullif(trim(store_mail_message.message ->> 'externalId'), ''));
  v_rfc text := nullif(trim(store_mail_message.message ->> 'messageId'), '');
  v_from text := lower(coalesce(nullif(trim(store_mail_message.message -> 'from' ->> 'address'), ''), case when jsonb_typeof(store_mail_message.message -> 'from') = 'string' then nullif(trim(store_mail_message.message ->> 'from'), '') end));
  v_direction text := nullif(trim(store_mail_message.message ->> 'direction'), '');
  v_template text := nullif(trim(store_mail_message.message ->> 'templateVersionId'), '');
  v_hash text := lower(nullif(trim(store_mail_message.message ->> 'trackingHash'), ''));
  v_sent timestamptz;
  v_thread uuid;
  v_id uuid;
begin
  select k."id" as id, k."tenant_id" as tenant, k."address" as address into v_account
  from "better_supabase"."mail_accounts" k where k."id" = store_mail_message.account;
  if jsonb_typeof(store_mail_message.message) <> 'object' or v_external is null or nullif(trim(store_mail_message.message ->> 'sentAt'), '') is null then
    raise exception 'a message needs an externalId and a sentAt' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if v_template is not null and v_template !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'templateVersionId is a uuid' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  v_sent := (nullif(trim(store_mail_message.message ->> 'sentAt'), ''))::timestamptz;
  v_direction := coalesce(v_direction, case when v_from = v_account.address then 'outbound' else 'inbound' end);
  if v_direction not in ('inbound', 'outbound') then
    raise exception 'direction is inbound or outbound' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  insert into "better_supabase"."mail_threads" ("tenant_id", "account_id", "external_id")
  values (v_account.tenant, v_account.id, v_thread_ref)
  on conflict ("account_id", "external_id") do update set "updated_at" = now()
  returning "id" into v_thread;
  select y."id" into v_id from "better_supabase"."mail_messages" y
  where y."account_id" = v_account.id
    and (y."external_id" = v_external or (v_rfc is not null and y."rfc_message_id" = v_rfc))
  order by y."external_id" = v_external desc
  limit 1;
  if v_id is not null then
    update "better_supabase"."mail_messages" y set "external_id" = v_external, "rfc_message_id" = coalesce(v_rfc, y."rfc_message_id")
    where y."id" = v_id
      and not exists (select 1 from "better_supabase"."mail_messages" z where z."account_id" = v_account.id and z."external_id" = v_external and z."id" <> v_id);
    return jsonb_build_object('id', v_id, 'threadId', (select y."thread_id" from "better_supabase"."mail_messages" y where y."id" = v_id), 'created', false, 'direction', v_direction);
  end if;
  insert into "better_supabase"."mail_messages" ("tenant_id", "account_id", "thread_id", "external_id", "rfc_message_id", "direction",
    "from_address", "from_name", "to_addresses", "cc_addresses", "subject", "snippet", "body_text", "body_html", "sent_at",
    "template_version_id", "tracking_hash")
  values (v_account.tenant, v_account.id, v_thread, v_external, v_rfc, v_direction,
    v_from, nullif(trim(store_mail_message.message -> 'from' ->> 'name'), ''), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'to') = 'array' then store_mail_message.message -> 'to' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'cc') = 'array' then store_mail_message.message -> 'cc' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'),
    nullif(trim(store_mail_message.message ->> 'subject'), ''), left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500), store_mail_message.message ->> 'text', store_mail_message.message ->> 'html', v_sent,
    v_template::uuid, case when v_direction = 'outbound' then v_hash end)
  returning "id" into v_id;
  update "better_supabase"."mail_threads" x set
    "subject" = coalesce(x."subject", nullif(trim(store_mail_message.message ->> 'subject'), '')),
    "snippet" = case when x."last_message_at" is null or v_sent >= x."last_message_at" then left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500) else x."snippet" end,
    "last_message_at" = greatest(x."last_message_at", v_sent),
    "message_count" = x."message_count" + 1,
    "updated_at" = now()
  where x."id" = v_thread;
  return jsonb_build_object('id', v_id, 'threadId', v_thread, 'created', true, 'direction', v_direction);
end;
$$;
revoke execute on function "better_supabase"."store_mail_message"(uuid, jsonb) from public, anon, authenticated;

-- Links a thread to the parties its addresses name; manual links stay.
create or replace function "better_supabase"."match_mail_thread"(thread uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_thread uuid := match_mail_thread.thread;
  v_tenant uuid;
  v_own text;
  v_addresses text[];
begin
  select x."tenant_id", k."address" into v_tenant, v_own
  from "better_supabase"."mail_threads" x join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
  where x."id" = v_thread;
  select coalesce(array_agg(distinct v.address), '{}') into v_addresses
  from "better_supabase"."mail_messages" y
  cross join lateral unnest(array[y."from_address"] || y."to_addresses" || y."cc_addresses") as v(address)
  where y."thread_id" = v_thread and v.address is not null and v.address <> v_own;
  insert into "better_supabase"."mail_thread_subjects" ("tenant_id", "thread_id", "subject_type", "subject_id")
  select v_tenant, v_thread, 'person', p."id"::text
  from "better_supabase"."people" p
  where p."tenant_id" = v_tenant and p."archived_at" is null
    and lower(p."email") = any (v_addresses)
  on conflict do nothing;
  insert into "better_supabase"."mail_thread_subjects" ("tenant_id", "thread_id", "subject_type", "subject_id")
  select v_tenant, v_thread, 'company', cp."company_id"::text
  from "better_supabase"."company_people" cp
  join "better_supabase"."people" p on p."id" = cp."person_id"
  where p."tenant_id" = v_tenant and p."archived_at" is null
    and lower(p."email") = any (v_addresses)
  on conflict do nothing;
  insert into "better_supabase"."mail_thread_subjects" ("tenant_id", "thread_id", "subject_type", "subject_id")
  select v_tenant, v_thread, 'company', c."id"::text
  from "better_supabase"."companies" c
  where c."tenant_id" = v_tenant and c."archived_at" is null
    and c."domain" is not null
    and lower(c."domain") = any (select split_part(x, '@', 2) from unnest(v_addresses) x)
  on conflict do nothing;
end;
$$;
revoke execute on function "better_supabase"."match_mail_thread"(uuid) from public, anon, authenticated;

-- Logs or updates the thread's activity; private mailboxes log none.
create or replace function "better_supabase"."log_mail_thread"(thread uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row record;
  v_subjects jsonb;
  v_result jsonb;
  v_claims text;
begin
  select x."id" as id, x."tenant_id" as tenant, x."subject" as subject, x."snippet" as snippet,
    x."last_message_at" as at, k."user_id" as owner, k."share" as share
  into v_row
  from "better_supabase"."mail_threads" x join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
  where x."id" = log_mail_thread.thread;
  if v_row.id is null or v_row.share <> 'records' then
    return;
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id"), '[]'::jsonb)
  into v_subjects
  from "better_supabase"."mail_thread_subjects" s where s."thread_id" = v_row.id;
  if jsonb_array_length(v_subjects) = 0 then
    return;
  end if;
  v_claims := current_setting('request.jwt.claims', true);
  perform set_config('request.jwt.claims', '{"role": "service_role"}', true);
  v_result := "better_supabase"."log_activity"(v_row.tenant, jsonb_build_object(
    'type', 'email',
    'title', coalesce(nullif(trim(v_row.subject), ''), '(no subject)'),
    'body', v_row.snippet,
    'ownerId', v_row.owner,
    'doneAt', v_row.at,
    'externalRef', 'mail:' || v_row.id::text
  ), v_subjects);
  perform set_config('request.jwt.claims', coalesce(v_claims, ''), true);
  update "better_supabase"."mail_threads" x set "activity_id" = (v_result ->> 'id')::uuid
  where x."id" = v_row.id;
end;
$$;
revoke execute on function "better_supabase"."log_mail_thread"(uuid) from public, anon, authenticated;

-- Connects the caller's mailbox: credential_ref names the OAuth grant the
-- app stored for them. share is records (members who can read a linked
-- record see its threads) or private. Connecting again updates the grant.
create or replace function "better_supabase"."connect_mail_account"(tenant uuid, provider text, address text, credential_ref jsonb, share text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."mail_accounts";
  v_address text := lower(trim(connect_mail_account.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null or not coalesce(better_supabase.can('tenant', connect_mail_account.tenant, 'mail_sync.connect'), false) then
    raise exception 'not allowed to connect a mailbox' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if connect_mail_account.provider is null or connect_mail_account.provider !~ '^[a-z][a-z0-9-]{0,39}$' then
    raise exception 'provider is a lowercase name' using errcode = '22023', hint = 'MAIL_PROVIDER_INVALID';
  end if;
  if v_address is null or v_address !~ '^[^@[:space:]]+@[^@[:space:]]+$' then
    raise exception 'address is an email address' using errcode = '22023', hint = 'MAIL_ADDRESS_INVALID';
  end if;
  if coalesce(connect_mail_account.share, 'records') not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  if jsonb_typeof(connect_mail_account.credential_ref) is distinct from 'object' then
    raise exception 'credential_ref is a credential reference' using errcode = '22023', hint = 'MAIL_CREDENTIAL_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and connect_mail_account.credential_ref is not null and jsonb_typeof(connect_mail_account.credential_ref) <> 'null'
    and (jsonb_typeof(connect_mail_account.credential_ref -> 'tenant') is distinct from 'string' or (connect_mail_account.credential_ref ->> 'tenant') is distinct from (connect_mail_account.tenant)::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', connect_mail_account.tenant
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  insert into "better_supabase"."mail_accounts" as x ("tenant_id", "user_id", "provider", "address", "credential_ref", "share")
  values (connect_mail_account.tenant, auth.uid(), connect_mail_account.provider, v_address, connect_mail_account.credential_ref, coalesce(connect_mail_account.share, 'records'))
  on conflict ("tenant_id", "user_id", "address") do update set
    "provider" = excluded."provider",
    "credential_ref" = excluded."credential_ref",
    "share" = excluded."share",
    "status" = 'active',
    "sync_cursor" = case when x."provider" = excluded."provider" then x."sync_cursor" end,
    "last_error" = null,
    "updated_at" = now()
  returning * into v_row;
  perform "better_supabase".emit_event(
    'mail_account.connected',
    jsonb_build_object('organizationId', v_row."tenant_id", 'accountId', v_row."id", 'userId', v_row."user_id", 'provider', v_row."provider", 'address', v_row."address"),
    'mail-accounts/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/mail-sync'
  );
  perform better_supabase.audit_event(
    event_type => 'mail_account.connected',
    category => 'integration',
    target_type => 'mail_account',
    record_id => v_row."id"::text,
    target_label => v_row."address",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'accountId', v_row."id", 'userId', v_row."user_id", 'provider', v_row."provider", 'address', v_row."address")
  );
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."connect_mail_account"(uuid, text, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."connect_mail_account"(uuid, text, text, jsonb, text) to authenticated, service_role;

-- Changes who sees a mailbox's threads (share) and pauses or resumes its
-- sync; null leaves a setting as it is. Only the mailbox's member may.
create or replace function "better_supabase"."update_mail_account"(account uuid, share text, paused boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if update_mail_account.share is not null and update_mail_account.share not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  update "better_supabase"."mail_accounts" x set
    "share" = coalesce(update_mail_account.share, x."share"),
    "status" = case
      when update_mail_account.paused then 'paused'
      when update_mail_account.paused = false and x."status" = 'paused' then 'active'
      else x."status" end,
    "updated_at" = now()
  where x."id" = update_mail_account.account and x."user_id" = auth.uid() and x."status" <> 'disconnected'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."update_mail_account"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."update_mail_account"(uuid, text, boolean) to authenticated, service_role;

-- Stops syncing a mailbox. Its member or a member with mail.manage may.
-- purge deletes the mailbox with its threads and messages.
create or replace function "better_supabase"."disconnect_mail_account"(account uuid, purge boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."mail_accounts" x
  where x."id" = disconnect_mail_account.account
    and (x."user_id" = auth.uid() or coalesce(better_supabase.can('tenant', x."tenant_id", 'mail_sync.manage'), false));
  if v_row."id" is null then
    return false;
  end if;
  if coalesce(disconnect_mail_account.purge, false) then
    delete from "better_supabase"."mail_accounts" x where x."id" = v_row."id";
  else
    update "better_supabase"."mail_accounts" x set "status" = 'disconnected', "sync_cursor" = null, "updated_at" = now()
    where x."id" = v_row."id";
  end if;
  perform "better_supabase".emit_event(
    'mail_account.disconnected',
    jsonb_build_object('organizationId', v_row."tenant_id", 'accountId', v_row."id", 'userId', v_row."user_id", 'provider', v_row."provider", 'address', v_row."address"),
    'mail-accounts/' || v_row."id"::text,
    (v_row."tenant_id"::text)::text,
    null,
    'better-supabase/mail-sync'
  );
  perform better_supabase.audit_event(
    event_type => 'mail_account.disconnected',
    category => 'integration',
    target_type => 'mail_account',
    record_id => v_row."id"::text,
    target_label => v_row."address",
    tenant => (v_row."tenant_id"::text)::uuid,
    metadata => jsonb_build_object('organizationId', v_row."tenant_id", 'accountId', v_row."id", 'userId', v_row."user_id", 'provider', v_row."provider", 'address', v_row."address")
  );
  return true;
end;
$$;
revoke execute on function "better_supabase"."disconnect_mail_account"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."disconnect_mail_account"(uuid, boolean) to authenticated, service_role;

-- The caller's mailboxes in a tenant; with mail.manage, every member's.
create or replace function "better_supabase"."mail_accounts_of"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."mail_accounts" x
  where x."tenant_id" = mail_accounts_of.tenant
$$;
revoke execute on function "better_supabase"."mail_accounts_of"(uuid) from public, anon;
grant execute on function "better_supabase"."mail_accounts_of"(uuid) to authenticated, service_role;

-- One mailbox the caller can see, or null.
create or replace function "better_supabase"."get_mail_account"(account uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) from "better_supabase"."mail_accounts" x where x."id" = get_mail_account.account
$$;
revoke execute on function "better_supabase"."get_mail_account"(uuid) from public, anon;
grant execute on function "better_supabase"."get_mail_account"(uuid) to authenticated, service_role;

-- For the sync job: active mailboxes not synced within stale_after, the
-- longest waiting first, with their grant and cursor.
create or replace function "better_supabase"."due_mail_accounts"(max_count integer, stale_after interval)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(p) order by p."last_synced_at" nulls first, p."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."status" = 'active'
        and (x."last_synced_at" is null or x."last_synced_at" < now() - coalesce(due_mail_accounts.stale_after, interval '5 minutes'))
      order by x."last_synced_at" nulls first, x."id"
      limit least(greatest(coalesce(due_mail_accounts.max_count, 25), 1), 500)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."due_mail_accounts"(integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."due_mail_accounts"(integer, interval) to service_role;

-- For the sync job: marks a mailbox active, paused or failed with an error
-- (a failed one waits for its member to connect it again).
create or replace function "better_supabase"."set_mail_account_status"(account uuid, status text, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if set_mail_account_status.status not in ('active', 'paused', 'error') then
    raise exception 'status is active, paused or error' using errcode = '22023', hint = 'MAIL_STATUS_INVALID';
  end if;
  update "better_supabase"."mail_accounts" x set
    "status" = set_mail_account_status.status,
    "last_error" = left(set_mail_account_status.error, 1000),
    "last_synced_at" = now(),
    "updated_at" = now()
  where x."id" = set_mail_account_status.account and x."status" <> 'disconnected';
  return found;
end;
$$;
revoke execute on function "better_supabase"."set_mail_account_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."set_mail_account_status"(uuid, text, text) to service_role;

-- For the sync job: stores up to 500 provider messages on a mailbox,
-- links their threads to records and logs them, then saves the cursor the
-- next sync starts from. Returns { stored, threads }.
create or replace function "better_supabase"."ingest_mail"(account uuid, messages jsonb, next_cursor text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_item jsonb;
  v_stored jsonb;
  v_new jsonb := '[]'::jsonb;
  v_threads uuid[] := '{}';
  v_thread uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  select k."id" as id, k."tenant_id" as tenant, k."user_id" as owner into v_account
  from "better_supabase"."mail_accounts" k where k."id" = ingest_mail.account and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such connected mailbox' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(ingest_mail.messages, '[]')) <> 'array' then
    raise exception 'messages is a list' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if jsonb_array_length(coalesce(ingest_mail.messages, '[]')) > 500 then
    raise exception 'at most 500 messages per call' using errcode = '22023', hint = 'MAIL_BATCH_TOO_LARGE';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(ingest_mail.messages, '[]')) loop
    v_stored := "better_supabase"."store_mail_message"(v_account.id, v_item);
    if not ((v_stored ->> 'threadId')::uuid = any (v_threads)) then
      v_threads := v_threads || (v_stored ->> 'threadId')::uuid;
    end if;
    if (v_stored ->> 'created')::boolean then
      v_new := v_new || jsonb_build_array(v_stored || jsonb_build_object('fromAddress', lower(coalesce(v_item -> 'from' ->> 'address', v_item ->> 'from'))));
    end if;
  end loop;
  foreach v_thread in array v_threads loop
    perform "better_supabase"."match_mail_thread"(v_thread);
    perform "better_supabase"."log_mail_thread"(v_thread);
  end loop;
  for v_stored in select value from jsonb_array_elements(v_new) loop
    if v_stored ->> 'direction' = 'outbound' then
      perform "better_supabase".emit_event(
    'mail_message.sent',
    jsonb_build_object('organizationId', v_account.tenant, 'accountId', v_account.id, 'userId', v_account.owner, 'threadId', v_stored ->> 'threadId', 'messageId', v_stored ->> 'id', 'direction', v_stored ->> 'direction', 'fromAddress', v_stored ->> 'fromAddress', 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = (v_stored ->> 'threadId')::uuid), '[]'::jsonb)),
    'mail-messages/' || (v_stored ->> 'id'),
    (v_account.tenant::text)::text,
    'mail_message:' || (v_stored ->> 'id'),
    'better-supabase/mail-sync'
  );
    else
      perform "better_supabase".emit_event(
    'mail_message.received',
    jsonb_build_object('organizationId', v_account.tenant, 'accountId', v_account.id, 'userId', v_account.owner, 'threadId', v_stored ->> 'threadId', 'messageId', v_stored ->> 'id', 'direction', v_stored ->> 'direction', 'fromAddress', v_stored ->> 'fromAddress', 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = (v_stored ->> 'threadId')::uuid), '[]'::jsonb)),
    'mail-messages/' || (v_stored ->> 'id'),
    (v_account.tenant::text)::text,
    'mail_message:' || (v_stored ->> 'id'),
    'better-supabase/mail-sync'
  );
    end if;
  end loop;
  update "better_supabase"."mail_accounts" x set
    "sync_cursor" = coalesce(ingest_mail.next_cursor, x."sync_cursor"),
    "last_synced_at" = now(),
    "status" = case when x."status" = 'error' then 'active' else x."status" end,
    "last_error" = null,
    "updated_at" = now()
  where x."id" = v_account.id;
  return jsonb_build_object('stored', jsonb_array_length(v_new), 'threads', coalesce(array_length(v_threads, 1), 0));
end;
$$;
revoke execute on function "better_supabase"."ingest_mail"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."ingest_mail"(uuid, jsonb, text) to service_role;

-- Records a message the caller sent from their mailbox through the provider
-- (the block's send does both), so it shows on the thread before the next
-- sync. The service role records for any mailbox, as a server-side sender
-- such as the sequences runner does. Returns the stored message.
create or replace function "better_supabase"."record_sent_mail"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_stored jsonb;
  v_thread uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select k."id" as id, k."tenant_id" as tenant, k."user_id" as owner into v_account
  from "better_supabase"."mail_accounts" k
  where k."id" = record_sent_mail.account and (k."user_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_account.tenant, 'mail_sync.send'), false) then
    raise exception 'not allowed to send mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  v_stored := "better_supabase"."store_mail_message"(v_account.id, coalesce(record_sent_mail.message, '{}'::jsonb) || '{"direction": "outbound"}'::jsonb);
  v_thread := (v_stored ->> 'threadId')::uuid;
  perform "better_supabase"."match_mail_thread"(v_thread);
  perform "better_supabase"."log_mail_thread"(v_thread);
  if (v_stored ->> 'created')::boolean then
    if jsonb_typeof(record_sent_mail.message -> 'trackedLinks') = 'array' then
      insert into "better_supabase"."mail_tracked_links" ("tenant_id", "message_id", "position", "url")
      select v_account.tenant, (v_stored ->> 'id')::uuid, (u.ord - 1)::integer, u.value #>> '{}'
      from jsonb_array_elements(record_sent_mail.message -> 'trackedLinks') with ordinality u (value, ord);
    end if;
    v_stored := v_stored || jsonb_build_object('fromAddress', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = v_account.id));
    perform "better_supabase".emit_event(
    'mail_message.sent',
    jsonb_build_object('organizationId', v_account.tenant, 'accountId', v_account.id, 'userId', v_account.owner, 'threadId', v_stored ->> 'threadId', 'messageId', v_stored ->> 'id', 'direction', v_stored ->> 'direction', 'fromAddress', v_stored ->> 'fromAddress', 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = (v_stored ->> 'threadId')::uuid), '[]'::jsonb)),
    'mail-messages/' || (v_stored ->> 'id'),
    (v_account.tenant::text)::text,
    'mail_message:' || (v_stored ->> 'id'),
    'better-supabase/mail-sync'
  );
  end if;
  return (select to_jsonb(y) from "better_supabase"."mail_messages" y where y."id" = (v_stored ->> 'id')::uuid);
end;
$$;
revoke execute on function "better_supabase"."record_sent_mail"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."record_sent_mail"(uuid, jsonb) to authenticated, service_role;

-- Links a thread of the caller's mailbox to records ([{ type, id }]) by
-- hand, for senders no person matches, and logs it on them.
create or replace function "better_supabase"."link_mail_thread"(thread uuid, subjects jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_thread uuid := link_mail_thread.thread;
  v_tenant uuid;
  v_item jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant
  from "better_supabase"."mail_threads" x join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
  where x."id" = v_thread and k."user_id" = auth.uid();
  if v_tenant is null then
    raise exception 'no such thread in your mailbox' using errcode = 'P0002', hint = 'MAIL_THREAD_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(link_mail_thread.subjects, '[]')) <> 'array' then
    raise exception 'subjects must be a list of { type, id }' using errcode = '22023', hint = 'MAIL_SUBJECTS_INVALID';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(link_mail_thread.subjects, '[]')) loop
    if not false then
      raise exception 'a subject is unknown or not readable in this organization' using errcode = '42501', hint = 'MAIL_SUBJECT_FORBIDDEN';
    end if;
    insert into "better_supabase"."mail_thread_subjects" ("tenant_id", "thread_id", "subject_type", "subject_id", "source")
    values (v_tenant, v_thread, v_item ->> 'type', v_item ->> 'id', 'manual')
    on conflict ("thread_id", "subject_type", "subject_id") do update set "source" = 'manual';
  end loop;
  perform "better_supabase"."log_mail_thread"(v_thread);
  return (select to_jsonb(x) || jsonb_build_object('subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) from "better_supabase"."mail_threads" x where x."id" = v_thread);
end;
$$;
revoke execute on function "better_supabase"."link_mail_thread"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."link_mail_thread"(uuid, jsonb) to authenticated, service_role;

-- Removes a record from a thread of the caller's mailbox.
create or replace function "better_supabase"."unlink_mail_thread"(thread uuid, subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."mail_thread_subjects" s
  using "better_supabase"."mail_threads" x, "better_supabase"."mail_accounts" k
  where s."thread_id" = unlink_mail_thread.thread
    and s."subject_type" = unlink_mail_thread.subject_type and s."subject_id" = unlink_mail_thread.subject_id
    and x."id" = s."thread_id" and k."id" = x."account_id" and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."unlink_mail_thread"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."unlink_mail_thread"(uuid, text, text) to authenticated, service_role;

-- The threads the caller can see in a tenant as a keyset page, the latest
-- message first (ADR 1077). It runs as the caller. filters is { accountId
-- (a value or a list), subjectType and subjectId (the records a thread is
-- linked to), search (subject, snippet), sort (lastMessageAt, subject,
-- messageCount), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_mail_threads"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_threads.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 25), 1), 100);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('accountId') then
      raise exception 'facet is one of accountId' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'accountId' then (x."account_id"::text)::text end) as v
      from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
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
      select 1 from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'subject', 'messageCount') then
    raise exception 'sort is one of lastMessageAt, subject, messageCount' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (lower(coalesce(x."subject", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."subject", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."subject", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."subject", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."subject", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."subject", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."message_count" >= (v_after ->> 0)::integer
          and (
            (x."message_count" > (v_after ->> 0)::integer)
            or (x."message_count" = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."message_count" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."message_count", x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by x."message_count" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_mail_threads"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_mail_threads"(uuid, jsonb) to authenticated, service_role;

-- The caller's mailboxes in a tenant as a keyset page, by address; with
-- mail.manage, every member's (ADR 1077). It runs as the caller. filters is
-- { status, provider, share, userId (each a value or a list), search
-- (address), sort (address, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "better_supabase"."page_mail_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_accounts.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider', 'share') then
      raise exception 'facet is one of status, provider, share' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text when 'share' then (x."share")::text end) as v
      from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
      select 1 from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('address', 'createdAt') then
    raise exception 'sort is one of address, createdAt' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_mail_accounts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_mail_accounts"(uuid, jsonb) to authenticated, service_role;

-- A record's threads the caller can see, the latest message first. before
-- and before_id (the last thread's lastMessageAt and id) continue after the
-- last thread of the previous page.

create or replace function "better_supabase"."mail_threads_of"(subject_type text, subject_id text, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "better_supabase"."mail_threads" x
    join "better_supabase"."mail_thread_subjects" s on s."thread_id" = x."id"
    where s."subject_type" = mail_threads_of.subject_type and s."subject_id" = mail_threads_of.subject_id
      and (mail_threads_of.before is null or (x."last_message_at", x."id") < (mail_threads_of.before, coalesce(mail_threads_of.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(mail_threads_of.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "better_supabase"."mail_threads_of"(text, text, timestamptz, integer, uuid) from public, anon;
grant execute on function "better_supabase"."mail_threads_of"(text, text, timestamptz, integer, uuid) to authenticated, service_role;

-- The threads the caller can see in a tenant, or in one mailbox, the
-- latest message first; before and before_id page back as in mail_threads_of.

create or replace function "better_supabase"."list_mail_threads"(tenant uuid, account uuid, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "better_supabase"."mail_threads" x
    where x."tenant_id" = list_mail_threads.tenant
      and (list_mail_threads.account is null or x."account_id" = list_mail_threads.account)
      and (list_mail_threads.before is null or (x."last_message_at", x."id") < (list_mail_threads.before, coalesce(list_mail_threads.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(list_mail_threads.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "better_supabase"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) from public, anon;
grant execute on function "better_supabase"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) to authenticated, service_role;

-- A thread with its messages, oldest first; null when the caller can't see it.
create or replace function "better_supabase"."get_mail_thread"(thread uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) || jsonb_build_object('messages', coalesce((
    select jsonb_agg(to_jsonb(y) order by y."sent_at", y."id")
    from "better_supabase"."mail_messages" y where y."thread_id" = x."id"
  ), '[]'::jsonb))
  from "better_supabase"."mail_threads" x
  where x."id" = get_mail_thread.thread
$$;
revoke execute on function "better_supabase"."get_mail_thread"(uuid) from public, anon;
grant execute on function "better_supabase"."get_mail_thread"(uuid) to authenticated, service_role;

-- For the tracking route: records an open of the tracked message whose token
-- hashes to hash, or a click on its link at index link. Returns { messageId,
-- url } (url, the stored link, for a click), or null for an unknown token.
create or replace function "better_supabase"."track_mail"(hash text, kind text, link integer, user_agent text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_message record;
  v_url text;
  v_event uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role records tracking' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if track_mail.kind is null or track_mail.kind not in ('open', 'click') then
    raise exception 'kind is open or click' using errcode = '22023', hint = 'MAIL_TRACKING_INVALID';
  end if;
  select y."id" as id, y."tenant_id" as tenant, y."account_id" as account, y."thread_id" as thread,
    y."template_version_id" as template, y."opened_at" as opened, x."user_id" as owner
  into v_message
  from "better_supabase"."mail_messages" y join "better_supabase"."mail_accounts" x on x."id" = y."account_id"
  where y."tracking_hash" = lower(track_mail.hash) and y."direction" = 'outbound';
  if v_message.id is null then
    return null;
  end if;
  if track_mail.kind = 'click' then
    update "better_supabase"."mail_tracked_links" u set "click_count" = u."click_count" + 1
    where u."message_id" = v_message.id and u."position" = track_mail.link
    returning u."url" into v_url;
    if v_url is null then
      return null;
    end if;
  end if;
  insert into "better_supabase"."mail_tracking_events" ("tenant_id", "message_id", "kind", "position", "user_agent")
  values (v_message.tenant, v_message.id, track_mail.kind, case when track_mail.kind = 'click' then track_mail.link end, left(track_mail.user_agent, 300))
  returning "id" into v_event;
  update "better_supabase"."mail_messages" y set
    "opened_at" = coalesce(y."opened_at", now()),
    "open_count" = y."open_count" + case when track_mail.kind = 'open' then 1 else 0 end,
    "clicked_at" = case when track_mail.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
    "click_count" = y."click_count" + case when track_mail.kind = 'click' then 1 else 0 end
  where y."id" = v_message.id;
  if track_mail.kind = 'click' then
    perform "better_supabase".emit_event(
    'mail_message.clicked',
    jsonb_build_object('organizationId', v_message.tenant, 'accountId', v_message.account, 'userId', v_message.owner, 'threadId', v_message.thread, 'messageId', v_message.id, 'templateVersionId', v_message.template, 'url', v_url, 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = v_message.thread), '[]'::jsonb)),
    'mail-messages/' || v_message.id,
    (v_message.tenant::text)::text,
    'mail_message_clicked:' || v_event,
    'better-supabase/mail-sync'
  );
  elsif v_message.opened is null then
    perform "better_supabase".emit_event(
    'mail_message.opened',
    jsonb_build_object('organizationId', v_message.tenant, 'accountId', v_message.account, 'userId', v_message.owner, 'threadId', v_message.thread, 'messageId', v_message.id, 'templateVersionId', v_message.template, 'url', null::text, 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = v_message.thread), '[]'::jsonb)),
    'mail-messages/' || v_message.id,
    (v_message.tenant::text)::text,
    'mail_message_opened:' || v_message.id,
    'better-supabase/mail-sync'
  );
  end if;
  return jsonb_build_object('messageId', v_message.id, 'url', v_url);
end;
$$;
revoke execute on function "better_supabase"."track_mail"(text, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."track_mail"(text, text, integer, text) to service_role;

-- Per template version, how many messages members sent from shared
-- mailboxes since a time, and how many were opened, clicked and replied to.
create or replace function "better_supabase"."mail_template_stats"(tenant uuid, since timestamptz)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', mail_template_stats.tenant, 'mail_sync.read'), false) then
    raise exception 'not allowed to read mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('templateVersionId', p.template, 'sent', p.sent, 'opened', p.opened, 'clicked', p.clicked, 'replied', p.replied) order by p.sent desc, p.template), '[]'::jsonb)
    from (
      select y."template_version_id" as template, count(*) as sent, count(y."opened_at") as opened, count(y."clicked_at") as clicked,
        count(*) filter (where exists (
          select 1 from "better_supabase"."mail_messages" r
          where r."thread_id" = y."thread_id" and r."direction" = 'inbound' and r."sent_at" > y."sent_at"
        )) as replied
      from "better_supabase"."mail_messages" y join "better_supabase"."mail_accounts" x on x."id" = y."account_id"
      where y."tenant_id" = mail_template_stats.tenant and y."direction" = 'outbound'
        and y."template_version_id" is not null
        and (x."share" = 'records' or x."user_id" = auth.uid())
        and (mail_template_stats.since is null or y."sent_at" >= mail_template_stats.since)
      group by y."template_version_id"
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."mail_template_stats"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."mail_template_stats"(uuid, timestamptz) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."mail_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_threads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_threads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_threads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_threads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_messages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_messages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_messages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_messages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_tracked_links" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_tracked_links" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_tracked_links" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_tracked_links" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_tracking_events" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_tracking_events" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_tracking_events" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_tracking_events" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_thread_subjects" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_thread_subjects" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_thread_subjects" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_thread_subjects" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "mail_messages_tenant_idx" on "better_supabase"."mail_messages" ("tenant_id");
create index "mail_tracked_links_tenant_idx" on "better_supabase"."mail_tracked_links" ("tenant_id");
create index "mail_tracking_events_tenant_idx" on "better_supabase"."mail_tracking_events" ("tenant_id");
create index "mail_thread_subjects_tenant_idx" on "better_supabase"."mail_thread_subjects" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."mail_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."mail_threads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- Row audit for the module's tables (blocks.audit.options.blockTables)
create constraint trigger bsb_audit after insert or update or delete on better_supabase.mail_threads deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"mail_thread","event_prefix":"mail_thread"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.mail_accounts deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"mail_account","event_prefix":"mail_account"}');
create constraint trigger bsb_audit after insert or update or delete on better_supabase.mail_messages deferrable initially deferred for each row when (better_supabase.import_run() is null or current_setting('better_supabase.import_audit', true) is distinct from 'summary') execute function better_supabase.audit_row_change('{"ignore":[],"redact":[],"target_type":"mail_message","event_prefix":"mail_message"}');

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block-data mail-sync
-- @bsb-hash sha256:aab0799680301f4c069c433816d1bf08c74a3b113b05b9e2fe6c09f0263afe71
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mail-sync', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block mail-sync@3 managed
-- @bsb-hash sha256:67d3628a748dba32c1a7d056f604b90b907c6edabb0324676ee62435eb8471a8
-- Gmail, Outlook and other mailboxes synced per member through their own OAuth grant: threads and messages linked to the people and companies they involve, logged as email activities, and a record of the mail members send, with opens and clicks per message and per template version.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
-- Gmail, Outlook and other mailboxes synced per member: threads and messages
-- linked to the people and companies they involve, logged as activities.
create table "app_private"."mail_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "provider" text not null constraint bsb_mail_accounts_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$'),
  "address" text not null constraint bsb_mail_accounts_address_check check ("address" = lower("address") and "address" ~ '^[^@[:space:]]+@[^@[:space:]]+$'),
  "credential_ref" jsonb not null constraint bsb_mail_accounts_credential_ref_check check (jsonb_typeof("credential_ref") = 'object'),
  "share" text not null default 'records' constraint bsb_mail_accounts_share_check check ("share" in ('records', 'private')),
  "status" text not null default 'active' constraint bsb_mail_accounts_status_check check ("status" in ('active', 'paused', 'error', 'disconnected')),
  "sync_cursor" text,
  "last_synced_at" timestamptz,
  "last_error" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "user_id", "address")
);
create index mail_accounts_user_idx on "app_private"."mail_accounts" ("user_id");
create index mail_accounts_due_idx on "app_private"."mail_accounts" ("last_synced_at" nulls first) where "status" = 'active';
alter table "app_private"."mail_accounts" enable row level security;
revoke all on "app_private"."mail_accounts" from public, anon, authenticated;
grant select on "app_private"."mail_accounts" to authenticated;
grant all on "app_private"."mail_accounts" to service_role;
create table "app_private"."mail_threads" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null references "app_private"."mail_accounts" ("id") on delete cascade,
  "external_id" text not null,
  "subject" text,
  "snippet" text,
  "last_message_at" timestamptz,
  "message_count" integer not null default 0,
  "activity_id" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("account_id", "external_id")
);
create index mail_threads_tenant_recent_idx on "app_private"."mail_threads" ("tenant_id", "last_message_at" desc, "id" desc);
create index mail_threads_activity_idx on "app_private"."mail_threads" ("activity_id") where "activity_id" is not null;
alter table "app_private"."mail_threads" enable row level security;
revoke all on "app_private"."mail_threads" from public, anon, authenticated;
grant select on "app_private"."mail_threads" to authenticated;
grant all on "app_private"."mail_threads" to service_role;
create table "app_private"."mail_messages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null references "app_private"."mail_accounts" ("id") on delete cascade,
  "thread_id" uuid not null references "app_private"."mail_threads" ("id") on delete cascade,
  "external_id" text not null,
  "rfc_message_id" text,
  "direction" text not null constraint bsb_mail_messages_direction_check check ("direction" in ('inbound', 'outbound')),
  "from_address" text,
  "from_name" text,
  "to_addresses" text[] not null default '{}',
  "cc_addresses" text[] not null default '{}',
  "subject" text,
  "snippet" text,
  "body_text" text,
  "body_html" text,
  "sent_at" timestamptz not null,
  "template_version_id" uuid,
  "tracking_hash" text constraint bsb_mail_messages_tracking_hash_check check ("tracking_hash" ~ '^[0-9a-f]{64}$'),
  "opened_at" timestamptz,
  "open_count" integer not null default 0,
  "clicked_at" timestamptz,
  "click_count" integer not null default 0,
  "created_at" timestamptz not null default now(),
  unique ("account_id", "external_id")
);
create index mail_messages_thread_idx on "app_private"."mail_messages" ("thread_id", "sent_at");
create index mail_messages_rfc_idx on "app_private"."mail_messages" ("account_id", "rfc_message_id") where "rfc_message_id" is not null;
create unique index mail_messages_tracking_idx on "app_private"."mail_messages" ("tracking_hash") where "tracking_hash" is not null;
create index mail_messages_template_idx on "app_private"."mail_messages" ("tenant_id", "template_version_id") where "template_version_id" is not null;
alter table "app_private"."mail_messages" enable row level security;
revoke all on "app_private"."mail_messages" from public, anon, authenticated;
grant select on "app_private"."mail_messages" to authenticated;
grant all on "app_private"."mail_messages" to service_role;
create table "app_private"."mail_tracked_links" (
  "tenant_id" uuid not null,
  "message_id" uuid not null references "app_private"."mail_messages" ("id") on delete cascade,
  "position" integer not null constraint bsb_mail_tracked_links_position_check check ("position" >= 0),
  "url" text not null constraint bsb_mail_tracked_links_url_check check ("url" ~* '^https?://' and length("url") <= 2048),
  "click_count" integer not null default 0,
  "created_at" timestamptz not null default now(),
  primary key ("message_id", "position")
);
alter table "app_private"."mail_tracked_links" enable row level security;
revoke all on "app_private"."mail_tracked_links" from public, anon, authenticated;
grant select on "app_private"."mail_tracked_links" to authenticated;
grant all on "app_private"."mail_tracked_links" to service_role;
create table "app_private"."mail_tracking_events" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "message_id" uuid not null references "app_private"."mail_messages" ("id") on delete cascade,
  "kind" text not null constraint bsb_mail_tracking_events_kind_check check ("kind" in ('open', 'click')),
  "position" integer,
  "user_agent" text constraint bsb_mail_tracking_events_user_agent_check check (length("user_agent") <= 300),
  "occurred_at" timestamptz not null default now()
);
create index mail_tracking_events_message_idx on "app_private"."mail_tracking_events" ("message_id", "occurred_at");
alter table "app_private"."mail_tracking_events" enable row level security;
revoke all on "app_private"."mail_tracking_events" from public, anon, authenticated;
grant select on "app_private"."mail_tracking_events" to authenticated;
grant all on "app_private"."mail_tracking_events" to service_role;
create table "app_private"."mail_thread_subjects" (
  "tenant_id" uuid not null,
  "thread_id" uuid not null references "app_private"."mail_threads" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "source" text not null default 'match' constraint bsb_mail_thread_subjects_source_check check ("source" in ('match', 'manual')),
  "created_at" timestamptz not null default now(),
  primary key ("thread_id", "subject_type", "subject_id")
);
create index mail_thread_subjects_subject_idx on "app_private"."mail_thread_subjects" ("subject_type", "subject_id");
alter table "app_private"."mail_thread_subjects" enable row level security;
revoke all on "app_private"."mail_thread_subjects" from public, anon, authenticated;
grant select on "app_private"."mail_thread_subjects" to authenticated;
grant all on "app_private"."mail_thread_subjects" to service_role;

-- Whether the caller may read a thread: its mailbox is theirs, or the mailbox
-- shares with records and the caller can read one of the thread's records.
create or replace function "app_private"."mail_thread_visible"(thread uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "app_private"."mail_threads" x
    join "app_private"."mail_accounts" k on k."id" = x."account_id"
    where x."id" = $1
      and (k."user_id" = auth.uid() or (
        k."share" = 'records'
        and coalesce(better_supabase.can('tenant', x."tenant_id", 'mail_sync.read'), false)
        and exists (
          select 1 from "app_private"."mail_thread_subjects" s
          where s."thread_id" = x."id"
            and "better_supabase"."can_subject"(s."subject_type", s."subject_id", 'read')
        )
      ))
  )
$$;
revoke execute on function "app_private"."mail_thread_visible"(uuid) from public, anon;
grant execute on function "app_private"."mail_thread_visible"(uuid) to authenticated, service_role;

create policy bsb_mail_accounts_read on "app_private"."mail_accounts"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))));
create policy bsb_mail_threads_read on "app_private"."mail_threads"
  for select to authenticated
  using ("app_private"."mail_thread_visible"("id"));
create policy bsb_mail_messages_read on "app_private"."mail_messages"
  for select to authenticated
  using ("app_private"."mail_thread_visible"("thread_id"));
create policy bsb_mail_thread_subjects_read on "app_private"."mail_thread_subjects"
  for select to authenticated
  using ("app_private"."mail_thread_visible"("thread_id"));
create policy bsb_mail_tracked_links_read on "app_private"."mail_tracked_links"
  for select to authenticated
  using (exists (select 1 from "app_private"."mail_messages" y where y."id" = "message_id" and "app_private"."mail_thread_visible"(y."thread_id")));
create policy bsb_mail_tracking_events_read on "app_private"."mail_tracking_events"
  for select to authenticated
  using (exists (select 1 from "app_private"."mail_messages" y where y."id" = "message_id" and "app_private"."mail_thread_visible"(y."thread_id")));

alter table "app_private"."mail_messages" add constraint "bsb_mail_sync_from_lower"
  check ("from_address" = lower("from_address"));
alter table "app_private"."mail_messages" add constraint "bsb_mail_sync_to_lower"
  check ("to_addresses"::text = lower("to_addresses"::text));
alter table "app_private"."mail_messages" add constraint "bsb_mail_sync_cc_lower"
  check ("cc_addresses"::text = lower("cc_addresses"::text));

-- Stores a message on its account: message is { externalId, threadId,
-- messageId, direction, from: { address, name }, to, cc, subject, snippet,
-- text, html, sentAt, templateVersionId, trackingHash }. Returns { id, threadId, created, direction }.
create or replace function "app_private"."store_mail_message"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account record;
  v_external text := nullif(trim(store_mail_message.message ->> 'externalId'), '');
  v_thread_ref text := coalesce(nullif(trim(store_mail_message.message ->> 'threadId'), ''), nullif(trim(store_mail_message.message ->> 'externalId'), ''));
  v_rfc text := nullif(trim(store_mail_message.message ->> 'messageId'), '');
  v_from text := lower(coalesce(nullif(trim(store_mail_message.message -> 'from' ->> 'address'), ''), case when jsonb_typeof(store_mail_message.message -> 'from') = 'string' then nullif(trim(store_mail_message.message ->> 'from'), '') end));
  v_direction text := nullif(trim(store_mail_message.message ->> 'direction'), '');
  v_template text := nullif(trim(store_mail_message.message ->> 'templateVersionId'), '');
  v_hash text := lower(nullif(trim(store_mail_message.message ->> 'trackingHash'), ''));
  v_sent timestamptz;
  v_thread uuid;
  v_id uuid;
begin
  select k."id" as id, k."tenant_id" as tenant, k."address" as address into v_account
  from "app_private"."mail_accounts" k where k."id" = store_mail_message.account;
  if jsonb_typeof(store_mail_message.message) <> 'object' or v_external is null or nullif(trim(store_mail_message.message ->> 'sentAt'), '') is null then
    raise exception 'a message needs an externalId and a sentAt' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if v_template is not null and v_template !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'templateVersionId is a uuid' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  v_sent := (nullif(trim(store_mail_message.message ->> 'sentAt'), ''))::timestamptz;
  v_direction := coalesce(v_direction, case when v_from = v_account.address then 'outbound' else 'inbound' end);
  if v_direction not in ('inbound', 'outbound') then
    raise exception 'direction is inbound or outbound' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  insert into "app_private"."mail_threads" ("tenant_id", "account_id", "external_id")
  values (v_account.tenant, v_account.id, v_thread_ref)
  on conflict ("account_id", "external_id") do update set "updated_at" = now()
  returning "id" into v_thread;
  select y."id" into v_id from "app_private"."mail_messages" y
  where y."account_id" = v_account.id
    and (y."external_id" = v_external or (v_rfc is not null and y."rfc_message_id" = v_rfc))
  order by y."external_id" = v_external desc
  limit 1;
  if v_id is not null then
    update "app_private"."mail_messages" y set "external_id" = v_external, "rfc_message_id" = coalesce(v_rfc, y."rfc_message_id")
    where y."id" = v_id
      and not exists (select 1 from "app_private"."mail_messages" z where z."account_id" = v_account.id and z."external_id" = v_external and z."id" <> v_id);
    return jsonb_build_object('id', v_id, 'threadId', (select y."thread_id" from "app_private"."mail_messages" y where y."id" = v_id), 'created', false, 'direction', v_direction);
  end if;
  insert into "app_private"."mail_messages" ("tenant_id", "account_id", "thread_id", "external_id", "rfc_message_id", "direction",
    "from_address", "from_name", "to_addresses", "cc_addresses", "subject", "snippet", "body_text", "body_html", "sent_at",
    "template_version_id", "tracking_hash")
  values (v_account.tenant, v_account.id, v_thread, v_external, v_rfc, v_direction,
    v_from, nullif(trim(store_mail_message.message -> 'from' ->> 'name'), ''), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'to') = 'array' then store_mail_message.message -> 'to' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'cc') = 'array' then store_mail_message.message -> 'cc' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'),
    nullif(trim(store_mail_message.message ->> 'subject'), ''), left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500), store_mail_message.message ->> 'text', store_mail_message.message ->> 'html', v_sent,
    v_template::uuid, case when v_direction = 'outbound' then v_hash end)
  returning "id" into v_id;
  update "app_private"."mail_threads" x set
    "subject" = coalesce(x."subject", nullif(trim(store_mail_message.message ->> 'subject'), '')),
    "snippet" = case when x."last_message_at" is null or v_sent >= x."last_message_at" then left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500) else x."snippet" end,
    "last_message_at" = greatest(x."last_message_at", v_sent),
    "message_count" = x."message_count" + 1,
    "updated_at" = now()
  where x."id" = v_thread;
  return jsonb_build_object('id', v_id, 'threadId', v_thread, 'created', true, 'direction', v_direction);
end;
$$;
revoke execute on function "app_private"."store_mail_message"(uuid, jsonb) from public, anon, authenticated;

-- Connects the caller's mailbox: credential_ref names the OAuth grant the
-- app stored for them. share is records (members who can read a linked
-- record see its threads) or private. Connecting again updates the grant.
create or replace function "app_private"."connect_mail_account"(tenant uuid, provider text, address text, credential_ref jsonb, share text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "app_private"."mail_accounts";
  v_address text := lower(trim(connect_mail_account.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null or not coalesce(better_supabase.can('tenant', connect_mail_account.tenant, 'mail_sync.connect'), false) then
    raise exception 'not allowed to connect a mailbox' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if connect_mail_account.provider is null or connect_mail_account.provider !~ '^[a-z][a-z0-9-]{0,39}$' then
    raise exception 'provider is a lowercase name' using errcode = '22023', hint = 'MAIL_PROVIDER_INVALID';
  end if;
  if v_address is null or v_address !~ '^[^@[:space:]]+@[^@[:space:]]+$' then
    raise exception 'address is an email address' using errcode = '22023', hint = 'MAIL_ADDRESS_INVALID';
  end if;
  if coalesce(connect_mail_account.share, 'records') not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  if jsonb_typeof(connect_mail_account.credential_ref) is distinct from 'object' then
    raise exception 'credential_ref is a credential reference' using errcode = '22023', hint = 'MAIL_CREDENTIAL_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and connect_mail_account.credential_ref is not null and jsonb_typeof(connect_mail_account.credential_ref) <> 'null'
    and (jsonb_typeof(connect_mail_account.credential_ref -> 'tenant') is distinct from 'string' or (connect_mail_account.credential_ref ->> 'tenant') is distinct from (connect_mail_account.tenant)::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', connect_mail_account.tenant
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  insert into "app_private"."mail_accounts" as x ("tenant_id", "user_id", "provider", "address", "credential_ref", "share")
  values (connect_mail_account.tenant, auth.uid(), connect_mail_account.provider, v_address, connect_mail_account.credential_ref, coalesce(connect_mail_account.share, 'records'))
  on conflict ("tenant_id", "user_id", "address") do update set
    "provider" = excluded."provider",
    "credential_ref" = excluded."credential_ref",
    "share" = excluded."share",
    "status" = 'active',
    "sync_cursor" = case when x."provider" = excluded."provider" then x."sync_cursor" end,
    "last_error" = null,
    "updated_at" = now()
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "app_private"."connect_mail_account"(uuid, text, text, jsonb, text) from public, anon;
grant execute on function "app_private"."connect_mail_account"(uuid, text, text, jsonb, text) to authenticated, service_role;

-- Changes who sees a mailbox's threads (share) and pauses or resumes its
-- sync; null leaves a setting as it is. Only the mailbox's member may.
create or replace function "app_private"."update_mail_account"(account uuid, share text, paused boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if update_mail_account.share is not null and update_mail_account.share not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  update "app_private"."mail_accounts" x set
    "share" = coalesce(update_mail_account.share, x."share"),
    "status" = case
      when update_mail_account.paused then 'paused'
      when update_mail_account.paused = false and x."status" = 'paused' then 'active'
      else x."status" end,
    "updated_at" = now()
  where x."id" = update_mail_account.account and x."user_id" = auth.uid() and x."status" <> 'disconnected'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "app_private"."update_mail_account"(uuid, text, boolean) from public, anon;
grant execute on function "app_private"."update_mail_account"(uuid, text, boolean) to authenticated, service_role;

-- Stops syncing a mailbox. Its member or a member with mail.manage may.
-- purge deletes the mailbox with its threads and messages.
create or replace function "app_private"."disconnect_mail_account"(account uuid, purge boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "app_private"."mail_accounts" x
  where x."id" = disconnect_mail_account.account
    and (x."user_id" = auth.uid() or coalesce(better_supabase.can('tenant', x."tenant_id", 'mail_sync.manage'), false));
  if v_row."id" is null then
    return false;
  end if;
  if coalesce(disconnect_mail_account.purge, false) then
    delete from "app_private"."mail_accounts" x where x."id" = v_row."id";
  else
    update "app_private"."mail_accounts" x set "status" = 'disconnected', "sync_cursor" = null, "updated_at" = now()
    where x."id" = v_row."id";
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "app_private"."disconnect_mail_account"(uuid, boolean) from public, anon;
grant execute on function "app_private"."disconnect_mail_account"(uuid, boolean) to authenticated, service_role;

-- The caller's mailboxes in a tenant; with mail.manage, every member's.
create or replace function "app_private"."mail_accounts_of"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x."created_at", x."id"), '[]'::jsonb)
  from "app_private"."mail_accounts" x
  where x."tenant_id" = mail_accounts_of.tenant
$$;
revoke execute on function "app_private"."mail_accounts_of"(uuid) from public, anon;
grant execute on function "app_private"."mail_accounts_of"(uuid) to authenticated, service_role;

-- One mailbox the caller can see, or null.
create or replace function "app_private"."get_mail_account"(account uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) from "app_private"."mail_accounts" x where x."id" = get_mail_account.account
$$;
revoke execute on function "app_private"."get_mail_account"(uuid) from public, anon;
grant execute on function "app_private"."get_mail_account"(uuid) to authenticated, service_role;

-- For the sync job: active mailboxes not synced within stale_after, the
-- longest waiting first, with their grant and cursor.
create or replace function "app_private"."due_mail_accounts"(max_count integer, stale_after interval)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(p) order by p."last_synced_at" nulls first, p."id"), '[]'::jsonb)
    from (
      select * from "app_private"."mail_accounts" x
      where x."status" = 'active'
        and (x."last_synced_at" is null or x."last_synced_at" < now() - coalesce(due_mail_accounts.stale_after, interval '5 minutes'))
      order by x."last_synced_at" nulls first, x."id"
      limit least(greatest(coalesce(due_mail_accounts.max_count, 25), 1), 500)
    ) p
  );
end;
$$;
revoke execute on function "app_private"."due_mail_accounts"(integer, interval) from public, anon, authenticated;
grant execute on function "app_private"."due_mail_accounts"(integer, interval) to service_role;

-- For the sync job: marks a mailbox active, paused or failed with an error
-- (a failed one waits for its member to connect it again).
create or replace function "app_private"."set_mail_account_status"(account uuid, status text, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if set_mail_account_status.status not in ('active', 'paused', 'error') then
    raise exception 'status is active, paused or error' using errcode = '22023', hint = 'MAIL_STATUS_INVALID';
  end if;
  update "app_private"."mail_accounts" x set
    "status" = set_mail_account_status.status,
    "last_error" = left(set_mail_account_status.error, 1000),
    "last_synced_at" = now(),
    "updated_at" = now()
  where x."id" = set_mail_account_status.account and x."status" <> 'disconnected';
  return found;
end;
$$;
revoke execute on function "app_private"."set_mail_account_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "app_private"."set_mail_account_status"(uuid, text, text) to service_role;

-- For the sync job: stores up to 500 provider messages on a mailbox,
-- links their threads to records and logs them, then saves the cursor the
-- next sync starts from. Returns { stored, threads }.
create or replace function "app_private"."ingest_mail"(account uuid, messages jsonb, next_cursor text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_item jsonb;
  v_stored jsonb;
  v_new jsonb := '[]'::jsonb;
  v_threads uuid[] := '{}';
  v_thread uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  select k."id" as id, k."tenant_id" as tenant, k."user_id" as owner into v_account
  from "app_private"."mail_accounts" k where k."id" = ingest_mail.account and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such connected mailbox' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(ingest_mail.messages, '[]')) <> 'array' then
    raise exception 'messages is a list' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if jsonb_array_length(coalesce(ingest_mail.messages, '[]')) > 500 then
    raise exception 'at most 500 messages per call' using errcode = '22023', hint = 'MAIL_BATCH_TOO_LARGE';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(ingest_mail.messages, '[]')) loop
    v_stored := "app_private"."store_mail_message"(v_account.id, v_item);
    if not ((v_stored ->> 'threadId')::uuid = any (v_threads)) then
      v_threads := v_threads || (v_stored ->> 'threadId')::uuid;
    end if;
    if (v_stored ->> 'created')::boolean then
      v_new := v_new || jsonb_build_array(v_stored || jsonb_build_object('fromAddress', lower(coalesce(v_item -> 'from' ->> 'address', v_item ->> 'from'))));
    end if;
  end loop;
  foreach v_thread in array v_threads loop
    null;
    null;
  end loop;
  for v_stored in select value from jsonb_array_elements(v_new) loop
    if v_stored ->> 'direction' = 'outbound' then
      null;
    else
      null;
    end if;
  end loop;
  update "app_private"."mail_accounts" x set
    "sync_cursor" = coalesce(ingest_mail.next_cursor, x."sync_cursor"),
    "last_synced_at" = now(),
    "status" = case when x."status" = 'error' then 'active' else x."status" end,
    "last_error" = null,
    "updated_at" = now()
  where x."id" = v_account.id;
  return jsonb_build_object('stored', jsonb_array_length(v_new), 'threads', coalesce(array_length(v_threads, 1), 0));
end;
$$;
revoke execute on function "app_private"."ingest_mail"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "app_private"."ingest_mail"(uuid, jsonb, text) to service_role;

-- Records a message the caller sent from their mailbox through the provider
-- (the block's send does both), so it shows on the thread before the next
-- sync. The service role records for any mailbox, as a server-side sender
-- such as the sequences runner does. Returns the stored message.
create or replace function "app_private"."record_sent_mail"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_stored jsonb;
  v_thread uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select k."id" as id, k."tenant_id" as tenant, k."user_id" as owner into v_account
  from "app_private"."mail_accounts" k
  where k."id" = record_sent_mail.account and (k."user_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_account.tenant, 'mail_sync.send'), false) then
    raise exception 'not allowed to send mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  v_stored := "app_private"."store_mail_message"(v_account.id, coalesce(record_sent_mail.message, '{}'::jsonb) || '{"direction": "outbound"}'::jsonb);
  v_thread := (v_stored ->> 'threadId')::uuid;
  
  
  if (v_stored ->> 'created')::boolean then
    if jsonb_typeof(record_sent_mail.message -> 'trackedLinks') = 'array' then
      insert into "app_private"."mail_tracked_links" ("tenant_id", "message_id", "position", "url")
      select v_account.tenant, (v_stored ->> 'id')::uuid, (u.ord - 1)::integer, u.value #>> '{}'
      from jsonb_array_elements(record_sent_mail.message -> 'trackedLinks') with ordinality u (value, ord);
    end if;
    v_stored := v_stored || jsonb_build_object('fromAddress', (select k."address" from "app_private"."mail_accounts" k where k."id" = v_account.id));
    null;
  end if;
  return (select to_jsonb(y) from "app_private"."mail_messages" y where y."id" = (v_stored ->> 'id')::uuid);
end;
$$;
revoke execute on function "app_private"."record_sent_mail"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."record_sent_mail"(uuid, jsonb) to authenticated, service_role;

-- Links a thread of the caller's mailbox to records ([{ type, id }]) by
-- hand, for senders no person matches, and logs it on them.
create or replace function "app_private"."link_mail_thread"(thread uuid, subjects jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_thread uuid := link_mail_thread.thread;
  v_tenant uuid;
  v_item jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant
  from "app_private"."mail_threads" x join "app_private"."mail_accounts" k on k."id" = x."account_id"
  where x."id" = v_thread and k."user_id" = auth.uid();
  if v_tenant is null then
    raise exception 'no such thread in your mailbox' using errcode = 'P0002', hint = 'MAIL_THREAD_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(link_mail_thread.subjects, '[]')) <> 'array' then
    raise exception 'subjects must be a list of { type, id }' using errcode = '22023', hint = 'MAIL_SUBJECTS_INVALID';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(link_mail_thread.subjects, '[]')) loop
    if not false then
      raise exception 'a subject is unknown or not readable in this organization' using errcode = '42501', hint = 'MAIL_SUBJECT_FORBIDDEN';
    end if;
    insert into "app_private"."mail_thread_subjects" ("tenant_id", "thread_id", "subject_type", "subject_id", "source")
    values (v_tenant, v_thread, v_item ->> 'type', v_item ->> 'id', 'manual')
    on conflict ("thread_id", "subject_type", "subject_id") do update set "source" = 'manual';
  end loop;
  
  return (select to_jsonb(x) || jsonb_build_object('subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) from "app_private"."mail_threads" x where x."id" = v_thread);
end;
$$;
revoke execute on function "app_private"."link_mail_thread"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."link_mail_thread"(uuid, jsonb) to authenticated, service_role;

-- Removes a record from a thread of the caller's mailbox.
create or replace function "app_private"."unlink_mail_thread"(thread uuid, subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "app_private"."mail_thread_subjects" s
  using "app_private"."mail_threads" x, "app_private"."mail_accounts" k
  where s."thread_id" = unlink_mail_thread.thread
    and s."subject_type" = unlink_mail_thread.subject_type and s."subject_id" = unlink_mail_thread.subject_id
    and x."id" = s."thread_id" and k."id" = x."account_id" and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "app_private"."unlink_mail_thread"(uuid, text, text) from public, anon;
grant execute on function "app_private"."unlink_mail_thread"(uuid, text, text) to authenticated, service_role;

-- The threads the caller can see in a tenant as a keyset page, the latest
-- message first (ADR 1077). It runs as the caller. filters is { accountId
-- (a value or a list), subjectType and subjectId (the records a thread is
-- linked to), search (subject, snippet), sort (lastMessageAt, subject,
-- messageCount), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "app_private"."page_mail_threads"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_threads.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 25), 1), 100);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('accountId') then
      raise exception 'facet is one of accountId' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'accountId' then (x."account_id"::text)::text end) as v
      from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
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
      select 1 from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'subject', 'messageCount') then
    raise exception 'sort is one of lastMessageAt, subject, messageCount' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (lower(coalesce(x."subject", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."subject", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."subject", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."subject", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."subject", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."subject", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."message_count" >= (v_after ->> 0)::integer
          and (
            (x."message_count" > (v_after ->> 0)::integer)
            or (x."message_count" = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."message_count" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."message_count", x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by x."message_count" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_mail_threads"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_mail_threads"(uuid, jsonb) to authenticated, service_role;

-- The caller's mailboxes in a tenant as a keyset page, by address; with
-- mail.manage, every member's (ADR 1077). It runs as the caller. filters is
-- { status, provider, share, userId (each a value or a list), search
-- (address), sort (address, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "app_private"."page_mail_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_accounts.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider', 'share') then
      raise exception 'facet is one of status, provider, share' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text when 'share' then (x."share")::text end) as v
      from "app_private"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
      select 1 from "app_private"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('address', 'createdAt') then
    raise exception 'sort is one of address, createdAt' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "app_private"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "app_private"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "app_private"."page_mail_accounts"(uuid, jsonb) from public, anon;
grant execute on function "app_private"."page_mail_accounts"(uuid, jsonb) to authenticated, service_role;

-- A record's threads the caller can see, the latest message first. before
-- and before_id (the last thread's lastMessageAt and id) continue after the
-- last thread of the previous page.

create or replace function "app_private"."mail_threads_of"(subject_type text, subject_id text, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "app_private"."mail_threads" x
    join "app_private"."mail_thread_subjects" s on s."thread_id" = x."id"
    where s."subject_type" = mail_threads_of.subject_type and s."subject_id" = mail_threads_of.subject_id
      and (mail_threads_of.before is null or (x."last_message_at", x."id") < (mail_threads_of.before, coalesce(mail_threads_of.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(mail_threads_of.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "app_private"."mail_threads_of"(text, text, timestamptz, integer, uuid) from public, anon;
grant execute on function "app_private"."mail_threads_of"(text, text, timestamptz, integer, uuid) to authenticated, service_role;

-- The threads the caller can see in a tenant, or in one mailbox, the
-- latest message first; before and before_id page back as in mail_threads_of.

create or replace function "app_private"."list_mail_threads"(tenant uuid, account uuid, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "app_private"."mail_threads" x
    where x."tenant_id" = list_mail_threads.tenant
      and (list_mail_threads.account is null or x."account_id" = list_mail_threads.account)
      and (list_mail_threads.before is null or (x."last_message_at", x."id") < (list_mail_threads.before, coalesce(list_mail_threads.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(list_mail_threads.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "app_private"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) from public, anon;
grant execute on function "app_private"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) to authenticated, service_role;

-- A thread with its messages, oldest first; null when the caller can't see it.
create or replace function "app_private"."get_mail_thread"(thread uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "app_private"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "app_private"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) || jsonb_build_object('messages', coalesce((
    select jsonb_agg(to_jsonb(y) order by y."sent_at", y."id")
    from "app_private"."mail_messages" y where y."thread_id" = x."id"
  ), '[]'::jsonb))
  from "app_private"."mail_threads" x
  where x."id" = get_mail_thread.thread
$$;
revoke execute on function "app_private"."get_mail_thread"(uuid) from public, anon;
grant execute on function "app_private"."get_mail_thread"(uuid) to authenticated, service_role;

-- For the tracking route: records an open of the tracked message whose token
-- hashes to hash, or a click on its link at index link. Returns { messageId,
-- url } (url, the stored link, for a click), or null for an unknown token.
create or replace function "app_private"."track_mail"(hash text, kind text, link integer, user_agent text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_message record;
  v_url text;
  v_event uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role records tracking' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if track_mail.kind is null or track_mail.kind not in ('open', 'click') then
    raise exception 'kind is open or click' using errcode = '22023', hint = 'MAIL_TRACKING_INVALID';
  end if;
  select y."id" as id, y."tenant_id" as tenant, y."account_id" as account, y."thread_id" as thread,
    y."template_version_id" as template, y."opened_at" as opened, x."user_id" as owner
  into v_message
  from "app_private"."mail_messages" y join "app_private"."mail_accounts" x on x."id" = y."account_id"
  where y."tracking_hash" = lower(track_mail.hash) and y."direction" = 'outbound';
  if v_message.id is null then
    return null;
  end if;
  if track_mail.kind = 'click' then
    update "app_private"."mail_tracked_links" u set "click_count" = u."click_count" + 1
    where u."message_id" = v_message.id and u."position" = track_mail.link
    returning u."url" into v_url;
    if v_url is null then
      return null;
    end if;
  end if;
  insert into "app_private"."mail_tracking_events" ("tenant_id", "message_id", "kind", "position", "user_agent")
  values (v_message.tenant, v_message.id, track_mail.kind, case when track_mail.kind = 'click' then track_mail.link end, left(track_mail.user_agent, 300))
  returning "id" into v_event;
  update "app_private"."mail_messages" y set
    "opened_at" = coalesce(y."opened_at", now()),
    "open_count" = y."open_count" + case when track_mail.kind = 'open' then 1 else 0 end,
    "clicked_at" = case when track_mail.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
    "click_count" = y."click_count" + case when track_mail.kind = 'click' then 1 else 0 end
  where y."id" = v_message.id;
  if track_mail.kind = 'click' then
    null;
  elsif v_message.opened is null then
    null;
  end if;
  return jsonb_build_object('messageId', v_message.id, 'url', v_url);
end;
$$;
revoke execute on function "app_private"."track_mail"(text, text, integer, text) from public, anon, authenticated;
grant execute on function "app_private"."track_mail"(text, text, integer, text) to service_role;

-- Per template version, how many messages members sent from shared
-- mailboxes since a time, and how many were opened, clicked and replied to.
create or replace function "app_private"."mail_template_stats"(tenant uuid, since timestamptz)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', mail_template_stats.tenant, 'mail_sync.read'), false) then
    raise exception 'not allowed to read mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('templateVersionId', p.template, 'sent', p.sent, 'opened', p.opened, 'clicked', p.clicked, 'replied', p.replied) order by p.sent desc, p.template), '[]'::jsonb)
    from (
      select y."template_version_id" as template, count(*) as sent, count(y."opened_at") as opened, count(y."clicked_at") as clicked,
        count(*) filter (where exists (
          select 1 from "app_private"."mail_messages" r
          where r."thread_id" = y."thread_id" and r."direction" = 'inbound' and r."sent_at" > y."sent_at"
        )) as replied
      from "app_private"."mail_messages" y join "app_private"."mail_accounts" x on x."id" = y."account_id"
      where y."tenant_id" = mail_template_stats.tenant and y."direction" = 'outbound'
        and y."template_version_id" is not null
        and (x."share" = 'records' or x."user_id" = auth.uid())
        and (mail_template_stats.since is null or y."sent_at" >= mail_template_stats.since)
      group by y."template_version_id"
    ) p
  );
end;
$$;
revoke execute on function "app_private"."mail_template_stats"(uuid, timestamptz) from public, anon;
grant execute on function "app_private"."mail_template_stats"(uuid, timestamptz) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "app_private"."mail_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "app_private"."mail_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."mail_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."mail_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."mail_threads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("app_private"."mail_thread_visible"("id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."mail_threads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."mail_threads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."mail_threads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."mail_messages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("app_private"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."mail_messages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."mail_messages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."mail_messages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."mail_tracked_links" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "app_private"."mail_messages" y where y."id" = "message_id" and "app_private"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "app_private"."mail_tracked_links" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."mail_tracked_links" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."mail_tracked_links" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."mail_tracking_events" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "app_private"."mail_messages" y where y."id" = "message_id" and "app_private"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "app_private"."mail_tracking_events" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."mail_tracking_events" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."mail_tracking_events" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "app_private"."mail_thread_subjects" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("app_private"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "app_private"."mail_thread_subjects" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "app_private"."mail_thread_subjects" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "app_private"."mail_thread_subjects" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "mail_messages_tenant_idx" on "app_private"."mail_messages" ("tenant_id");
create index "mail_tracked_links_tenant_idx" on "app_private"."mail_tracked_links" ("tenant_id");
create index "mail_tracking_events_tenant_idx" on "app_private"."mail_tracking_events" ("tenant_id");
create index "mail_thread_subjects_tenant_idx" on "app_private"."mail_thread_subjects" ("tenant_id");

create trigger bsb_updated_at before update on "app_private"."mail_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "app_private"."mail_threads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block-data mail-sync
-- @bsb-hash sha256:aab0799680301f4c069c433816d1bf08c74a3b113b05b9e2fe6c09f0263afe71
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mail-sync', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block mail-sync@3 managed
-- @bsb-hash sha256:f7cd52d9573b3fbfc4f19f11209200b7d637824a3e1efcc1cebb1a6563ed829c
-- Gmail, Outlook and other mailboxes synced per member through their own OAuth grant: threads and messages linked to the people and companies they involve, logged as email activities, and a record of the mail members send, with opens and clicks per message and per template version.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Gmail, Outlook and other mailboxes synced per member: threads and messages
-- linked to the people and companies they involve, logged as activities.
create table "better_supabase"."mail_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "provider" text not null constraint bsb_mail_accounts_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$'),
  "address" text not null constraint bsb_mail_accounts_address_check check ("address" = lower("address") and "address" ~ '^[^@[:space:]]+@[^@[:space:]]+$'),
  "credential_ref" jsonb not null constraint bsb_mail_accounts_credential_ref_check check (jsonb_typeof("credential_ref") = 'object'),
  "share" text not null default 'records' constraint bsb_mail_accounts_share_check check ("share" in ('records', 'private')),
  "status" text not null default 'active' constraint bsb_mail_accounts_status_check check ("status" in ('active', 'paused', 'error', 'disconnected')),
  "sync_cursor" text,
  "last_synced_at" timestamptz,
  "last_error" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("tenant_id", "user_id", "address")
);
create index mail_accounts_user_idx on "better_supabase"."mail_accounts" ("user_id");
create index mail_accounts_due_idx on "better_supabase"."mail_accounts" ("last_synced_at" nulls first) where "status" = 'active';
alter table "better_supabase"."mail_accounts" enable row level security;
revoke all on "better_supabase"."mail_accounts" from public, anon, authenticated;
grant select on "better_supabase"."mail_accounts" to authenticated;
grant all on "better_supabase"."mail_accounts" to service_role;
create table "better_supabase"."mail_threads" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null references "better_supabase"."mail_accounts" ("id") on delete cascade,
  "external_id" text not null,
  "subject" text,
  "snippet" text,
  "last_message_at" timestamptz,
  "message_count" integer not null default 0,
  "activity_id" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("account_id", "external_id")
);
create index mail_threads_tenant_recent_idx on "better_supabase"."mail_threads" ("tenant_id", "last_message_at" desc, "id" desc);
create index mail_threads_activity_idx on "better_supabase"."mail_threads" ("activity_id") where "activity_id" is not null;
alter table "better_supabase"."mail_threads" enable row level security;
revoke all on "better_supabase"."mail_threads" from public, anon, authenticated;
grant select on "better_supabase"."mail_threads" to authenticated;
grant all on "better_supabase"."mail_threads" to service_role;
create table "better_supabase"."mail_messages" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "account_id" uuid not null references "better_supabase"."mail_accounts" ("id") on delete cascade,
  "thread_id" uuid not null references "better_supabase"."mail_threads" ("id") on delete cascade,
  "external_id" text not null,
  "rfc_message_id" text,
  "direction" text not null constraint bsb_mail_messages_direction_check check ("direction" in ('inbound', 'outbound')),
  "from_address" text,
  "from_name" text,
  "to_addresses" text[] not null default '{}',
  "cc_addresses" text[] not null default '{}',
  "subject" text,
  "snippet" text,
  "body_text" text,
  "body_html" text,
  "sent_at" timestamptz not null,
  "template_version_id" uuid,
  "tracking_hash" text constraint bsb_mail_messages_tracking_hash_check check ("tracking_hash" ~ '^[0-9a-f]{64}$'),
  "opened_at" timestamptz,
  "open_count" integer not null default 0,
  "clicked_at" timestamptz,
  "click_count" integer not null default 0,
  "created_at" timestamptz not null default now(),
  unique ("account_id", "external_id")
);
create index mail_messages_thread_idx on "better_supabase"."mail_messages" ("thread_id", "sent_at");
create index mail_messages_rfc_idx on "better_supabase"."mail_messages" ("account_id", "rfc_message_id") where "rfc_message_id" is not null;
create unique index mail_messages_tracking_idx on "better_supabase"."mail_messages" ("tracking_hash") where "tracking_hash" is not null;
create index mail_messages_template_idx on "better_supabase"."mail_messages" ("tenant_id", "template_version_id") where "template_version_id" is not null;
alter table "better_supabase"."mail_messages" enable row level security;
revoke all on "better_supabase"."mail_messages" from public, anon, authenticated;
grant select on "better_supabase"."mail_messages" to authenticated;
grant all on "better_supabase"."mail_messages" to service_role;
create table "better_supabase"."mail_tracked_links" (
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."mail_messages" ("id") on delete cascade,
  "position" integer not null constraint bsb_mail_tracked_links_position_check check ("position" >= 0),
  "url" text not null constraint bsb_mail_tracked_links_url_check check ("url" ~* '^https?://' and length("url") <= 2048),
  "click_count" integer not null default 0,
  "created_at" timestamptz not null default now(),
  primary key ("message_id", "position")
);
alter table "better_supabase"."mail_tracked_links" enable row level security;
revoke all on "better_supabase"."mail_tracked_links" from public, anon, authenticated;
grant select on "better_supabase"."mail_tracked_links" to authenticated;
grant all on "better_supabase"."mail_tracked_links" to service_role;
create table "better_supabase"."mail_tracking_events" (
  "id" uuid primary key default gen_random_uuid(),
  "tenant_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."mail_messages" ("id") on delete cascade,
  "kind" text not null constraint bsb_mail_tracking_events_kind_check check ("kind" in ('open', 'click')),
  "position" integer,
  "user_agent" text constraint bsb_mail_tracking_events_user_agent_check check (length("user_agent") <= 300),
  "occurred_at" timestamptz not null default now()
);
create index mail_tracking_events_message_idx on "better_supabase"."mail_tracking_events" ("message_id", "occurred_at");
alter table "better_supabase"."mail_tracking_events" enable row level security;
revoke all on "better_supabase"."mail_tracking_events" from public, anon, authenticated;
grant select on "better_supabase"."mail_tracking_events" to authenticated;
grant all on "better_supabase"."mail_tracking_events" to service_role;
create table "better_supabase"."mail_thread_subjects" (
  "tenant_id" uuid not null,
  "thread_id" uuid not null references "better_supabase"."mail_threads" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "source" text not null default 'match' constraint bsb_mail_thread_subjects_source_check check ("source" in ('match', 'manual')),
  "created_at" timestamptz not null default now(),
  primary key ("thread_id", "subject_type", "subject_id")
);
create index mail_thread_subjects_subject_idx on "better_supabase"."mail_thread_subjects" ("subject_type", "subject_id");
alter table "better_supabase"."mail_thread_subjects" enable row level security;
revoke all on "better_supabase"."mail_thread_subjects" from public, anon, authenticated;
grant select on "better_supabase"."mail_thread_subjects" to authenticated;
grant all on "better_supabase"."mail_thread_subjects" to service_role;

-- Whether the caller may read a thread: its mailbox is theirs, or the mailbox
-- shares with records and the caller can read one of the thread's records.
create or replace function "better_supabase"."mail_thread_visible"(thread uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."mail_threads" x
    join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
    where x."id" = $1
      and (k."user_id" = auth.uid() or (
        k."share" = 'records'
        and coalesce(better_supabase.can('tenant', x."tenant_id", 'mail_sync.read'), false)
        and exists (
          select 1 from "better_supabase"."mail_thread_subjects" s
          where s."thread_id" = x."id"
            and "better_supabase"."can_subject"(s."subject_type", s."subject_id", 'read')
        )
      ))
  )
$$;
revoke execute on function "better_supabase"."mail_thread_visible"(uuid) from public, anon;
grant execute on function "better_supabase"."mail_thread_visible"(uuid) to authenticated, service_role;

create policy bsb_mail_accounts_read on "better_supabase"."mail_accounts"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))));
create policy bsb_mail_threads_read on "better_supabase"."mail_threads"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("id"));
create policy bsb_mail_messages_read on "better_supabase"."mail_messages"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("thread_id"));
create policy bsb_mail_thread_subjects_read on "better_supabase"."mail_thread_subjects"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("thread_id"));
create policy bsb_mail_tracked_links_read on "better_supabase"."mail_tracked_links"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")));
create policy bsb_mail_tracking_events_read on "better_supabase"."mail_tracking_events"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")));

alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_from_lower"
  check ("from_address" = lower("from_address"));
alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_to_lower"
  check ("to_addresses"::text = lower("to_addresses"::text));
alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_cc_lower"
  check ("cc_addresses"::text = lower("cc_addresses"::text));

-- Stores a message on its account: message is { externalId, threadId,
-- messageId, direction, from: { address, name }, to, cc, subject, snippet,
-- text, html, sentAt, templateVersionId, trackingHash }. Returns { id, threadId, created, direction }.
create or replace function "better_supabase"."store_mail_message"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account record;
  v_external text := nullif(trim(store_mail_message.message ->> 'externalId'), '');
  v_thread_ref text := coalesce(nullif(trim(store_mail_message.message ->> 'threadId'), ''), nullif(trim(store_mail_message.message ->> 'externalId'), ''));
  v_rfc text := nullif(trim(store_mail_message.message ->> 'messageId'), '');
  v_from text := lower(coalesce(nullif(trim(store_mail_message.message -> 'from' ->> 'address'), ''), case when jsonb_typeof(store_mail_message.message -> 'from') = 'string' then nullif(trim(store_mail_message.message ->> 'from'), '') end));
  v_direction text := nullif(trim(store_mail_message.message ->> 'direction'), '');
  v_template text := nullif(trim(store_mail_message.message ->> 'templateVersionId'), '');
  v_hash text := lower(nullif(trim(store_mail_message.message ->> 'trackingHash'), ''));
  v_sent timestamptz;
  v_thread uuid;
  v_id uuid;
begin
  select k."id" as id, k."tenant_id" as tenant, k."address" as address into v_account
  from "better_supabase"."mail_accounts" k where k."id" = store_mail_message.account;
  if jsonb_typeof(store_mail_message.message) <> 'object' or v_external is null or nullif(trim(store_mail_message.message ->> 'sentAt'), '') is null then
    raise exception 'a message needs an externalId and a sentAt' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if v_template is not null and v_template !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'templateVersionId is a uuid' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  v_sent := (nullif(trim(store_mail_message.message ->> 'sentAt'), ''))::timestamptz;
  v_direction := coalesce(v_direction, case when v_from = v_account.address then 'outbound' else 'inbound' end);
  if v_direction not in ('inbound', 'outbound') then
    raise exception 'direction is inbound or outbound' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  insert into "better_supabase"."mail_threads" ("tenant_id", "account_id", "external_id")
  values (v_account.tenant, v_account.id, v_thread_ref)
  on conflict ("account_id", "external_id") do update set "updated_at" = now()
  returning "id" into v_thread;
  select y."id" into v_id from "better_supabase"."mail_messages" y
  where y."account_id" = v_account.id
    and (y."external_id" = v_external or (v_rfc is not null and y."rfc_message_id" = v_rfc))
  order by y."external_id" = v_external desc
  limit 1;
  if v_id is not null then
    update "better_supabase"."mail_messages" y set "external_id" = v_external, "rfc_message_id" = coalesce(v_rfc, y."rfc_message_id")
    where y."id" = v_id
      and not exists (select 1 from "better_supabase"."mail_messages" z where z."account_id" = v_account.id and z."external_id" = v_external and z."id" <> v_id);
    return jsonb_build_object('id', v_id, 'threadId', (select y."thread_id" from "better_supabase"."mail_messages" y where y."id" = v_id), 'created', false, 'direction', v_direction);
  end if;
  insert into "better_supabase"."mail_messages" ("tenant_id", "account_id", "thread_id", "external_id", "rfc_message_id", "direction",
    "from_address", "from_name", "to_addresses", "cc_addresses", "subject", "snippet", "body_text", "body_html", "sent_at",
    "template_version_id", "tracking_hash")
  values (v_account.tenant, v_account.id, v_thread, v_external, v_rfc, v_direction,
    v_from, nullif(trim(store_mail_message.message -> 'from' ->> 'name'), ''), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'to') = 'array' then store_mail_message.message -> 'to' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'cc') = 'array' then store_mail_message.message -> 'cc' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'),
    nullif(trim(store_mail_message.message ->> 'subject'), ''), left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500), store_mail_message.message ->> 'text', store_mail_message.message ->> 'html', v_sent,
    v_template::uuid, case when v_direction = 'outbound' then v_hash end)
  returning "id" into v_id;
  update "better_supabase"."mail_threads" x set
    "subject" = coalesce(x."subject", nullif(trim(store_mail_message.message ->> 'subject'), '')),
    "snippet" = case when x."last_message_at" is null or v_sent >= x."last_message_at" then left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500) else x."snippet" end,
    "last_message_at" = greatest(x."last_message_at", v_sent),
    "message_count" = x."message_count" + 1,
    "updated_at" = now()
  where x."id" = v_thread;
  return jsonb_build_object('id', v_id, 'threadId', v_thread, 'created', true, 'direction', v_direction);
end;
$$;
revoke execute on function "better_supabase"."store_mail_message"(uuid, jsonb) from public, anon, authenticated;

-- Connects the caller's mailbox: credential_ref names the OAuth grant the
-- app stored for them. share is records (members who can read a linked
-- record see its threads) or private. Connecting again updates the grant.
create or replace function "better_supabase"."connect_mail_account"(tenant uuid, provider text, address text, credential_ref jsonb, share text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."mail_accounts";
  v_address text := lower(trim(connect_mail_account.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null or not coalesce(better_supabase.can('tenant', connect_mail_account.tenant, 'mail_sync.connect'), false) then
    raise exception 'not allowed to connect a mailbox' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if connect_mail_account.provider is null or connect_mail_account.provider !~ '^[a-z][a-z0-9-]{0,39}$' then
    raise exception 'provider is a lowercase name' using errcode = '22023', hint = 'MAIL_PROVIDER_INVALID';
  end if;
  if v_address is null or v_address !~ '^[^@[:space:]]+@[^@[:space:]]+$' then
    raise exception 'address is an email address' using errcode = '22023', hint = 'MAIL_ADDRESS_INVALID';
  end if;
  if coalesce(connect_mail_account.share, 'records') not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  if jsonb_typeof(connect_mail_account.credential_ref) is distinct from 'object' then
    raise exception 'credential_ref is a credential reference' using errcode = '22023', hint = 'MAIL_CREDENTIAL_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and connect_mail_account.credential_ref is not null and jsonb_typeof(connect_mail_account.credential_ref) <> 'null'
    and (jsonb_typeof(connect_mail_account.credential_ref -> 'tenant') is distinct from 'string' or (connect_mail_account.credential_ref ->> 'tenant') is distinct from (connect_mail_account.tenant)::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', connect_mail_account.tenant
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  insert into "better_supabase"."mail_accounts" as x ("tenant_id", "user_id", "provider", "address", "credential_ref", "share")
  values (connect_mail_account.tenant, auth.uid(), connect_mail_account.provider, v_address, connect_mail_account.credential_ref, coalesce(connect_mail_account.share, 'records'))
  on conflict ("tenant_id", "user_id", "address") do update set
    "provider" = excluded."provider",
    "credential_ref" = excluded."credential_ref",
    "share" = excluded."share",
    "status" = 'active',
    "sync_cursor" = case when x."provider" = excluded."provider" then x."sync_cursor" end,
    "last_error" = null,
    "updated_at" = now()
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."connect_mail_account"(uuid, text, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."connect_mail_account"(uuid, text, text, jsonb, text) to authenticated, service_role;

-- Changes who sees a mailbox's threads (share) and pauses or resumes its
-- sync; null leaves a setting as it is. Only the mailbox's member may.
create or replace function "better_supabase"."update_mail_account"(account uuid, share text, paused boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if update_mail_account.share is not null and update_mail_account.share not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  update "better_supabase"."mail_accounts" x set
    "share" = coalesce(update_mail_account.share, x."share"),
    "status" = case
      when update_mail_account.paused then 'paused'
      when update_mail_account.paused = false and x."status" = 'paused' then 'active'
      else x."status" end,
    "updated_at" = now()
  where x."id" = update_mail_account.account and x."user_id" = auth.uid() and x."status" <> 'disconnected'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."update_mail_account"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."update_mail_account"(uuid, text, boolean) to authenticated, service_role;

-- Stops syncing a mailbox. Its member or a member with mail.manage may.
-- purge deletes the mailbox with its threads and messages.
create or replace function "better_supabase"."disconnect_mail_account"(account uuid, purge boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."mail_accounts" x
  where x."id" = disconnect_mail_account.account
    and (x."user_id" = auth.uid() or coalesce(better_supabase.can('tenant', x."tenant_id", 'mail_sync.manage'), false));
  if v_row."id" is null then
    return false;
  end if;
  if coalesce(disconnect_mail_account.purge, false) then
    delete from "better_supabase"."mail_accounts" x where x."id" = v_row."id";
  else
    update "better_supabase"."mail_accounts" x set "status" = 'disconnected', "sync_cursor" = null, "updated_at" = now()
    where x."id" = v_row."id";
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."disconnect_mail_account"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."disconnect_mail_account"(uuid, boolean) to authenticated, service_role;

-- The caller's mailboxes in a tenant; with mail.manage, every member's.
create or replace function "better_supabase"."mail_accounts_of"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."mail_accounts" x
  where x."tenant_id" = mail_accounts_of.tenant
$$;
revoke execute on function "better_supabase"."mail_accounts_of"(uuid) from public, anon;
grant execute on function "better_supabase"."mail_accounts_of"(uuid) to authenticated, service_role;

-- One mailbox the caller can see, or null.
create or replace function "better_supabase"."get_mail_account"(account uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) from "better_supabase"."mail_accounts" x where x."id" = get_mail_account.account
$$;
revoke execute on function "better_supabase"."get_mail_account"(uuid) from public, anon;
grant execute on function "better_supabase"."get_mail_account"(uuid) to authenticated, service_role;

-- For the sync job: active mailboxes not synced within stale_after, the
-- longest waiting first, with their grant and cursor.
create or replace function "better_supabase"."due_mail_accounts"(max_count integer, stale_after interval)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(p) order by p."last_synced_at" nulls first, p."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."status" = 'active'
        and (x."last_synced_at" is null or x."last_synced_at" < now() - coalesce(due_mail_accounts.stale_after, interval '5 minutes'))
      order by x."last_synced_at" nulls first, x."id"
      limit least(greatest(coalesce(due_mail_accounts.max_count, 25), 1), 500)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."due_mail_accounts"(integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."due_mail_accounts"(integer, interval) to service_role;

-- For the sync job: marks a mailbox active, paused or failed with an error
-- (a failed one waits for its member to connect it again).
create or replace function "better_supabase"."set_mail_account_status"(account uuid, status text, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if set_mail_account_status.status not in ('active', 'paused', 'error') then
    raise exception 'status is active, paused or error' using errcode = '22023', hint = 'MAIL_STATUS_INVALID';
  end if;
  update "better_supabase"."mail_accounts" x set
    "status" = set_mail_account_status.status,
    "last_error" = left(set_mail_account_status.error, 1000),
    "last_synced_at" = now(),
    "updated_at" = now()
  where x."id" = set_mail_account_status.account and x."status" <> 'disconnected';
  return found;
end;
$$;
revoke execute on function "better_supabase"."set_mail_account_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."set_mail_account_status"(uuid, text, text) to service_role;

-- For the sync job: stores up to 500 provider messages on a mailbox,
-- links their threads to records and logs them, then saves the cursor the
-- next sync starts from. Returns { stored, threads }.
create or replace function "better_supabase"."ingest_mail"(account uuid, messages jsonb, next_cursor text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_item jsonb;
  v_stored jsonb;
  v_new jsonb := '[]'::jsonb;
  v_threads uuid[] := '{}';
  v_thread uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  select k."id" as id, k."tenant_id" as tenant, k."user_id" as owner into v_account
  from "better_supabase"."mail_accounts" k where k."id" = ingest_mail.account and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such connected mailbox' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(ingest_mail.messages, '[]')) <> 'array' then
    raise exception 'messages is a list' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if jsonb_array_length(coalesce(ingest_mail.messages, '[]')) > 500 then
    raise exception 'at most 500 messages per call' using errcode = '22023', hint = 'MAIL_BATCH_TOO_LARGE';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(ingest_mail.messages, '[]')) loop
    v_stored := "better_supabase"."store_mail_message"(v_account.id, v_item);
    if not ((v_stored ->> 'threadId')::uuid = any (v_threads)) then
      v_threads := v_threads || (v_stored ->> 'threadId')::uuid;
    end if;
    if (v_stored ->> 'created')::boolean then
      v_new := v_new || jsonb_build_array(v_stored || jsonb_build_object('fromAddress', lower(coalesce(v_item -> 'from' ->> 'address', v_item ->> 'from'))));
    end if;
  end loop;
  foreach v_thread in array v_threads loop
    null;
    null;
  end loop;
  for v_stored in select value from jsonb_array_elements(v_new) loop
    if v_stored ->> 'direction' = 'outbound' then
      null;
    else
      null;
    end if;
  end loop;
  update "better_supabase"."mail_accounts" x set
    "sync_cursor" = coalesce(ingest_mail.next_cursor, x."sync_cursor"),
    "last_synced_at" = now(),
    "status" = case when x."status" = 'error' then 'active' else x."status" end,
    "last_error" = null,
    "updated_at" = now()
  where x."id" = v_account.id;
  return jsonb_build_object('stored', jsonb_array_length(v_new), 'threads', coalesce(array_length(v_threads, 1), 0));
end;
$$;
revoke execute on function "better_supabase"."ingest_mail"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."ingest_mail"(uuid, jsonb, text) to service_role;

-- Records a message the caller sent from their mailbox through the provider
-- (the block's send does both), so it shows on the thread before the next
-- sync. The service role records for any mailbox, as a server-side sender
-- such as the sequences runner does. Returns the stored message.
create or replace function "better_supabase"."record_sent_mail"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_stored jsonb;
  v_thread uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select k."id" as id, k."tenant_id" as tenant, k."user_id" as owner into v_account
  from "better_supabase"."mail_accounts" k
  where k."id" = record_sent_mail.account and (k."user_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_account.tenant, 'mail_sync.send'), false) then
    raise exception 'not allowed to send mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  v_stored := "better_supabase"."store_mail_message"(v_account.id, coalesce(record_sent_mail.message, '{}'::jsonb) || '{"direction": "outbound"}'::jsonb);
  v_thread := (v_stored ->> 'threadId')::uuid;
  
  
  if (v_stored ->> 'created')::boolean then
    if jsonb_typeof(record_sent_mail.message -> 'trackedLinks') = 'array' then
      insert into "better_supabase"."mail_tracked_links" ("tenant_id", "message_id", "position", "url")
      select v_account.tenant, (v_stored ->> 'id')::uuid, (u.ord - 1)::integer, u.value #>> '{}'
      from jsonb_array_elements(record_sent_mail.message -> 'trackedLinks') with ordinality u (value, ord);
    end if;
    v_stored := v_stored || jsonb_build_object('fromAddress', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = v_account.id));
    null;
  end if;
  return (select to_jsonb(y) from "better_supabase"."mail_messages" y where y."id" = (v_stored ->> 'id')::uuid);
end;
$$;
revoke execute on function "better_supabase"."record_sent_mail"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."record_sent_mail"(uuid, jsonb) to authenticated, service_role;

-- Links a thread of the caller's mailbox to records ([{ type, id }]) by
-- hand, for senders no person matches, and logs it on them.
create or replace function "better_supabase"."link_mail_thread"(thread uuid, subjects jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_thread uuid := link_mail_thread.thread;
  v_tenant uuid;
  v_item jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant
  from "better_supabase"."mail_threads" x join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
  where x."id" = v_thread and k."user_id" = auth.uid();
  if v_tenant is null then
    raise exception 'no such thread in your mailbox' using errcode = 'P0002', hint = 'MAIL_THREAD_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(link_mail_thread.subjects, '[]')) <> 'array' then
    raise exception 'subjects must be a list of { type, id }' using errcode = '22023', hint = 'MAIL_SUBJECTS_INVALID';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(link_mail_thread.subjects, '[]')) loop
    if not false then
      raise exception 'a subject is unknown or not readable in this organization' using errcode = '42501', hint = 'MAIL_SUBJECT_FORBIDDEN';
    end if;
    insert into "better_supabase"."mail_thread_subjects" ("tenant_id", "thread_id", "subject_type", "subject_id", "source")
    values (v_tenant, v_thread, v_item ->> 'type', v_item ->> 'id', 'manual')
    on conflict ("thread_id", "subject_type", "subject_id") do update set "source" = 'manual';
  end loop;
  
  return (select to_jsonb(x) || jsonb_build_object('subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) from "better_supabase"."mail_threads" x where x."id" = v_thread);
end;
$$;
revoke execute on function "better_supabase"."link_mail_thread"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."link_mail_thread"(uuid, jsonb) to authenticated, service_role;

-- Removes a record from a thread of the caller's mailbox.
create or replace function "better_supabase"."unlink_mail_thread"(thread uuid, subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."mail_thread_subjects" s
  using "better_supabase"."mail_threads" x, "better_supabase"."mail_accounts" k
  where s."thread_id" = unlink_mail_thread.thread
    and s."subject_type" = unlink_mail_thread.subject_type and s."subject_id" = unlink_mail_thread.subject_id
    and x."id" = s."thread_id" and k."id" = x."account_id" and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."unlink_mail_thread"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."unlink_mail_thread"(uuid, text, text) to authenticated, service_role;

-- The threads the caller can see in a tenant as a keyset page, the latest
-- message first (ADR 1077). It runs as the caller. filters is { accountId
-- (a value or a list), subjectType and subjectId (the records a thread is
-- linked to), search (subject, snippet), sort (lastMessageAt, subject,
-- messageCount), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_mail_threads"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_threads.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 25), 1), 100);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('accountId') then
      raise exception 'facet is one of accountId' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'accountId' then (x."account_id"::text)::text end) as v
      from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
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
      select 1 from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'subject', 'messageCount') then
    raise exception 'sort is one of lastMessageAt, subject, messageCount' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (lower(coalesce(x."subject", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."subject", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."subject", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."subject", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."subject", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."subject", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."message_count" >= (v_after ->> 0)::integer
          and (
            (x."message_count" > (v_after ->> 0)::integer)
            or (x."message_count" = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."message_count" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."message_count", x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by x."message_count" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_mail_threads"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_mail_threads"(uuid, jsonb) to authenticated, service_role;

-- The caller's mailboxes in a tenant as a keyset page, by address; with
-- mail.manage, every member's (ADR 1077). It runs as the caller. filters is
-- { status, provider, share, userId (each a value or a list), search
-- (address), sort (address, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "better_supabase"."page_mail_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_accounts.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider', 'share') then
      raise exception 'facet is one of status, provider, share' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text when 'share' then (x."share")::text end) as v
      from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
      select 1 from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('address', 'createdAt') then
    raise exception 'sort is one of address, createdAt' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_mail_accounts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_mail_accounts"(uuid, jsonb) to authenticated, service_role;

-- A record's threads the caller can see, the latest message first. before
-- and before_id (the last thread's lastMessageAt and id) continue after the
-- last thread of the previous page.

create or replace function "better_supabase"."mail_threads_of"(subject_type text, subject_id text, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "better_supabase"."mail_threads" x
    join "better_supabase"."mail_thread_subjects" s on s."thread_id" = x."id"
    where s."subject_type" = mail_threads_of.subject_type and s."subject_id" = mail_threads_of.subject_id
      and (mail_threads_of.before is null or (x."last_message_at", x."id") < (mail_threads_of.before, coalesce(mail_threads_of.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(mail_threads_of.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "better_supabase"."mail_threads_of"(text, text, timestamptz, integer, uuid) from public, anon;
grant execute on function "better_supabase"."mail_threads_of"(text, text, timestamptz, integer, uuid) to authenticated, service_role;

-- The threads the caller can see in a tenant, or in one mailbox, the
-- latest message first; before and before_id page back as in mail_threads_of.

create or replace function "better_supabase"."list_mail_threads"(tenant uuid, account uuid, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "better_supabase"."mail_threads" x
    where x."tenant_id" = list_mail_threads.tenant
      and (list_mail_threads.account is null or x."account_id" = list_mail_threads.account)
      and (list_mail_threads.before is null or (x."last_message_at", x."id") < (list_mail_threads.before, coalesce(list_mail_threads.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(list_mail_threads.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "better_supabase"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) from public, anon;
grant execute on function "better_supabase"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) to authenticated, service_role;

-- A thread with its messages, oldest first; null when the caller can't see it.
create or replace function "better_supabase"."get_mail_thread"(thread uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) || jsonb_build_object('messages', coalesce((
    select jsonb_agg(to_jsonb(y) order by y."sent_at", y."id")
    from "better_supabase"."mail_messages" y where y."thread_id" = x."id"
  ), '[]'::jsonb))
  from "better_supabase"."mail_threads" x
  where x."id" = get_mail_thread.thread
$$;
revoke execute on function "better_supabase"."get_mail_thread"(uuid) from public, anon;
grant execute on function "better_supabase"."get_mail_thread"(uuid) to authenticated, service_role;

-- For the tracking route: records an open of the tracked message whose token
-- hashes to hash, or a click on its link at index link. Returns { messageId,
-- url } (url, the stored link, for a click), or null for an unknown token.
create or replace function "better_supabase"."track_mail"(hash text, kind text, link integer, user_agent text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_message record;
  v_url text;
  v_event uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role records tracking' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if track_mail.kind is null or track_mail.kind not in ('open', 'click') then
    raise exception 'kind is open or click' using errcode = '22023', hint = 'MAIL_TRACKING_INVALID';
  end if;
  select y."id" as id, y."tenant_id" as tenant, y."account_id" as account, y."thread_id" as thread,
    y."template_version_id" as template, y."opened_at" as opened, x."user_id" as owner
  into v_message
  from "better_supabase"."mail_messages" y join "better_supabase"."mail_accounts" x on x."id" = y."account_id"
  where y."tracking_hash" = lower(track_mail.hash) and y."direction" = 'outbound';
  if v_message.id is null then
    return null;
  end if;
  if track_mail.kind = 'click' then
    update "better_supabase"."mail_tracked_links" u set "click_count" = u."click_count" + 1
    where u."message_id" = v_message.id and u."position" = track_mail.link
    returning u."url" into v_url;
    if v_url is null then
      return null;
    end if;
  end if;
  insert into "better_supabase"."mail_tracking_events" ("tenant_id", "message_id", "kind", "position", "user_agent")
  values (v_message.tenant, v_message.id, track_mail.kind, case when track_mail.kind = 'click' then track_mail.link end, left(track_mail.user_agent, 300))
  returning "id" into v_event;
  update "better_supabase"."mail_messages" y set
    "opened_at" = coalesce(y."opened_at", now()),
    "open_count" = y."open_count" + case when track_mail.kind = 'open' then 1 else 0 end,
    "clicked_at" = case when track_mail.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
    "click_count" = y."click_count" + case when track_mail.kind = 'click' then 1 else 0 end
  where y."id" = v_message.id;
  if track_mail.kind = 'click' then
    null;
  elsif v_message.opened is null then
    null;
  end if;
  return jsonb_build_object('messageId', v_message.id, 'url', v_url);
end;
$$;
revoke execute on function "better_supabase"."track_mail"(text, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."track_mail"(text, text, integer, text) to service_role;

-- Per template version, how many messages members sent from shared
-- mailboxes since a time, and how many were opened, clicked and replied to.
create or replace function "better_supabase"."mail_template_stats"(tenant uuid, since timestamptz)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', mail_template_stats.tenant, 'mail_sync.read'), false) then
    raise exception 'not allowed to read mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('templateVersionId', p.template, 'sent', p.sent, 'opened', p.opened, 'clicked', p.clicked, 'replied', p.replied) order by p.sent desc, p.template), '[]'::jsonb)
    from (
      select y."template_version_id" as template, count(*) as sent, count(y."opened_at") as opened, count(y."clicked_at") as clicked,
        count(*) filter (where exists (
          select 1 from "better_supabase"."mail_messages" r
          where r."thread_id" = y."thread_id" and r."direction" = 'inbound' and r."sent_at" > y."sent_at"
        )) as replied
      from "better_supabase"."mail_messages" y join "better_supabase"."mail_accounts" x on x."id" = y."account_id"
      where y."tenant_id" = mail_template_stats.tenant and y."direction" = 'outbound'
        and y."template_version_id" is not null
        and (x."share" = 'records' or x."user_id" = auth.uid())
        and (mail_template_stats.since is null or y."sent_at" >= mail_template_stats.since)
      group by y."template_version_id"
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."mail_template_stats"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."mail_template_stats"(uuid, timestamptz) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."mail_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_threads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_threads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_threads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_threads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_messages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_messages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_messages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_messages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_tracked_links" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_tracked_links" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_tracked_links" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_tracked_links" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_tracking_events" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_tracking_events" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_tracking_events" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_tracking_events" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_thread_subjects" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_thread_subjects" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_thread_subjects" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_thread_subjects" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "mail_messages_tenant_idx" on "better_supabase"."mail_messages" ("tenant_id");
create index "mail_tracked_links_tenant_idx" on "better_supabase"."mail_tracked_links" ("tenant_id");
create index "mail_tracking_events_tenant_idx" on "better_supabase"."mail_tracking_events" ("tenant_id");
create index "mail_thread_subjects_tenant_idx" on "better_supabase"."mail_thread_subjects" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."mail_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."mail_threads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- blocks.mail-sync.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."mail_thread_visible"(thread uuid)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."mail_thread_visible"($1) $$;
revoke execute on function "api"."mail_thread_visible"(uuid) from public, anon;
grant execute on function "api"."mail_thread_visible"(uuid) to authenticated, service_role;

create or replace function "api"."connect_mail_account"(tenant uuid, provider text, address text, credential_ref jsonb, share text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."connect_mail_account"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."connect_mail_account"(uuid, text, text, jsonb, text) from public, anon;
grant execute on function "api"."connect_mail_account"(uuid, text, text, jsonb, text) to authenticated, service_role;

create or replace function "api"."update_mail_account"(account uuid, share text, paused boolean)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."update_mail_account"($1, $2, $3) $$;
revoke execute on function "api"."update_mail_account"(uuid, text, boolean) from public, anon;
grant execute on function "api"."update_mail_account"(uuid, text, boolean) to authenticated, service_role;

create or replace function "api"."disconnect_mail_account"(account uuid, purge boolean)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."disconnect_mail_account"($1, $2) $$;
revoke execute on function "api"."disconnect_mail_account"(uuid, boolean) from public, anon;
grant execute on function "api"."disconnect_mail_account"(uuid, boolean) to authenticated, service_role;

create or replace function "api"."mail_accounts_of"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."mail_accounts_of"($1) $$;
revoke execute on function "api"."mail_accounts_of"(uuid) from public, anon;
grant execute on function "api"."mail_accounts_of"(uuid) to authenticated, service_role;

create or replace function "api"."get_mail_account"(account uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_mail_account"($1) $$;
revoke execute on function "api"."get_mail_account"(uuid) from public, anon;
grant execute on function "api"."get_mail_account"(uuid) to authenticated, service_role;

create or replace function "api"."due_mail_accounts"(max_count integer, stale_after interval)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."due_mail_accounts"($1, $2) $$;
revoke execute on function "api"."due_mail_accounts"(integer, interval) from public, anon, authenticated;
grant execute on function "api"."due_mail_accounts"(integer, interval) to service_role;

create or replace function "api"."set_mail_account_status"(account uuid, status text, error text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."set_mail_account_status"($1, $2, $3) $$;
revoke execute on function "api"."set_mail_account_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "api"."set_mail_account_status"(uuid, text, text) to service_role;

create or replace function "api"."ingest_mail"(account uuid, messages jsonb, next_cursor text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."ingest_mail"($1, $2, $3) $$;
revoke execute on function "api"."ingest_mail"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "api"."ingest_mail"(uuid, jsonb, text) to service_role;

create or replace function "api"."record_sent_mail"(account uuid, message jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."record_sent_mail"($1, $2) $$;
revoke execute on function "api"."record_sent_mail"(uuid, jsonb) from public, anon;
grant execute on function "api"."record_sent_mail"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."link_mail_thread"(thread uuid, subjects jsonb)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."link_mail_thread"($1, $2) $$;
revoke execute on function "api"."link_mail_thread"(uuid, jsonb) from public, anon;
grant execute on function "api"."link_mail_thread"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."unlink_mail_thread"(thread uuid, subject_type text, subject_id text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."unlink_mail_thread"($1, $2, $3) $$;
revoke execute on function "api"."unlink_mail_thread"(uuid, text, text) from public, anon;
grant execute on function "api"."unlink_mail_thread"(uuid, text, text) to authenticated, service_role;

create or replace function "api"."page_mail_threads"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_mail_threads"($1, $2) $$;
revoke execute on function "api"."page_mail_threads"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_mail_threads"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."page_mail_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."page_mail_accounts"($1, $2) $$;
revoke execute on function "api"."page_mail_accounts"(uuid, jsonb) from public, anon;
grant execute on function "api"."page_mail_accounts"(uuid, jsonb) to authenticated, service_role;

create or replace function "api"."mail_threads_of"(subject_type text, subject_id text, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."mail_threads_of"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."mail_threads_of"(text, text, timestamptz, integer, uuid) from public, anon;
grant execute on function "api"."mail_threads_of"(text, text, timestamptz, integer, uuid) to authenticated, service_role;

create or replace function "api"."list_mail_threads"(tenant uuid, account uuid, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."list_mail_threads"($1, $2, $3, $4, $5) $$;
revoke execute on function "api"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) from public, anon;
grant execute on function "api"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) to authenticated, service_role;

create or replace function "api"."get_mail_thread"(thread uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."get_mail_thread"($1) $$;
revoke execute on function "api"."get_mail_thread"(uuid) from public, anon;
grant execute on function "api"."get_mail_thread"(uuid) to authenticated, service_role;

create or replace function "api"."track_mail"(hash text, kind text, link integer, user_agent text)
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."track_mail"($1, $2, $3, $4) $$;
revoke execute on function "api"."track_mail"(text, text, integer, text) from public, anon, authenticated;
grant execute on function "api"."track_mail"(text, text, integer, text) to service_role;

create or replace function "api"."mail_template_stats"(tenant uuid, since timestamptz)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."mail_template_stats"($1, $2) $$;
revoke execute on function "api"."mail_template_stats"(uuid, timestamptz) from public, anon;
grant execute on function "api"."mail_template_stats"(uuid, timestamptz) to authenticated, service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block-data mail-sync
-- @bsb-hash sha256:aab0799680301f4c069c433816d1bf08c74a3b113b05b9e2fe6c09f0263afe71
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mail-sync', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block mail-sync@3 managed
-- @bsb-hash sha256:65e624d8e9de43f24f749b2570224e1bc3d29fd9eb8e99bc9d9948d1452594b1
-- Gmail, Outlook and other mailboxes synced per member through their own OAuth grant: threads and messages linked to the people and companies they involve, logged as email activities, and a record of the mail members send, with opens and clicks per message and per template version.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Gmail, Outlook and other mailboxes synced per member: threads and messages
-- linked to the people and companies they involve, logged as activities.
-- better_supabase.mail_accounts is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."mail_accounts" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."mail_accounts" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."mail_accounts" add column if not exists "user_id" uuid references auth.users (id) on delete cascade;
alter table "better_supabase"."mail_accounts" add column if not exists "provider" text constraint bsb_mail_accounts_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$');
alter table "better_supabase"."mail_accounts" add column if not exists "address" text constraint bsb_mail_accounts_address_check check ("address" = lower("address") and "address" ~ '^[^@[:space:]]+@[^@[:space:]]+$');
alter table "better_supabase"."mail_accounts" add column if not exists "credential_ref" jsonb constraint bsb_mail_accounts_credential_ref_check check (jsonb_typeof("credential_ref") = 'object');
alter table "better_supabase"."mail_accounts" add column if not exists "share" text not null default 'records' constraint bsb_mail_accounts_share_check check ("share" in ('records', 'private'));
alter table "better_supabase"."mail_accounts" add column if not exists "status" text not null default 'active' constraint bsb_mail_accounts_status_check check ("status" in ('active', 'paused', 'error', 'disconnected'));
alter table "better_supabase"."mail_accounts" add column if not exists "sync_cursor" text;
alter table "better_supabase"."mail_accounts" add column if not exists "last_synced_at" timestamptz;
alter table "better_supabase"."mail_accounts" add column if not exists "last_error" text;
alter table "better_supabase"."mail_accounts" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."mail_accounts" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "mail_accounts_id_idx" on "better_supabase"."mail_accounts" ("id");
create unique index if not exists "bsb_mail_accounts_address_key" on "better_supabase"."mail_accounts" ("tenant_id", "user_id", "address");
create index if not exists mail_accounts_user_idx on "better_supabase"."mail_accounts" ("user_id");
create index if not exists mail_accounts_due_idx on "better_supabase"."mail_accounts" ("last_synced_at" nulls first) where "status" = 'active';
alter table "better_supabase"."mail_accounts" enable row level security;
grant select on "better_supabase"."mail_accounts" to authenticated;
grant all on "better_supabase"."mail_accounts" to service_role;
-- better_supabase.mail_threads is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."mail_threads" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."mail_threads" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."mail_threads" add column if not exists "account_id" uuid references "better_supabase"."mail_accounts" ("id") on delete cascade;
alter table "better_supabase"."mail_threads" add column if not exists "external_id" text;
alter table "better_supabase"."mail_threads" add column if not exists "subject" text;
alter table "better_supabase"."mail_threads" add column if not exists "snippet" text;
alter table "better_supabase"."mail_threads" add column if not exists "last_message_at" timestamptz;
alter table "better_supabase"."mail_threads" add column if not exists "message_count" integer not null default 0;
alter table "better_supabase"."mail_threads" add column if not exists "activity_id" uuid;
alter table "better_supabase"."mail_threads" add column if not exists "created_at" timestamptz not null default now();
alter table "better_supabase"."mail_threads" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "mail_threads_id_idx" on "better_supabase"."mail_threads" ("id");
create unique index if not exists "bsb_mail_threads_external_key" on "better_supabase"."mail_threads" ("account_id", "external_id");
create index if not exists mail_threads_tenant_recent_idx on "better_supabase"."mail_threads" ("tenant_id", "last_message_at" desc, "id" desc);
create index if not exists mail_threads_activity_idx on "better_supabase"."mail_threads" ("activity_id") where "activity_id" is not null;
alter table "better_supabase"."mail_threads" enable row level security;
grant select on "better_supabase"."mail_threads" to authenticated;
grant all on "better_supabase"."mail_threads" to service_role;
-- better_supabase.mail_messages is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."mail_messages" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."mail_messages" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."mail_messages" add column if not exists "account_id" uuid references "better_supabase"."mail_accounts" ("id") on delete cascade;
alter table "better_supabase"."mail_messages" add column if not exists "thread_id" uuid references "better_supabase"."mail_threads" ("id") on delete cascade;
alter table "better_supabase"."mail_messages" add column if not exists "external_id" text;
alter table "better_supabase"."mail_messages" add column if not exists "rfc_message_id" text;
alter table "better_supabase"."mail_messages" add column if not exists "direction" text constraint bsb_mail_messages_direction_check check ("direction" in ('inbound', 'outbound'));
alter table "better_supabase"."mail_messages" add column if not exists "from_address" text;
alter table "better_supabase"."mail_messages" add column if not exists "from_name" text;
alter table "better_supabase"."mail_messages" add column if not exists "to_addresses" text[] not null default '{}';
alter table "better_supabase"."mail_messages" add column if not exists "cc_addresses" text[] not null default '{}';
alter table "better_supabase"."mail_messages" add column if not exists "subject" text;
alter table "better_supabase"."mail_messages" add column if not exists "snippet" text;
alter table "better_supabase"."mail_messages" add column if not exists "body_text" text;
alter table "better_supabase"."mail_messages" add column if not exists "body_html" text;
alter table "better_supabase"."mail_messages" add column if not exists "sent_at" timestamptz;
alter table "better_supabase"."mail_messages" add column if not exists "template_version_id" uuid;
alter table "better_supabase"."mail_messages" add column if not exists "tracking_hash" text constraint bsb_mail_messages_tracking_hash_check check ("tracking_hash" ~ '^[0-9a-f]{64}$');
alter table "better_supabase"."mail_messages" add column if not exists "opened_at" timestamptz;
alter table "better_supabase"."mail_messages" add column if not exists "open_count" integer not null default 0;
alter table "better_supabase"."mail_messages" add column if not exists "clicked_at" timestamptz;
alter table "better_supabase"."mail_messages" add column if not exists "click_count" integer not null default 0;
alter table "better_supabase"."mail_messages" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "mail_messages_id_idx" on "better_supabase"."mail_messages" ("id");
create index if not exists mail_messages_thread_idx on "better_supabase"."mail_messages" ("thread_id", "sent_at");
create index if not exists mail_messages_rfc_idx on "better_supabase"."mail_messages" ("account_id", "rfc_message_id") where "rfc_message_id" is not null;
create unique index if not exists mail_messages_tracking_idx on "better_supabase"."mail_messages" ("tracking_hash") where "tracking_hash" is not null;
create index if not exists mail_messages_template_idx on "better_supabase"."mail_messages" ("tenant_id", "template_version_id") where "template_version_id" is not null;
alter table "better_supabase"."mail_messages" enable row level security;
grant select on "better_supabase"."mail_messages" to authenticated;
grant all on "better_supabase"."mail_messages" to service_role;
-- better_supabase.mail_tracked_links is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."mail_tracked_links" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."mail_tracked_links" add column if not exists "message_id" uuid references "better_supabase"."mail_messages" ("id") on delete cascade;
alter table "better_supabase"."mail_tracked_links" add column if not exists "position" integer constraint bsb_mail_tracked_links_position_check check ("position" >= 0);
alter table "better_supabase"."mail_tracked_links" add column if not exists "url" text constraint bsb_mail_tracked_links_url_check check ("url" ~* '^https?://' and length("url") <= 2048);
alter table "better_supabase"."mail_tracked_links" add column if not exists "click_count" integer not null default 0;
alter table "better_supabase"."mail_tracked_links" add column if not exists "created_at" timestamptz not null default now();
create index if not exists "mail_tracked_links_message_id_idx" on "better_supabase"."mail_tracked_links" ("message_id");
alter table "better_supabase"."mail_tracked_links" enable row level security;
grant select on "better_supabase"."mail_tracked_links" to authenticated;
grant all on "better_supabase"."mail_tracked_links" to service_role;
-- better_supabase.mail_tracking_events is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."mail_tracking_events" add column if not exists "id" uuid default gen_random_uuid();
alter table "better_supabase"."mail_tracking_events" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."mail_tracking_events" add column if not exists "message_id" uuid references "better_supabase"."mail_messages" ("id") on delete cascade;
alter table "better_supabase"."mail_tracking_events" add column if not exists "kind" text constraint bsb_mail_tracking_events_kind_check check ("kind" in ('open', 'click'));
alter table "better_supabase"."mail_tracking_events" add column if not exists "position" integer;
alter table "better_supabase"."mail_tracking_events" add column if not exists "user_agent" text constraint bsb_mail_tracking_events_user_agent_check check (length("user_agent") <= 300);
alter table "better_supabase"."mail_tracking_events" add column if not exists "occurred_at" timestamptz not null default now();
create index if not exists "mail_tracking_events_id_idx" on "better_supabase"."mail_tracking_events" ("id");
create index if not exists mail_tracking_events_message_idx on "better_supabase"."mail_tracking_events" ("message_id", "occurred_at");
alter table "better_supabase"."mail_tracking_events" enable row level security;
grant select on "better_supabase"."mail_tracking_events" to authenticated;
grant all on "better_supabase"."mail_tracking_events" to service_role;
-- better_supabase.mail_thread_subjects is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."mail_thread_subjects" add column if not exists "tenant_id" uuid;
alter table "better_supabase"."mail_thread_subjects" add column if not exists "thread_id" uuid references "better_supabase"."mail_threads" ("id") on delete cascade;
alter table "better_supabase"."mail_thread_subjects" add column if not exists "subject_type" text;
alter table "better_supabase"."mail_thread_subjects" add column if not exists "subject_id" text;
alter table "better_supabase"."mail_thread_subjects" add column if not exists "source" text not null default 'match' constraint bsb_mail_thread_subjects_source_check check ("source" in ('match', 'manual'));
alter table "better_supabase"."mail_thread_subjects" add column if not exists "created_at" timestamptz not null default now();
create unique index if not exists "bsb_mail_thread_subjects_subject_key" on "better_supabase"."mail_thread_subjects" ("thread_id", "subject_type", "subject_id");
create index if not exists mail_thread_subjects_subject_idx on "better_supabase"."mail_thread_subjects" ("subject_type", "subject_id");
alter table "better_supabase"."mail_thread_subjects" enable row level security;
grant select on "better_supabase"."mail_thread_subjects" to authenticated;
grant all on "better_supabase"."mail_thread_subjects" to service_role;

-- Whether the caller may read a thread: its mailbox is theirs, or the mailbox
-- shares with records and the caller can read one of the thread's records.
create or replace function "better_supabase"."mail_thread_visible"(thread uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."mail_threads" x
    join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
    where x."id" = $1
      and (k."user_id" = auth.uid() or (
        k."share" = 'records'
        and coalesce(better_supabase.can('tenant', x."tenant_id", 'mail_sync.read'), false)
        and exists (
          select 1 from "better_supabase"."mail_thread_subjects" s
          where s."thread_id" = x."id"
            and "better_supabase"."can_subject"(s."subject_type", s."subject_id", 'read')
        )
      ))
  )
$$;
revoke execute on function "better_supabase"."mail_thread_visible"(uuid) from public, anon;
grant execute on function "better_supabase"."mail_thread_visible"(uuid) to authenticated, service_role;

create policy bsb_mail_accounts_select on "better_supabase"."mail_accounts"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))));
create policy bsb_mail_threads_select on "better_supabase"."mail_threads"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("id"));
create policy bsb_mail_messages_select on "better_supabase"."mail_messages"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("thread_id"));
create policy bsb_mail_thread_subjects_select on "better_supabase"."mail_thread_subjects"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("thread_id"));
create policy bsb_mail_tracked_links_select on "better_supabase"."mail_tracked_links"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")));
create policy bsb_mail_tracking_events_select on "better_supabase"."mail_tracking_events"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")));


-- Stores a message on its account: message is { externalId, threadId,
-- messageId, direction, from: { address, name }, to, cc, subject, snippet,
-- text, html, sentAt, templateVersionId, trackingHash }. Returns { id, threadId, created, direction }.
create or replace function "better_supabase"."store_mail_message"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account record;
  v_external text := nullif(trim(store_mail_message.message ->> 'externalId'), '');
  v_thread_ref text := coalesce(nullif(trim(store_mail_message.message ->> 'threadId'), ''), nullif(trim(store_mail_message.message ->> 'externalId'), ''));
  v_rfc text := nullif(trim(store_mail_message.message ->> 'messageId'), '');
  v_from text := lower(coalesce(nullif(trim(store_mail_message.message -> 'from' ->> 'address'), ''), case when jsonb_typeof(store_mail_message.message -> 'from') = 'string' then nullif(trim(store_mail_message.message ->> 'from'), '') end));
  v_direction text := nullif(trim(store_mail_message.message ->> 'direction'), '');
  v_template text := nullif(trim(store_mail_message.message ->> 'templateVersionId'), '');
  v_hash text := lower(nullif(trim(store_mail_message.message ->> 'trackingHash'), ''));
  v_sent timestamptz;
  v_thread uuid;
  v_id uuid;
begin
  select k."id" as id, k."tenant_id" as tenant, k."address" as address into v_account
  from "better_supabase"."mail_accounts" k where k."id" = store_mail_message.account;
  if jsonb_typeof(store_mail_message.message) <> 'object' or v_external is null or nullif(trim(store_mail_message.message ->> 'sentAt'), '') is null then
    raise exception 'a message needs an externalId and a sentAt' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if v_template is not null and v_template !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'templateVersionId is a uuid' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  v_sent := (nullif(trim(store_mail_message.message ->> 'sentAt'), ''))::timestamptz;
  v_direction := coalesce(v_direction, case when v_from = v_account.address then 'outbound' else 'inbound' end);
  if v_direction not in ('inbound', 'outbound') then
    raise exception 'direction is inbound or outbound' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  insert into "better_supabase"."mail_threads" ("tenant_id", "account_id", "external_id")
  values (v_account.tenant, v_account.id, v_thread_ref)
  on conflict ("account_id", "external_id") do update set "updated_at" = now()
  returning "id" into v_thread;
  select y."id" into v_id from "better_supabase"."mail_messages" y
  where y."account_id" = v_account.id
    and (y."external_id" = v_external or (v_rfc is not null and y."rfc_message_id" = v_rfc))
  order by y."external_id" = v_external desc
  limit 1;
  if v_id is not null then
    update "better_supabase"."mail_messages" y set "external_id" = v_external, "rfc_message_id" = coalesce(v_rfc, y."rfc_message_id")
    where y."id" = v_id
      and not exists (select 1 from "better_supabase"."mail_messages" z where z."account_id" = v_account.id and z."external_id" = v_external and z."id" <> v_id);
    return jsonb_build_object('id', v_id, 'threadId', (select y."thread_id" from "better_supabase"."mail_messages" y where y."id" = v_id), 'created', false, 'direction', v_direction);
  end if;
  insert into "better_supabase"."mail_messages" ("tenant_id", "account_id", "thread_id", "external_id", "rfc_message_id", "direction",
    "from_address", "from_name", "to_addresses", "cc_addresses", "subject", "snippet", "body_text", "body_html", "sent_at",
    "template_version_id", "tracking_hash")
  values (v_account.tenant, v_account.id, v_thread, v_external, v_rfc, better_supabase.as_column_type(v_direction, (null::"better_supabase"."mail_messages")."direction"),
    v_from, nullif(trim(store_mail_message.message -> 'from' ->> 'name'), ''), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'to') = 'array' then store_mail_message.message -> 'to' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'cc') = 'array' then store_mail_message.message -> 'cc' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'),
    nullif(trim(store_mail_message.message ->> 'subject'), ''), left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500), store_mail_message.message ->> 'text', store_mail_message.message ->> 'html', v_sent,
    v_template::uuid, case when v_direction = 'outbound' then v_hash end)
  returning "id" into v_id;
  update "better_supabase"."mail_threads" x set
    "subject" = coalesce(x."subject", nullif(trim(store_mail_message.message ->> 'subject'), '')),
    "snippet" = case when x."last_message_at" is null or v_sent >= x."last_message_at" then left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500) else x."snippet" end,
    "last_message_at" = greatest(x."last_message_at", v_sent),
    "message_count" = x."message_count" + 1,
    "updated_at" = now()
  where x."id" = v_thread;
  return jsonb_build_object('id', v_id, 'threadId', v_thread, 'created', true, 'direction', v_direction);
end;
$$;
revoke execute on function "better_supabase"."store_mail_message"(uuid, jsonb) from public, anon, authenticated;

-- Connects the caller's mailbox: credential_ref names the OAuth grant the
-- app stored for them. share is records (members who can read a linked
-- record see its threads) or private. Connecting again updates the grant.
create or replace function "better_supabase"."connect_mail_account"(tenant uuid, provider text, address text, credential_ref jsonb, share text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."mail_accounts";
  v_address text := lower(trim(connect_mail_account.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null or not coalesce(better_supabase.can('tenant', connect_mail_account.tenant, 'mail_sync.connect'), false) then
    raise exception 'not allowed to connect a mailbox' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if connect_mail_account.provider is null or connect_mail_account.provider !~ '^[a-z][a-z0-9-]{0,39}$' then
    raise exception 'provider is a lowercase name' using errcode = '22023', hint = 'MAIL_PROVIDER_INVALID';
  end if;
  if v_address is null or v_address !~ '^[^@[:space:]]+@[^@[:space:]]+$' then
    raise exception 'address is an email address' using errcode = '22023', hint = 'MAIL_ADDRESS_INVALID';
  end if;
  if coalesce(connect_mail_account.share, 'records') not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  if jsonb_typeof(connect_mail_account.credential_ref) is distinct from 'object' then
    raise exception 'credential_ref is a credential reference' using errcode = '22023', hint = 'MAIL_CREDENTIAL_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and connect_mail_account.credential_ref is not null and jsonb_typeof(connect_mail_account.credential_ref) <> 'null'
    and (jsonb_typeof(connect_mail_account.credential_ref -> 'tenant') is distinct from 'string' or (connect_mail_account.credential_ref ->> 'tenant') is distinct from (connect_mail_account.tenant)::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', connect_mail_account.tenant
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  insert into "better_supabase"."mail_accounts" as x ("tenant_id", "user_id", "provider", "address", "credential_ref", "share")
  values (connect_mail_account.tenant, auth.uid(), connect_mail_account.provider, v_address, connect_mail_account.credential_ref, better_supabase.as_column_type(coalesce(connect_mail_account.share, 'records'), (null::"better_supabase"."mail_accounts")."share"))
  on conflict ("tenant_id", "user_id", "address") do update set
    "provider" = excluded."provider",
    "credential_ref" = excluded."credential_ref",
    "share" = excluded."share",
    "status" = 'active',
    "sync_cursor" = case when x."provider" = excluded."provider" then x."sync_cursor" end,
    "last_error" = null,
    "updated_at" = now()
  returning * into v_row;
  null;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'user_id', v_row."user_id", 'provider', v_row."provider", 'address', v_row."address", 'credential_ref', v_row."credential_ref", 'share', v_row."share", 'status', v_row."status", 'sync_cursor', v_row."sync_cursor", 'last_synced_at', v_row."last_synced_at", 'last_error', v_row."last_error", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."connect_mail_account"(uuid, text, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."connect_mail_account"(uuid, text, text, jsonb, text) to authenticated, service_role;

-- Changes who sees a mailbox's threads (share) and pauses or resumes its
-- sync; null leaves a setting as it is. Only the mailbox's member may.
create or replace function "better_supabase"."update_mail_account"(account uuid, share text, paused boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if update_mail_account.share is not null and update_mail_account.share not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  update "better_supabase"."mail_accounts" x set
    "share" = coalesce(better_supabase.as_column_type(update_mail_account.share, (null::"better_supabase"."mail_accounts")."share"), x."share"),
    "status" = case
      when update_mail_account.paused then 'paused'
      when update_mail_account.paused = false and x."status" = 'paused' then 'active'
      else x."status" end,
    "updated_at" = now()
  where x."id" = update_mail_account.account and x."user_id" = auth.uid() and x."status" <> 'disconnected'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  return jsonb_build_object('id', v_row."id", 'tenant_id', v_row."tenant_id", 'user_id', v_row."user_id", 'provider', v_row."provider", 'address', v_row."address", 'credential_ref', v_row."credential_ref", 'share', v_row."share", 'status', v_row."status", 'sync_cursor', v_row."sync_cursor", 'last_synced_at', v_row."last_synced_at", 'last_error', v_row."last_error", 'created_at', v_row."created_at", 'updated_at', v_row."updated_at");
end;
$$;
revoke execute on function "better_supabase"."update_mail_account"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."update_mail_account"(uuid, text, boolean) to authenticated, service_role;

-- Stops syncing a mailbox. Its member or a member with mail.manage may.
-- purge deletes the mailbox with its threads and messages.
create or replace function "better_supabase"."disconnect_mail_account"(account uuid, purge boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."mail_accounts" x
  where x."id" = disconnect_mail_account.account
    and (x."user_id" = auth.uid() or coalesce(better_supabase.can('tenant', x."tenant_id", 'mail_sync.manage'), false));
  if v_row."id" is null then
    return false;
  end if;
  if coalesce(disconnect_mail_account.purge, false) then
    delete from "better_supabase"."mail_accounts" x where x."id" = v_row."id";
  else
    update "better_supabase"."mail_accounts" x set "status" = 'disconnected', "sync_cursor" = null, "updated_at" = now()
    where x."id" = v_row."id";
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."disconnect_mail_account"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."disconnect_mail_account"(uuid, boolean) to authenticated, service_role;

-- The caller's mailboxes in a tenant; with mail.manage, every member's.
create or replace function "better_supabase"."mail_accounts_of"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'user_id', x."user_id", 'provider', x."provider", 'address', x."address", 'credential_ref', x."credential_ref", 'share', x."share", 'status', x."status", 'sync_cursor', x."sync_cursor", 'last_synced_at', x."last_synced_at", 'last_error', x."last_error", 'created_at', x."created_at", 'updated_at', x."updated_at") order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."mail_accounts" x
  where x."tenant_id" = mail_accounts_of.tenant
$$;
revoke execute on function "better_supabase"."mail_accounts_of"(uuid) from public, anon;
grant execute on function "better_supabase"."mail_accounts_of"(uuid) to authenticated, service_role;

-- One mailbox the caller can see, or null.
create or replace function "better_supabase"."get_mail_account"(account uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'user_id', x."user_id", 'provider', x."provider", 'address', x."address", 'credential_ref', x."credential_ref", 'share', x."share", 'status', x."status", 'sync_cursor', x."sync_cursor", 'last_synced_at', x."last_synced_at", 'last_error', x."last_error", 'created_at', x."created_at", 'updated_at', x."updated_at") from "better_supabase"."mail_accounts" x where x."id" = get_mail_account.account
$$;
revoke execute on function "better_supabase"."get_mail_account"(uuid) from public, anon;
grant execute on function "better_supabase"."get_mail_account"(uuid) to authenticated, service_role;

-- For the sync job: active mailboxes not synced within stale_after, the
-- longest waiting first, with their grant and cursor.
create or replace function "better_supabase"."due_mail_accounts"(max_count integer, stale_after interval)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('id', p."id", 'tenant_id', p."tenant_id", 'user_id', p."user_id", 'provider', p."provider", 'address', p."address", 'credential_ref', p."credential_ref", 'share', p."share", 'status', p."status", 'sync_cursor', p."sync_cursor", 'last_synced_at', p."last_synced_at", 'last_error', p."last_error", 'created_at', p."created_at", 'updated_at', p."updated_at") order by p."last_synced_at" nulls first, p."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."status" = 'active'
        and (x."last_synced_at" is null or x."last_synced_at" < now() - coalesce(due_mail_accounts.stale_after, interval '5 minutes'))
      order by x."last_synced_at" nulls first, x."id"
      limit least(greatest(coalesce(due_mail_accounts.max_count, 25), 1), 500)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."due_mail_accounts"(integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."due_mail_accounts"(integer, interval) to service_role;

-- For the sync job: marks a mailbox active, paused or failed with an error
-- (a failed one waits for its member to connect it again).
create or replace function "better_supabase"."set_mail_account_status"(account uuid, status text, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if set_mail_account_status.status not in ('active', 'paused', 'error') then
    raise exception 'status is active, paused or error' using errcode = '22023', hint = 'MAIL_STATUS_INVALID';
  end if;
  update "better_supabase"."mail_accounts" x set
    "status" = better_supabase.as_column_type(set_mail_account_status.status, (null::"better_supabase"."mail_accounts")."status"),
    "last_error" = left(set_mail_account_status.error, 1000),
    "last_synced_at" = now(),
    "updated_at" = now()
  where x."id" = set_mail_account_status.account and x."status" <> 'disconnected';
  return found;
end;
$$;
revoke execute on function "better_supabase"."set_mail_account_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."set_mail_account_status"(uuid, text, text) to service_role;

-- For the sync job: stores up to 500 provider messages on a mailbox,
-- links their threads to records and logs them, then saves the cursor the
-- next sync starts from. Returns { stored, threads }.
create or replace function "better_supabase"."ingest_mail"(account uuid, messages jsonb, next_cursor text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_item jsonb;
  v_stored jsonb;
  v_new jsonb := '[]'::jsonb;
  v_threads uuid[] := '{}';
  v_thread uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  select k."id" as id, k."tenant_id" as tenant, k."user_id" as owner into v_account
  from "better_supabase"."mail_accounts" k where k."id" = ingest_mail.account and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such connected mailbox' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(ingest_mail.messages, '[]')) <> 'array' then
    raise exception 'messages is a list' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if jsonb_array_length(coalesce(ingest_mail.messages, '[]')) > 500 then
    raise exception 'at most 500 messages per call' using errcode = '22023', hint = 'MAIL_BATCH_TOO_LARGE';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(ingest_mail.messages, '[]')) loop
    v_stored := "better_supabase"."store_mail_message"(v_account.id, v_item);
    if not ((v_stored ->> 'threadId')::uuid = any (v_threads)) then
      v_threads := v_threads || (v_stored ->> 'threadId')::uuid;
    end if;
    if (v_stored ->> 'created')::boolean then
      v_new := v_new || jsonb_build_array(v_stored || jsonb_build_object('fromAddress', lower(coalesce(v_item -> 'from' ->> 'address', v_item ->> 'from'))));
    end if;
  end loop;
  foreach v_thread in array v_threads loop
    null;
    null;
  end loop;
  for v_stored in select value from jsonb_array_elements(v_new) loop
    if v_stored ->> 'direction' = 'outbound' then
      null;
    else
      null;
    end if;
  end loop;
  update "better_supabase"."mail_accounts" x set
    "sync_cursor" = coalesce(ingest_mail.next_cursor, x."sync_cursor"),
    "last_synced_at" = now(),
    "status" = case when x."status" = 'error' then 'active' else x."status" end,
    "last_error" = null,
    "updated_at" = now()
  where x."id" = v_account.id;
  return jsonb_build_object('stored', jsonb_array_length(v_new), 'threads', coalesce(array_length(v_threads, 1), 0));
end;
$$;
revoke execute on function "better_supabase"."ingest_mail"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."ingest_mail"(uuid, jsonb, text) to service_role;

-- Records a message the caller sent from their mailbox through the provider
-- (the block's send does both), so it shows on the thread before the next
-- sync. The service role records for any mailbox, as a server-side sender
-- such as the sequences runner does. Returns the stored message.
create or replace function "better_supabase"."record_sent_mail"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_stored jsonb;
  v_thread uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select k."id" as id, k."tenant_id" as tenant, k."user_id" as owner into v_account
  from "better_supabase"."mail_accounts" k
  where k."id" = record_sent_mail.account and (k."user_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_account.tenant, 'mail_sync.send'), false) then
    raise exception 'not allowed to send mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  v_stored := "better_supabase"."store_mail_message"(v_account.id, coalesce(record_sent_mail.message, '{}'::jsonb) || '{"direction": "outbound"}'::jsonb);
  v_thread := (v_stored ->> 'threadId')::uuid;
  
  
  if (v_stored ->> 'created')::boolean then
    if jsonb_typeof(record_sent_mail.message -> 'trackedLinks') = 'array' then
      insert into "better_supabase"."mail_tracked_links" ("tenant_id", "message_id", "position", "url")
      select v_account.tenant, (v_stored ->> 'id')::uuid, (u.ord - 1)::integer, u.value #>> '{}'
      from jsonb_array_elements(record_sent_mail.message -> 'trackedLinks') with ordinality u (value, ord);
    end if;
    v_stored := v_stored || jsonb_build_object('fromAddress', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = v_account.id));
    null;
  end if;
  return (select jsonb_build_object('id', y."id", 'tenant_id', y."tenant_id", 'account_id', y."account_id", 'thread_id', y."thread_id", 'external_id', y."external_id", 'rfc_message_id', y."rfc_message_id", 'direction', y."direction", 'from_address', y."from_address", 'from_name', y."from_name", 'to_addresses', y."to_addresses", 'cc_addresses', y."cc_addresses", 'subject', y."subject", 'snippet', y."snippet", 'body_text', y."body_text", 'body_html', y."body_html", 'sent_at', y."sent_at", 'template_version_id', y."template_version_id", 'tracking_hash', y."tracking_hash", 'opened_at', y."opened_at", 'open_count', y."open_count", 'clicked_at', y."clicked_at", 'click_count', y."click_count", 'created_at', y."created_at") from "better_supabase"."mail_messages" y where y."id" = (v_stored ->> 'id')::uuid);
end;
$$;
revoke execute on function "better_supabase"."record_sent_mail"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."record_sent_mail"(uuid, jsonb) to authenticated, service_role;

-- Links a thread of the caller's mailbox to records ([{ type, id }]) by
-- hand, for senders no person matches, and logs it on them.
create or replace function "better_supabase"."link_mail_thread"(thread uuid, subjects jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_thread uuid := link_mail_thread.thread;
  v_tenant uuid;
  v_item jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."tenant_id" into v_tenant
  from "better_supabase"."mail_threads" x join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
  where x."id" = v_thread and k."user_id" = auth.uid();
  if v_tenant is null then
    raise exception 'no such thread in your mailbox' using errcode = 'P0002', hint = 'MAIL_THREAD_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(link_mail_thread.subjects, '[]')) <> 'array' then
    raise exception 'subjects must be a list of { type, id }' using errcode = '22023', hint = 'MAIL_SUBJECTS_INVALID';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(link_mail_thread.subjects, '[]')) loop
    if not false then
      raise exception 'a subject is unknown or not readable in this organization' using errcode = '42501', hint = 'MAIL_SUBJECT_FORBIDDEN';
    end if;
    insert into "better_supabase"."mail_thread_subjects" ("tenant_id", "thread_id", "subject_type", "subject_id", "source")
    values (v_tenant, v_thread, v_item ->> 'type', v_item ->> 'id', better_supabase.as_column_type('manual', (null::"better_supabase"."mail_thread_subjects")."source"))
    on conflict ("thread_id", "subject_type", "subject_id") do update set "source" = better_supabase.as_column_type('manual', (null::"better_supabase"."mail_thread_subjects")."source");
  end loop;
  
  return (select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) from "better_supabase"."mail_threads" x where x."id" = v_thread);
end;
$$;
revoke execute on function "better_supabase"."link_mail_thread"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."link_mail_thread"(uuid, jsonb) to authenticated, service_role;

-- Removes a record from a thread of the caller's mailbox.
create or replace function "better_supabase"."unlink_mail_thread"(thread uuid, subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."mail_thread_subjects" s
  using "better_supabase"."mail_threads" x, "better_supabase"."mail_accounts" k
  where s."thread_id" = unlink_mail_thread.thread
    and s."subject_type" = unlink_mail_thread.subject_type and s."subject_id" = unlink_mail_thread.subject_id
    and x."id" = s."thread_id" and k."id" = x."account_id" and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."unlink_mail_thread"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."unlink_mail_thread"(uuid, text, text) to authenticated, service_role;

-- The threads the caller can see in a tenant as a keyset page, the latest
-- message first (ADR 1077). It runs as the caller. filters is { accountId
-- (a value or a list), subjectType and subjectId (the records a thread is
-- linked to), search (subject, snippet), sort (lastMessageAt, subject,
-- messageCount), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_mail_threads"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_threads.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 25), 1), 100);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('accountId') then
      raise exception 'facet is one of accountId' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'accountId' then (x."account_id"::text)::text end) as v
      from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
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
      select 1 from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'subject', 'messageCount') then
    raise exception 'sort is one of lastMessageAt, subject, messageCount' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (lower(coalesce(x."subject", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."subject", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."subject", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."subject", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."subject", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."subject", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."message_count" >= (v_after ->> 0)::integer
          and (
            (x."message_count" > (v_after ->> 0)::integer)
            or (x."message_count" = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."message_count" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."message_count", x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by x."message_count" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."mail_threads" x
      where x."tenant_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_mail_threads"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_mail_threads"(uuid, jsonb) to authenticated, service_role;

-- The caller's mailboxes in a tenant as a keyset page, by address; with
-- mail.manage, every member's (ADR 1077). It runs as the caller. filters is
-- { status, provider, share, userId (each a value or a list), search
-- (address), sort (address, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "better_supabase"."page_mail_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_accounts.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider', 'share') then
      raise exception 'facet is one of status, provider, share' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status"::text)::text when 'provider' then (x."provider")::text when 'share' then (x."share"::text)::text end) as v
      from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or x."share"::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
      select 1 from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or x."share"::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('address', 'createdAt') then
    raise exception 'sort is one of address, createdAt' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'user_id', x."user_id", 'provider', x."provider", 'address', x."address", 'credential_ref', x."credential_ref", 'share', x."share", 'status', x."status", 'sync_cursor', x."sync_cursor", 'last_synced_at', x."last_synced_at", 'last_error', x."last_error", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or x."share"::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'user_id', x."user_id", 'provider', x."provider", 'address', x."address", 'credential_ref', x."credential_ref", 'share', x."share", 'status', x."status", 'sync_cursor', x."sync_cursor", 'last_synced_at', x."last_synced_at", 'last_error', x."last_error", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or x."share"::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'user_id', x."user_id", 'provider', x."provider", 'address', x."address", 'credential_ref', x."credential_ref", 'share', x."share", 'status', x."status", 'sync_cursor', x."sync_cursor", 'last_synced_at', x."last_synced_at", 'last_error', x."last_error", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or x."share"::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'user_id', x."user_id", 'provider', x."provider", 'address', x."address", 'credential_ref', x."credential_ref", 'share', x."share", 'status', x."status", 'sync_cursor', x."sync_cursor", 'last_synced_at', x."last_synced_at", 'last_error', x."last_error", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or x."share"::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'user_id', x."user_id", 'provider', x."provider", 'address', x."address", 'credential_ref', x."credential_ref", 'share', x."share", 'status', x."status", 'sync_cursor', x."sync_cursor", 'last_synced_at', x."last_synced_at", 'last_error', x."last_error", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or x."share"::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'user_id', x."user_id", 'provider', x."provider", 'address', x."address", 'credential_ref', x."credential_ref", 'share', x."share", 'status', x."status", 'sync_cursor', x."sync_cursor", 'last_synced_at', x."last_synced_at", 'last_error', x."last_error", 'created_at', x."created_at", 'updated_at', x."updated_at") as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or x."share"::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."mail_accounts" x
      where x."tenant_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or x."status"::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or x."share"::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_mail_accounts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_mail_accounts"(uuid, jsonb) to authenticated, service_role;

-- A record's threads the caller can see, the latest message first. before
-- and before_id (the last thread's lastMessageAt and id) continue after the
-- last thread of the previous page.

create or replace function "better_supabase"."mail_threads_of"(subject_type text, subject_id text, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "better_supabase"."mail_threads" x
    join "better_supabase"."mail_thread_subjects" s on s."thread_id" = x."id"
    where s."subject_type" = mail_threads_of.subject_type and s."subject_id" = mail_threads_of.subject_id
      and (mail_threads_of.before is null or (x."last_message_at", x."id") < (mail_threads_of.before, coalesce(mail_threads_of.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(mail_threads_of.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "better_supabase"."mail_threads_of"(text, text, timestamptz, integer, uuid) from public, anon;
grant execute on function "better_supabase"."mail_threads_of"(text, text, timestamptz, integer, uuid) to authenticated, service_role;

-- The threads the caller can see in a tenant, or in one mailbox, the
-- latest message first; before and before_id page back as in mail_threads_of.

create or replace function "better_supabase"."list_mail_threads"(tenant uuid, account uuid, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "better_supabase"."mail_threads" x
    where x."tenant_id" = list_mail_threads.tenant
      and (list_mail_threads.account is null or x."account_id" = list_mail_threads.account)
      and (list_mail_threads.before is null or (x."last_message_at", x."id") < (list_mail_threads.before, coalesce(list_mail_threads.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(list_mail_threads.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "better_supabase"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) from public, anon;
grant execute on function "better_supabase"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) to authenticated, service_role;

-- A thread with its messages, oldest first; null when the caller can't see it.
create or replace function "better_supabase"."get_mail_thread"(thread uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object('id', x."id", 'tenant_id', x."tenant_id", 'account_id', x."account_id", 'external_id', x."external_id", 'subject', x."subject", 'snippet', x."snippet", 'last_message_at', x."last_message_at", 'message_count', x."message_count", 'activity_id', x."activity_id", 'created_at', x."created_at", 'updated_at', x."updated_at") || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) || jsonb_build_object('messages', coalesce((
    select jsonb_agg(jsonb_build_object('id', y."id", 'tenant_id', y."tenant_id", 'account_id', y."account_id", 'thread_id', y."thread_id", 'external_id', y."external_id", 'rfc_message_id', y."rfc_message_id", 'direction', y."direction", 'from_address', y."from_address", 'from_name', y."from_name", 'to_addresses', y."to_addresses", 'cc_addresses', y."cc_addresses", 'subject', y."subject", 'snippet', y."snippet", 'body_text', y."body_text", 'body_html', y."body_html", 'sent_at', y."sent_at", 'template_version_id', y."template_version_id", 'tracking_hash', y."tracking_hash", 'opened_at', y."opened_at", 'open_count', y."open_count", 'clicked_at', y."clicked_at", 'click_count', y."click_count", 'created_at', y."created_at") order by y."sent_at", y."id")
    from "better_supabase"."mail_messages" y where y."thread_id" = x."id"
  ), '[]'::jsonb))
  from "better_supabase"."mail_threads" x
  where x."id" = get_mail_thread.thread
$$;
revoke execute on function "better_supabase"."get_mail_thread"(uuid) from public, anon;
grant execute on function "better_supabase"."get_mail_thread"(uuid) to authenticated, service_role;

-- For the tracking route: records an open of the tracked message whose token
-- hashes to hash, or a click on its link at index link. Returns { messageId,
-- url } (url, the stored link, for a click), or null for an unknown token.
create or replace function "better_supabase"."track_mail"(hash text, kind text, link integer, user_agent text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_message record;
  v_url text;
  v_event uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role records tracking' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if track_mail.kind is null or track_mail.kind not in ('open', 'click') then
    raise exception 'kind is open or click' using errcode = '22023', hint = 'MAIL_TRACKING_INVALID';
  end if;
  select y."id" as id, y."tenant_id" as tenant, y."account_id" as account, y."thread_id" as thread,
    y."template_version_id" as template, y."opened_at" as opened, x."user_id" as owner
  into v_message
  from "better_supabase"."mail_messages" y join "better_supabase"."mail_accounts" x on x."id" = y."account_id"
  where y."tracking_hash" = lower(track_mail.hash) and y."direction" = 'outbound';
  if v_message.id is null then
    return null;
  end if;
  if track_mail.kind = 'click' then
    update "better_supabase"."mail_tracked_links" u set "click_count" = u."click_count" + 1
    where u."message_id" = v_message.id and u."position" = track_mail.link
    returning u."url" into v_url;
    if v_url is null then
      return null;
    end if;
  end if;
  insert into "better_supabase"."mail_tracking_events" ("tenant_id", "message_id", "kind", "position", "user_agent")
  values (v_message.tenant, v_message.id, better_supabase.as_column_type(track_mail.kind, (null::"better_supabase"."mail_tracking_events")."kind"), case when track_mail.kind = 'click' then track_mail.link end, left(track_mail.user_agent, 300))
  returning "id" into v_event;
  update "better_supabase"."mail_messages" y set
    "opened_at" = coalesce(y."opened_at", now()),
    "open_count" = y."open_count" + case when track_mail.kind = 'open' then 1 else 0 end,
    "clicked_at" = case when track_mail.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
    "click_count" = y."click_count" + case when track_mail.kind = 'click' then 1 else 0 end
  where y."id" = v_message.id;
  if track_mail.kind = 'click' then
    null;
  elsif v_message.opened is null then
    null;
  end if;
  return jsonb_build_object('messageId', v_message.id, 'url', v_url);
end;
$$;
revoke execute on function "better_supabase"."track_mail"(text, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."track_mail"(text, text, integer, text) to service_role;

-- Per template version, how many messages members sent from shared
-- mailboxes since a time, and how many were opened, clicked and replied to.
create or replace function "better_supabase"."mail_template_stats"(tenant uuid, since timestamptz)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', mail_template_stats.tenant, 'mail_sync.read'), false) then
    raise exception 'not allowed to read mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('templateVersionId', p.template, 'sent', p.sent, 'opened', p.opened, 'clicked', p.clicked, 'replied', p.replied) order by p.sent desc, p.template), '[]'::jsonb)
    from (
      select y."template_version_id" as template, count(*) as sent, count(y."opened_at") as opened, count(y."clicked_at") as clicked,
        count(*) filter (where exists (
          select 1 from "better_supabase"."mail_messages" r
          where r."thread_id" = y."thread_id" and r."direction" = 'inbound' and r."sent_at" > y."sent_at"
        )) as replied
      from "better_supabase"."mail_messages" y join "better_supabase"."mail_accounts" x on x."id" = y."account_id"
      where y."tenant_id" = mail_template_stats.tenant and y."direction" = 'outbound'
        and y."template_version_id" is not null
        and (x."share" = 'records' or x."user_id" = auth.uid())
        and (mail_template_stats.since is null or y."sent_at" >= mail_template_stats.since)
      group by y."template_version_id"
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."mail_template_stats"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."mail_template_stats"(uuid, timestamptz) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."mail_accounts" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "tenant_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_accounts" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_accounts" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_accounts" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_threads" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_threads" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_threads" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_threads" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_messages" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_messages" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_messages" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_messages" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_tracked_links" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_tracked_links" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_tracked_links" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_tracked_links" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_tracking_events" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_tracking_events" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_tracking_events" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_tracking_events" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_thread_subjects" as restrictive
  for select to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_thread_subjects" as restrictive
  for insert to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_thread_subjects" as restrictive
  for update to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_thread_subjects" as restrictive
  for delete to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "mail_messages_tenant_idx" on "better_supabase"."mail_messages" ("tenant_id");
create index if not exists "mail_tracked_links_tenant_idx" on "better_supabase"."mail_tracked_links" ("tenant_id");
create index if not exists "mail_tracking_events_tenant_idx" on "better_supabase"."mail_tracking_events" ("tenant_id");
create index if not exists "mail_thread_subjects_tenant_idx" on "better_supabase"."mail_thread_subjects" ("tenant_id");

create trigger bsb_updated_at before update on "better_supabase"."mail_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."mail_threads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block-data mail-sync
-- @bsb-hash sha256:aab0799680301f4c069c433816d1bf08c74a3b113b05b9e2fe6c09f0263afe71
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mail-sync', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block mail-sync@3 managed
-- @bsb-hash sha256:d6088ed5854c8c2785d4e0f3a0fed4c98465fe08e52395d1ee0906f4ca0fd114
-- Gmail, Outlook and other mailboxes synced per member through their own OAuth grant: threads and messages linked to the people and companies they involve, logged as email activities, and a record of the mail members send, with opens and clicks per message and per template version.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- Gmail, Outlook and other mailboxes synced per member: threads and messages
-- linked to the people and companies they involve, logged as activities.
create table "better_supabase"."mail_accounts" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "user_id" uuid not null references auth.users (id) on delete cascade,
  "provider" text not null constraint bsb_mail_accounts_provider_check check ("provider" ~ '^[a-z][a-z0-9-]{0,39}$'),
  "address" text not null constraint bsb_mail_accounts_address_check check ("address" = lower("address") and "address" ~ '^[^@[:space:]]+@[^@[:space:]]+$'),
  "credential_ref" jsonb not null constraint bsb_mail_accounts_credential_ref_check check (jsonb_typeof("credential_ref") = 'object'),
  "share" text not null default 'records' constraint bsb_mail_accounts_share_check check ("share" in ('records', 'private')),
  "status" text not null default 'active' constraint bsb_mail_accounts_status_check check ("status" in ('active', 'paused', 'error', 'disconnected')),
  "sync_cursor" text,
  "last_synced_at" timestamptz,
  "last_error" text,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("org_id", "user_id", "address")
);
create index mail_accounts_user_idx on "better_supabase"."mail_accounts" ("user_id");
create index mail_accounts_due_idx on "better_supabase"."mail_accounts" ("last_synced_at" nulls first) where "status" = 'active';
alter table "better_supabase"."mail_accounts" enable row level security;
revoke all on "better_supabase"."mail_accounts" from public, anon, authenticated;
grant select on "better_supabase"."mail_accounts" to authenticated;
grant all on "better_supabase"."mail_accounts" to service_role;
create table "better_supabase"."mail_threads" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "account_id" uuid not null references "better_supabase"."mail_accounts" ("id") on delete cascade,
  "external_id" text not null,
  "subject" text,
  "snippet" text,
  "last_message_at" timestamptz,
  "message_count" integer not null default 0,
  "activity_id" uuid,
  "created_at" timestamptz not null default now(),
  "updated_at" timestamptz not null default now(),
  unique ("account_id", "external_id")
);
create index mail_threads_tenant_recent_idx on "better_supabase"."mail_threads" ("org_id", "last_message_at" desc, "id" desc);
create index mail_threads_activity_idx on "better_supabase"."mail_threads" ("activity_id") where "activity_id" is not null;
alter table "better_supabase"."mail_threads" enable row level security;
revoke all on "better_supabase"."mail_threads" from public, anon, authenticated;
grant select on "better_supabase"."mail_threads" to authenticated;
grant all on "better_supabase"."mail_threads" to service_role;
create table "better_supabase"."mail_messages" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "account_id" uuid not null references "better_supabase"."mail_accounts" ("id") on delete cascade,
  "thread_id" uuid not null references "better_supabase"."mail_threads" ("id") on delete cascade,
  "external_id" text not null,
  "rfc_message_id" text,
  "direction" text not null constraint bsb_mail_messages_direction_check check ("direction" in ('inbound', 'outbound')),
  "from_address" text,
  "from_name" text,
  "to_addresses" text[] not null default '{}',
  "cc_addresses" text[] not null default '{}',
  "subject" text,
  "snippet" text,
  "body_text" text,
  "body_html" text,
  "sent_at" timestamptz not null,
  "template_version_id" uuid,
  "tracking_hash" text constraint bsb_mail_messages_tracking_hash_check check ("tracking_hash" ~ '^[0-9a-f]{64}$'),
  "opened_at" timestamptz,
  "open_count" integer not null default 0,
  "clicked_at" timestamptz,
  "click_count" integer not null default 0,
  "created_at" timestamptz not null default now(),
  unique ("account_id", "external_id")
);
create index mail_messages_thread_idx on "better_supabase"."mail_messages" ("thread_id", "sent_at");
create index mail_messages_rfc_idx on "better_supabase"."mail_messages" ("account_id", "rfc_message_id") where "rfc_message_id" is not null;
create unique index mail_messages_tracking_idx on "better_supabase"."mail_messages" ("tracking_hash") where "tracking_hash" is not null;
create index mail_messages_template_idx on "better_supabase"."mail_messages" ("org_id", "template_version_id") where "template_version_id" is not null;
alter table "better_supabase"."mail_messages" enable row level security;
revoke all on "better_supabase"."mail_messages" from public, anon, authenticated;
grant select on "better_supabase"."mail_messages" to authenticated;
grant all on "better_supabase"."mail_messages" to service_role;
create table "better_supabase"."mail_tracked_links" (
  "org_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."mail_messages" ("id") on delete cascade,
  "position" integer not null constraint bsb_mail_tracked_links_position_check check ("position" >= 0),
  "url" text not null constraint bsb_mail_tracked_links_url_check check ("url" ~* '^https?://' and length("url") <= 2048),
  "click_count" integer not null default 0,
  "created_at" timestamptz not null default now(),
  primary key ("message_id", "position")
);
alter table "better_supabase"."mail_tracked_links" enable row level security;
revoke all on "better_supabase"."mail_tracked_links" from public, anon, authenticated;
grant select on "better_supabase"."mail_tracked_links" to authenticated;
grant all on "better_supabase"."mail_tracked_links" to service_role;
create table "better_supabase"."mail_tracking_events" (
  "id" uuid primary key default gen_random_uuid(),
  "org_id" uuid not null,
  "message_id" uuid not null references "better_supabase"."mail_messages" ("id") on delete cascade,
  "kind" text not null constraint bsb_mail_tracking_events_kind_check check ("kind" in ('open', 'click')),
  "position" integer,
  "user_agent" text constraint bsb_mail_tracking_events_user_agent_check check (length("user_agent") <= 300),
  "occurred_at" timestamptz not null default now()
);
create index mail_tracking_events_message_idx on "better_supabase"."mail_tracking_events" ("message_id", "occurred_at");
alter table "better_supabase"."mail_tracking_events" enable row level security;
revoke all on "better_supabase"."mail_tracking_events" from public, anon, authenticated;
grant select on "better_supabase"."mail_tracking_events" to authenticated;
grant all on "better_supabase"."mail_tracking_events" to service_role;
create table "better_supabase"."mail_thread_subjects" (
  "org_id" uuid not null,
  "thread_id" uuid not null references "better_supabase"."mail_threads" ("id") on delete cascade,
  "subject_type" text not null,
  "subject_id" text not null,
  "source" text not null default 'match' constraint bsb_mail_thread_subjects_source_check check ("source" in ('match', 'manual')),
  "created_at" timestamptz not null default now(),
  primary key ("thread_id", "subject_type", "subject_id")
);
create index mail_thread_subjects_subject_idx on "better_supabase"."mail_thread_subjects" ("subject_type", "subject_id");
alter table "better_supabase"."mail_thread_subjects" enable row level security;
revoke all on "better_supabase"."mail_thread_subjects" from public, anon, authenticated;
grant select on "better_supabase"."mail_thread_subjects" to authenticated;
grant all on "better_supabase"."mail_thread_subjects" to service_role;

-- Whether the caller may read a thread: its mailbox is theirs, or the mailbox
-- shares with records and the caller can read one of the thread's records.
create or replace function "better_supabase"."mail_thread_visible"(thread uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."mail_threads" x
    join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
    where x."id" = $1
      and (k."user_id" = auth.uid() or (
        k."share" = 'records'
        and coalesce(better_supabase.can('tenant', x."org_id", 'mail_sync.read'), false)
        and exists (
          select 1 from "better_supabase"."mail_thread_subjects" s
          where s."thread_id" = x."id"
            and "better_supabase"."can_subject"(s."subject_type", s."subject_id", 'read')
        )
      ))
  )
$$;
revoke execute on function "better_supabase"."mail_thread_visible"(uuid) from public, anon;
grant execute on function "better_supabase"."mail_thread_visible"(uuid) to authenticated, service_role;

create policy bsb_mail_accounts_read on "better_supabase"."mail_accounts"
  for select to authenticated
  using ("user_id" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))));
create policy bsb_mail_threads_read on "better_supabase"."mail_threads"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("id"));
create policy bsb_mail_messages_read on "better_supabase"."mail_messages"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("thread_id"));
create policy bsb_mail_thread_subjects_read on "better_supabase"."mail_thread_subjects"
  for select to authenticated
  using ("better_supabase"."mail_thread_visible"("thread_id"));
create policy bsb_mail_tracked_links_read on "better_supabase"."mail_tracked_links"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")));
create policy bsb_mail_tracking_events_read on "better_supabase"."mail_tracking_events"
  for select to authenticated
  using (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")));

alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_from_lower"
  check ("from_address" = lower("from_address"));
alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_to_lower"
  check ("to_addresses"::text = lower("to_addresses"::text));
alter table "better_supabase"."mail_messages" add constraint "bsb_mail_sync_cc_lower"
  check ("cc_addresses"::text = lower("cc_addresses"::text));

-- Stores a message on its account: message is { externalId, threadId,
-- messageId, direction, from: { address, name }, to, cc, subject, snippet,
-- text, html, sentAt, templateVersionId, trackingHash }. Returns { id, threadId, created, direction }.
create or replace function "better_supabase"."store_mail_message"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_account record;
  v_external text := nullif(trim(store_mail_message.message ->> 'externalId'), '');
  v_thread_ref text := coalesce(nullif(trim(store_mail_message.message ->> 'threadId'), ''), nullif(trim(store_mail_message.message ->> 'externalId'), ''));
  v_rfc text := nullif(trim(store_mail_message.message ->> 'messageId'), '');
  v_from text := lower(coalesce(nullif(trim(store_mail_message.message -> 'from' ->> 'address'), ''), case when jsonb_typeof(store_mail_message.message -> 'from') = 'string' then nullif(trim(store_mail_message.message ->> 'from'), '') end));
  v_direction text := nullif(trim(store_mail_message.message ->> 'direction'), '');
  v_template text := nullif(trim(store_mail_message.message ->> 'templateVersionId'), '');
  v_hash text := lower(nullif(trim(store_mail_message.message ->> 'trackingHash'), ''));
  v_sent timestamptz;
  v_thread uuid;
  v_id uuid;
begin
  select k."id" as id, k."org_id" as tenant, k."address" as address into v_account
  from "better_supabase"."mail_accounts" k where k."id" = store_mail_message.account;
  if jsonb_typeof(store_mail_message.message) <> 'object' or v_external is null or nullif(trim(store_mail_message.message ->> 'sentAt'), '') is null then
    raise exception 'a message needs an externalId and a sentAt' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if v_template is not null and v_template !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    raise exception 'templateVersionId is a uuid' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  v_sent := (nullif(trim(store_mail_message.message ->> 'sentAt'), ''))::timestamptz;
  v_direction := coalesce(v_direction, case when v_from = v_account.address then 'outbound' else 'inbound' end);
  if v_direction not in ('inbound', 'outbound') then
    raise exception 'direction is inbound or outbound' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  insert into "better_supabase"."mail_threads" ("org_id", "account_id", "external_id")
  values (v_account.tenant, v_account.id, v_thread_ref)
  on conflict ("account_id", "external_id") do update set "updated_at" = now()
  returning "id" into v_thread;
  select y."id" into v_id from "better_supabase"."mail_messages" y
  where y."account_id" = v_account.id
    and (y."external_id" = v_external or (v_rfc is not null and y."rfc_message_id" = v_rfc))
  order by y."external_id" = v_external desc
  limit 1;
  if v_id is not null then
    update "better_supabase"."mail_messages" y set "external_id" = v_external, "rfc_message_id" = coalesce(v_rfc, y."rfc_message_id")
    where y."id" = v_id
      and not exists (select 1 from "better_supabase"."mail_messages" z where z."account_id" = v_account.id and z."external_id" = v_external and z."id" <> v_id);
    return jsonb_build_object('id', v_id, 'threadId', (select y."thread_id" from "better_supabase"."mail_messages" y where y."id" = v_id), 'created', false, 'direction', v_direction);
  end if;
  insert into "better_supabase"."mail_messages" ("org_id", "account_id", "thread_id", "external_id", "rfc_message_id", "direction",
    "from_address", "from_name", "to_addresses", "cc_addresses", "subject", "snippet", "body_text", "body_html", "sent_at",
    "template_version_id", "tracking_hash")
  values (v_account.tenant, v_account.id, v_thread, v_external, v_rfc, v_direction,
    v_from, nullif(trim(store_mail_message.message -> 'from' ->> 'name'), ''), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'to') = 'array' then store_mail_message.message -> 'to' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'), coalesce((select array_agg(lower(trim(coalesce(e.value ->> 'address', e.value #>> '{}')))) from jsonb_array_elements(case when jsonb_typeof(store_mail_message.message -> 'cc') = 'array' then store_mail_message.message -> 'cc' else '[]'::jsonb end) e where coalesce(e.value ->> 'address', e.value #>> '{}') like '%@%'), '{}'),
    nullif(trim(store_mail_message.message ->> 'subject'), ''), left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500), store_mail_message.message ->> 'text', store_mail_message.message ->> 'html', v_sent,
    v_template::uuid, case when v_direction = 'outbound' then v_hash end)
  returning "id" into v_id;
  update "better_supabase"."mail_threads" x set
    "subject" = coalesce(x."subject", nullif(trim(store_mail_message.message ->> 'subject'), '')),
    "snippet" = case when x."last_message_at" is null or v_sent >= x."last_message_at" then left(nullif(trim(store_mail_message.message ->> 'snippet'), ''), 500) else x."snippet" end,
    "last_message_at" = greatest(x."last_message_at", v_sent),
    "message_count" = x."message_count" + 1,
    "updated_at" = now()
  where x."id" = v_thread;
  return jsonb_build_object('id', v_id, 'threadId', v_thread, 'created', true, 'direction', v_direction);
end;
$$;
revoke execute on function "better_supabase"."store_mail_message"(uuid, jsonb) from public, anon, authenticated;

-- Connects the caller's mailbox: credential_ref names the OAuth grant the
-- app stored for them. share is records (members who can read a linked
-- record see its threads) or private. Connecting again updates the grant.
create or replace function "better_supabase"."connect_mail_account"(tenant uuid, provider text, address text, credential_ref jsonb, share text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row "better_supabase"."mail_accounts";
  v_address text := lower(trim(connect_mail_account.address));
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null or not coalesce(better_supabase.can('tenant', connect_mail_account.tenant, 'mail_sync.connect'), false) then
    raise exception 'not allowed to connect a mailbox' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if connect_mail_account.provider is null or connect_mail_account.provider !~ '^[a-z][a-z0-9-]{0,39}$' then
    raise exception 'provider is a lowercase name' using errcode = '22023', hint = 'MAIL_PROVIDER_INVALID';
  end if;
  if v_address is null or v_address !~ '^[^@[:space:]]+@[^@[:space:]]+$' then
    raise exception 'address is an email address' using errcode = '22023', hint = 'MAIL_ADDRESS_INVALID';
  end if;
  if coalesce(connect_mail_account.share, 'records') not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  if jsonb_typeof(connect_mail_account.credential_ref) is distinct from 'object' then
    raise exception 'credential_ref is a credential reference' using errcode = '22023', hint = 'MAIL_CREDENTIAL_INVALID';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and connect_mail_account.credential_ref is not null and jsonb_typeof(connect_mail_account.credential_ref) <> 'null'
    and (jsonb_typeof(connect_mail_account.credential_ref -> 'tenant') is distinct from 'string' or (connect_mail_account.credential_ref ->> 'tenant') is distinct from (connect_mail_account.tenant)::text) then
    raise exception 'credential_ref must carry the tenant % that owns it', connect_mail_account.tenant
      using errcode = '42501', hint = 'CREDENTIAL_REF_FOREIGN';
  end if;
  insert into "better_supabase"."mail_accounts" as x ("org_id", "user_id", "provider", "address", "credential_ref", "share")
  values (connect_mail_account.tenant, auth.uid(), connect_mail_account.provider, v_address, connect_mail_account.credential_ref, coalesce(connect_mail_account.share, 'records'))
  on conflict ("org_id", "user_id", "address") do update set
    "provider" = excluded."provider",
    "credential_ref" = excluded."credential_ref",
    "share" = excluded."share",
    "status" = 'active',
    "sync_cursor" = case when x."provider" = excluded."provider" then x."sync_cursor" end,
    "last_error" = null,
    "updated_at" = now()
  returning * into v_row;
  null;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."connect_mail_account"(uuid, text, text, jsonb, text) from public, anon;
grant execute on function "better_supabase"."connect_mail_account"(uuid, text, text, jsonb, text) to authenticated, service_role;

-- Changes who sees a mailbox's threads (share) and pauses or resumes its
-- sync; null leaves a setting as it is. Only the mailbox's member may.
create or replace function "better_supabase"."update_mail_account"(account uuid, share text, paused boolean)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if update_mail_account.share is not null and update_mail_account.share not in ('records', 'private') then
    raise exception 'share is records or private' using errcode = '22023', hint = 'MAIL_SHARE_INVALID';
  end if;
  update "better_supabase"."mail_accounts" x set
    "share" = coalesce(update_mail_account.share, x."share"),
    "status" = case
      when update_mail_account.paused then 'paused'
      when update_mail_account.paused = false and x."status" = 'paused' then 'active'
      else x."status" end,
    "updated_at" = now()
  where x."id" = update_mail_account.account and x."user_id" = auth.uid() and x."status" <> 'disconnected'
  returning * into v_row;
  if v_row."id" is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  return to_jsonb(v_row);
end;
$$;
revoke execute on function "better_supabase"."update_mail_account"(uuid, text, boolean) from public, anon;
grant execute on function "better_supabase"."update_mail_account"(uuid, text, boolean) to authenticated, service_role;

-- Stops syncing a mailbox. Its member or a member with mail.manage may.
-- purge deletes the mailbox with its threads and messages.
create or replace function "better_supabase"."disconnect_mail_account"(account uuid, purge boolean)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."mail_accounts";
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select * into v_row from "better_supabase"."mail_accounts" x
  where x."id" = disconnect_mail_account.account
    and (x."user_id" = auth.uid() or coalesce(better_supabase.can('tenant', x."org_id", 'mail_sync.manage'), false));
  if v_row."id" is null then
    return false;
  end if;
  if coalesce(disconnect_mail_account.purge, false) then
    delete from "better_supabase"."mail_accounts" x where x."id" = v_row."id";
  else
    update "better_supabase"."mail_accounts" x set "status" = 'disconnected', "sync_cursor" = null, "updated_at" = now()
    where x."id" = v_row."id";
  end if;
  null;
  return true;
end;
$$;
revoke execute on function "better_supabase"."disconnect_mail_account"(uuid, boolean) from public, anon;
grant execute on function "better_supabase"."disconnect_mail_account"(uuid, boolean) to authenticated, service_role;

-- The caller's mailboxes in a tenant; with mail.manage, every member's.
create or replace function "better_supabase"."mail_accounts_of"(tenant uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(to_jsonb(x) order by x."created_at", x."id"), '[]'::jsonb)
  from "better_supabase"."mail_accounts" x
  where x."org_id" = mail_accounts_of.tenant
$$;
revoke execute on function "better_supabase"."mail_accounts_of"(uuid) from public, anon;
grant execute on function "better_supabase"."mail_accounts_of"(uuid) to authenticated, service_role;

-- One mailbox the caller can see, or null.
create or replace function "better_supabase"."get_mail_account"(account uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) from "better_supabase"."mail_accounts" x where x."id" = get_mail_account.account
$$;
revoke execute on function "better_supabase"."get_mail_account"(uuid) from public, anon;
grant execute on function "better_supabase"."get_mail_account"(uuid) to authenticated, service_role;

-- For the sync job: active mailboxes not synced within stale_after, the
-- longest waiting first, with their grant and cursor.
create or replace function "better_supabase"."due_mail_accounts"(max_count integer, stale_after interval)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(to_jsonb(p) order by p."last_synced_at" nulls first, p."id"), '[]'::jsonb)
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."status" = 'active'
        and (x."last_synced_at" is null or x."last_synced_at" < now() - coalesce(due_mail_accounts.stale_after, interval '5 minutes'))
      order by x."last_synced_at" nulls first, x."id"
      limit least(greatest(coalesce(due_mail_accounts.max_count, 25), 1), 500)
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."due_mail_accounts"(integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."due_mail_accounts"(integer, interval) to service_role;

-- For the sync job: marks a mailbox active, paused or failed with an error
-- (a failed one waits for its member to connect it again).
create or replace function "better_supabase"."set_mail_account_status"(account uuid, status text, error text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if set_mail_account_status.status not in ('active', 'paused', 'error') then
    raise exception 'status is active, paused or error' using errcode = '22023', hint = 'MAIL_STATUS_INVALID';
  end if;
  update "better_supabase"."mail_accounts" x set
    "status" = set_mail_account_status.status,
    "last_error" = left(set_mail_account_status.error, 1000),
    "last_synced_at" = now(),
    "updated_at" = now()
  where x."id" = set_mail_account_status.account and x."status" <> 'disconnected';
  return found;
end;
$$;
revoke execute on function "better_supabase"."set_mail_account_status"(uuid, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."set_mail_account_status"(uuid, text, text) to service_role;

-- For the sync job: stores up to 500 provider messages on a mailbox,
-- links their threads to records and logs them, then saves the cursor the
-- next sync starts from. Returns { stored, threads }.
create or replace function "better_supabase"."ingest_mail"(account uuid, messages jsonb, next_cursor text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_item jsonb;
  v_stored jsonb;
  v_new jsonb := '[]'::jsonb;
  v_threads uuid[] := '{}';
  v_thread uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role syncs mailboxes' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  select k."id" as id, k."org_id" as tenant, k."user_id" as owner into v_account
  from "better_supabase"."mail_accounts" k where k."id" = ingest_mail.account and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such connected mailbox' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(ingest_mail.messages, '[]')) <> 'array' then
    raise exception 'messages is a list' using errcode = '22023', hint = 'MAIL_MESSAGE_INVALID';
  end if;
  if jsonb_array_length(coalesce(ingest_mail.messages, '[]')) > 500 then
    raise exception 'at most 500 messages per call' using errcode = '22023', hint = 'MAIL_BATCH_TOO_LARGE';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(ingest_mail.messages, '[]')) loop
    v_stored := "better_supabase"."store_mail_message"(v_account.id, v_item);
    if not ((v_stored ->> 'threadId')::uuid = any (v_threads)) then
      v_threads := v_threads || (v_stored ->> 'threadId')::uuid;
    end if;
    if (v_stored ->> 'created')::boolean then
      v_new := v_new || jsonb_build_array(v_stored || jsonb_build_object('fromAddress', lower(coalesce(v_item -> 'from' ->> 'address', v_item ->> 'from'))));
    end if;
  end loop;
  foreach v_thread in array v_threads loop
    null;
    null;
  end loop;
  for v_stored in select value from jsonb_array_elements(v_new) loop
    if v_stored ->> 'direction' = 'outbound' then
      null;
    else
      null;
    end if;
  end loop;
  update "better_supabase"."mail_accounts" x set
    "sync_cursor" = coalesce(ingest_mail.next_cursor, x."sync_cursor"),
    "last_synced_at" = now(),
    "status" = case when x."status" = 'error' then 'active' else x."status" end,
    "last_error" = null,
    "updated_at" = now()
  where x."id" = v_account.id;
  return jsonb_build_object('stored', jsonb_array_length(v_new), 'threads', coalesce(array_length(v_threads, 1), 0));
end;
$$;
revoke execute on function "better_supabase"."ingest_mail"(uuid, jsonb, text) from public, anon, authenticated;
grant execute on function "better_supabase"."ingest_mail"(uuid, jsonb, text) to service_role;

-- Records a message the caller sent from their mailbox through the provider
-- (the block's send does both), so it shows on the thread before the next
-- sync. The service role records for any mailbox, as a server-side sender
-- such as the sequences runner does. Returns the stored message.
create or replace function "better_supabase"."record_sent_mail"(account uuid, message jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_account record;
  v_stored jsonb;
  v_thread uuid;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select k."id" as id, k."org_id" as tenant, k."user_id" as owner into v_account
  from "better_supabase"."mail_accounts" k
  where k."id" = record_sent_mail.account and (k."user_id" = auth.uid() or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and k."status" <> 'disconnected';
  if v_account.id is null then
    raise exception 'no such mailbox of yours' using errcode = 'P0002', hint = 'MAIL_ACCOUNT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_account.tenant, 'mail_sync.send'), false) then
    raise exception 'not allowed to send mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  v_stored := "better_supabase"."store_mail_message"(v_account.id, coalesce(record_sent_mail.message, '{}'::jsonb) || '{"direction": "outbound"}'::jsonb);
  v_thread := (v_stored ->> 'threadId')::uuid;
  
  
  if (v_stored ->> 'created')::boolean then
    if jsonb_typeof(record_sent_mail.message -> 'trackedLinks') = 'array' then
      insert into "better_supabase"."mail_tracked_links" ("org_id", "message_id", "position", "url")
      select v_account.tenant, (v_stored ->> 'id')::uuid, (u.ord - 1)::integer, u.value #>> '{}'
      from jsonb_array_elements(record_sent_mail.message -> 'trackedLinks') with ordinality u (value, ord);
    end if;
    v_stored := v_stored || jsonb_build_object('fromAddress', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = v_account.id));
    null;
  end if;
  return (select to_jsonb(y) from "better_supabase"."mail_messages" y where y."id" = (v_stored ->> 'id')::uuid);
end;
$$;
revoke execute on function "better_supabase"."record_sent_mail"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."record_sent_mail"(uuid, jsonb) to authenticated, service_role;

-- Links a thread of the caller's mailbox to records ([{ type, id }]) by
-- hand, for senders no person matches, and logs it on them.
create or replace function "better_supabase"."link_mail_thread"(thread uuid, subjects jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_thread uuid := link_mail_thread.thread;
  v_tenant uuid;
  v_item jsonb;
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  select x."org_id" into v_tenant
  from "better_supabase"."mail_threads" x join "better_supabase"."mail_accounts" k on k."id" = x."account_id"
  where x."id" = v_thread and k."user_id" = auth.uid();
  if v_tenant is null then
    raise exception 'no such thread in your mailbox' using errcode = 'P0002', hint = 'MAIL_THREAD_NOT_FOUND';
  end if;
  if jsonb_typeof(coalesce(link_mail_thread.subjects, '[]')) <> 'array' then
    raise exception 'subjects must be a list of { type, id }' using errcode = '22023', hint = 'MAIL_SUBJECTS_INVALID';
  end if;
  for v_item in select value from jsonb_array_elements(coalesce(link_mail_thread.subjects, '[]')) loop
    if not false then
      raise exception 'a subject is unknown or not readable in this organization' using errcode = '42501', hint = 'MAIL_SUBJECT_FORBIDDEN';
    end if;
    insert into "better_supabase"."mail_thread_subjects" ("org_id", "thread_id", "subject_type", "subject_id", "source")
    values (v_tenant, v_thread, v_item ->> 'type', v_item ->> 'id', 'manual')
    on conflict ("thread_id", "subject_type", "subject_id") do update set "source" = 'manual';
  end loop;
  
  return (select to_jsonb(x) || jsonb_build_object('subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) from "better_supabase"."mail_threads" x where x."id" = v_thread);
end;
$$;
revoke execute on function "better_supabase"."link_mail_thread"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."link_mail_thread"(uuid, jsonb) to authenticated, service_role;

-- Removes a record from a thread of the caller's mailbox.
create or replace function "better_supabase"."unlink_mail_thread"(thread uuid, subject_type text, subject_id text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not (better_supabase.actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  delete from "better_supabase"."mail_thread_subjects" s
  using "better_supabase"."mail_threads" x, "better_supabase"."mail_accounts" k
  where s."thread_id" = unlink_mail_thread.thread
    and s."subject_type" = unlink_mail_thread.subject_type and s."subject_id" = unlink_mail_thread.subject_id
    and x."id" = s."thread_id" and k."id" = x."account_id" and k."user_id" = auth.uid();
  return found;
end;
$$;
revoke execute on function "better_supabase"."unlink_mail_thread"(uuid, text, text) from public, anon;
grant execute on function "better_supabase"."unlink_mail_thread"(uuid, text, text) to authenticated, service_role;

-- The threads the caller can see in a tenant as a keyset page, the latest
-- message first (ADR 1077). It runs as the caller. filters is { accountId
-- (a value or a list), subjectType and subjectId (the records a thread is
-- linked to), search (subject, snippet), sort (lastMessageAt, subject,
-- messageCount), direction, facet, count, limit, after, paged, total,
-- totalCap }.
create or replace function "better_supabase"."page_mail_threads"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_threads.filters, '{}'::jsonb);
  v_search text := case when nullif(trim(v_filters ->> 'search'), '') is null then null
    else '%' || replace(replace(replace(trim(v_filters ->> 'search'), '\', '\\'), '%', '\%'), '_', '\_') || '%' end;
  v_limit integer := least(greatest(coalesce((v_filters ->> 'limit')::integer, 25), 1), 100);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('accountId') then
      raise exception 'facet is one of accountId' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'accountId' then (x."account_id"::text)::text end) as v
      from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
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
      select 1 from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('lastMessageAt', 'subject', 'messageCount') then
    raise exception 'sort is one of lastMessageAt, subject, messageCount' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."last_message_at" >= (v_after ->> 0)::timestamptz
          and (
            (x."last_message_at" > (v_after ->> 0)::timestamptz)
            or (x."last_message_at" = (v_after ->> 0)::timestamptz and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."last_message_at" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'lastMessageAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."last_message_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."last_message_at", x."id") < ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."last_message_at" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (lower(coalesce(x."subject", '')), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(coalesce(x."subject", '')) asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'subject' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((lower(coalesce(x."subject", '')))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          lower(coalesce(x."subject", '')) <= (v_after ->> 0)::text
          and (
            (lower(coalesce(x."subject", '')) < (v_after ->> 0)::text)
            or (lower(coalesce(x."subject", '')) = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(coalesce(x."subject", '')) desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (
          x."message_count" >= (v_after ->> 0)::integer
          and (
            (x."message_count" > (v_after ->> 0)::integer)
            or (x."message_count" = (v_after ->> 0)::integer and x."id" < (v_after ->> 1)::uuid)
          )
        ))
      order by x."message_count" asc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'messageCount' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as j, jsonb_build_array((x."message_count")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
        and (v_after is null or (x."message_count", x."id") < ((v_after ->> 0)::integer, (v_after ->> 1)::uuid))
      order by x."message_count" desc, x."id" desc
      limit v_limit + 1
    ) x
  ) p;
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."mail_threads" x
      where x."org_id" = page_mail_threads.tenant
        and (
      not (
        v_filters -> 'accountId' is not null
        and jsonb_typeof(v_filters -> 'accountId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'accountId') = 'array'
          and jsonb_array_length(v_filters -> 'accountId') = 0
        )
      )
      or x."account_id" = any((case
        when jsonb_typeof(v_filters -> 'accountId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'accountId'))
        else array[v_filters ->> 'accountId']
      end)::uuid[])
    )
        and (nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') is null or exists (select 1 from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id" and s."subject_type" = nullif(case when jsonb_typeof(v_filters -> 'subjectType') = 'array' then v_filters #>> '{subjectType,0}' else v_filters ->> 'subjectType' end, '') and (nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, '') is null or s."subject_id" = nullif(case when jsonb_typeof(v_filters -> 'subjectId') = 'array' then v_filters #>> '{subjectId,0}' else v_filters ->> 'subjectId' end, ''))))
        and (v_search is null or x."subject" ilike v_search or x."snippet" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_mail_threads"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_mail_threads"(uuid, jsonb) to authenticated, service_role;

-- The caller's mailboxes in a tenant as a keyset page, by address; with
-- mail.manage, every member's (ADR 1077). It runs as the caller. filters is
-- { status, provider, share, userId (each a value or a list), search
-- (address), sort (address, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function "better_supabase"."page_mail_accounts"(tenant uuid, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_mail_accounts.filters, '{}'::jsonb);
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
    raise exception 'offset paging was removed; pass after, the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_facet is not null then
    if v_facet not in ('status', 'provider', 'share') then
      raise exception 'facet is one of status, provider, share' using errcode = '22023', hint = 'MAIL_INVALID';
    end if;
    with s as (
      select (case v_facet when 'status' then (x."status")::text when 'provider' then (x."provider")::text when 'share' then (x."share")::text end) as v
      from "better_supabase"."mail_accounts" x
      where x."org_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
      select 1 from "better_supabase"."mail_accounts" x
      where x."org_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
    return jsonb_build_object('value', least(v_total, v_total_cap), 'exact', v_total <= v_total_cap);
  end if;
  if v_sort is not null and v_sort not in ('address', 'createdAt') then
    raise exception 'sort is one of address, createdAt' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_dir is not null and v_dir not in ('asc', 'desc') then
    raise exception 'direction is asc or desc' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  if v_sort is null and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."org_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort is null and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."org_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."org_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (lower(x."address"), x."id") > ((v_after ->> 0)::text, (v_after ->> 1)::uuid))
      order by lower(x."address") asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'address' and coalesce(v_dir, 'asc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((lower(x."address"))::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."org_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (
          lower(x."address") <= (v_after ->> 0)::text
          and (
            (lower(x."address") < (v_after ->> 0)::text)
            or (lower(x."address") = (v_after ->> 0)::text and x."id" > (v_after ->> 1)::uuid)
          )
        ))
      order by lower(x."address") desc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'asc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."org_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
        and (v_after is null or (x."created_at", x."id") > ((v_after ->> 0)::timestamptz, (v_after ->> 1)::uuid))
      order by x."created_at" asc, x."id" asc
      limit v_limit + 1
    ) x
  ) p;
  elsif v_sort = 'createdAt' and coalesce(v_dir, 'desc') = 'desc' then
    if v_after is not null and (jsonb_typeof(v_after) <> 'array' or jsonb_array_length(v_after) <> 2) then
    raise exception 'after is the nextCursor of the previous page' using errcode = '22023', hint = 'MAIL_INVALID';
  end if;
  select coalesce(jsonb_agg(p.j order by p.n) filter (where p.n <= v_limit), '[]'::jsonb),
    count(*) > v_limit,
    (array_agg(p.k order by p.n) filter (where p.n = v_limit))[1]
  into v_items, v_more, v_next
  from (
    select row_number() over () as n, to_jsonb(x) as j, jsonb_build_array((x."created_at")::text, (x."id")::text) as k
    from (
      select * from "better_supabase"."mail_accounts" x
      where x."org_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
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
  end if;
  if not v_paged then
    return v_items;
  end if;
  if coalesce((v_filters ->> 'total')::boolean, false) then
    select count(*) into v_total from (
      select 1 from "better_supabase"."mail_accounts" x
      where x."org_id" = page_mail_accounts.tenant
        and (
      not (
        v_filters -> 'status' is not null
        and jsonb_typeof(v_filters -> 'status') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'status') = 'array'
          and jsonb_array_length(v_filters -> 'status') = 0
        )
      )
      or (x."status")::text = any((case
        when jsonb_typeof(v_filters -> 'status') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'status'))
        else array[v_filters ->> 'status']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'provider' is not null
        and jsonb_typeof(v_filters -> 'provider') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'provider') = 'array'
          and jsonb_array_length(v_filters -> 'provider') = 0
        )
      )
      or (x."provider")::text = any((case
        when jsonb_typeof(v_filters -> 'provider') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'provider'))
        else array[v_filters ->> 'provider']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'share' is not null
        and jsonb_typeof(v_filters -> 'share') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'share') = 'array'
          and jsonb_array_length(v_filters -> 'share') = 0
        )
      )
      or (x."share")::text = any((case
        when jsonb_typeof(v_filters -> 'share') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'share'))
        else array[v_filters ->> 'share']
      end)::text[])
    )
        and (
      not (
        v_filters -> 'userId' is not null
        and jsonb_typeof(v_filters -> 'userId') <> 'null'
        and not (
          jsonb_typeof(v_filters -> 'userId') = 'array'
          and jsonb_array_length(v_filters -> 'userId') = 0
        )
      )
      or x."user_id"::text = any((case
        when jsonb_typeof(v_filters -> 'userId') = 'array' then
          array(select jsonb_array_elements_text(v_filters -> 'userId'))
        else array[v_filters ->> 'userId']
      end)::text[])
    )
        and (v_search is null or x."address" ilike v_search)
      limit v_total_cap + 1
    ) c;
  end if;
  return jsonb_build_object('items', v_items, 'hasMore', v_more, 'nextCursor', case when v_more then v_next end)
    || case when v_total is null then '{}'::jsonb
      else jsonb_build_object('total', least(v_total, v_total_cap), 'totalCapped', v_total > v_total_cap) end;
end;
$$;
revoke execute on function "better_supabase"."page_mail_accounts"(uuid, jsonb) from public, anon;
grant execute on function "better_supabase"."page_mail_accounts"(uuid, jsonb) to authenticated, service_role;

-- A record's threads the caller can see, the latest message first. before
-- and before_id (the last thread's lastMessageAt and id) continue after the
-- last thread of the previous page.

create or replace function "better_supabase"."mail_threads_of"(subject_type text, subject_id text, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "better_supabase"."mail_threads" x
    join "better_supabase"."mail_thread_subjects" s on s."thread_id" = x."id"
    where s."subject_type" = mail_threads_of.subject_type and s."subject_id" = mail_threads_of.subject_id
      and (mail_threads_of.before is null or (x."last_message_at", x."id") < (mail_threads_of.before, coalesce(mail_threads_of.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(mail_threads_of.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "better_supabase"."mail_threads_of"(text, text, timestamptz, integer, uuid) from public, anon;
grant execute on function "better_supabase"."mail_threads_of"(text, text, timestamptz, integer, uuid) to authenticated, service_role;

-- The threads the caller can see in a tenant, or in one mailbox, the
-- latest message first; before and before_id page back as in mail_threads_of.

create or replace function "better_supabase"."list_mail_threads"(tenant uuid, account uuid, before timestamptz, page_size integer, before_id uuid default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(p.value order by p.at desc, p.id desc), '[]'::jsonb)
  from (
    select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) as value, x."last_message_at" as at, x."id" as id
    from "better_supabase"."mail_threads" x
    where x."org_id" = list_mail_threads.tenant
      and (list_mail_threads.account is null or x."account_id" = list_mail_threads.account)
      and (list_mail_threads.before is null or (x."last_message_at", x."id") < (list_mail_threads.before, coalesce(list_mail_threads.before_id, '00000000-0000-0000-0000-000000000000'::uuid)))
    order by x."last_message_at" desc, x."id" desc
    limit least(greatest(coalesce(list_mail_threads.page_size, 25), 1), 100)
  ) p
$$;
revoke execute on function "better_supabase"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) from public, anon;
grant execute on function "better_supabase"."list_mail_threads"(uuid, uuid, timestamptz, integer, uuid) to authenticated, service_role;

-- A thread with its messages, oldest first; null when the caller can't see it.
create or replace function "better_supabase"."get_mail_thread"(thread uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select to_jsonb(x) || jsonb_build_object('address', (select k."address" from "better_supabase"."mail_accounts" k where k."id" = x."account_id"), 'subjects', coalesce((select jsonb_agg(jsonb_build_object('type', s."subject_type", 'id', s."subject_id") order by s."created_at", s."subject_type", s."subject_id") from "better_supabase"."mail_thread_subjects" s where s."thread_id" = x."id"), '[]'::jsonb)) || jsonb_build_object('messages', coalesce((
    select jsonb_agg(to_jsonb(y) order by y."sent_at", y."id")
    from "better_supabase"."mail_messages" y where y."thread_id" = x."id"
  ), '[]'::jsonb))
  from "better_supabase"."mail_threads" x
  where x."id" = get_mail_thread.thread
$$;
revoke execute on function "better_supabase"."get_mail_thread"(uuid) from public, anon;
grant execute on function "better_supabase"."get_mail_thread"(uuid) to authenticated, service_role;

-- For the tracking route: records an open of the tracked message whose token
-- hashes to hash, or a click on its link at index link. Returns { messageId,
-- url } (url, the stored link, for a click), or null for an unknown token.
create or replace function "better_supabase"."track_mail"(hash text, kind text, link integer, user_agent text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_message record;
  v_url text;
  v_event uuid;
begin
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'only the service role records tracking' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  if track_mail.kind is null or track_mail.kind not in ('open', 'click') then
    raise exception 'kind is open or click' using errcode = '22023', hint = 'MAIL_TRACKING_INVALID';
  end if;
  select y."id" as id, y."org_id" as tenant, y."account_id" as account, y."thread_id" as thread,
    y."template_version_id" as template, y."opened_at" as opened, x."user_id" as owner
  into v_message
  from "better_supabase"."mail_messages" y join "better_supabase"."mail_accounts" x on x."id" = y."account_id"
  where y."tracking_hash" = lower(track_mail.hash) and y."direction" = 'outbound';
  if v_message.id is null then
    return null;
  end if;
  if track_mail.kind = 'click' then
    update "better_supabase"."mail_tracked_links" u set "click_count" = u."click_count" + 1
    where u."message_id" = v_message.id and u."position" = track_mail.link
    returning u."url" into v_url;
    if v_url is null then
      return null;
    end if;
  end if;
  insert into "better_supabase"."mail_tracking_events" ("org_id", "message_id", "kind", "position", "user_agent")
  values (v_message.tenant, v_message.id, track_mail.kind, case when track_mail.kind = 'click' then track_mail.link end, left(track_mail.user_agent, 300))
  returning "id" into v_event;
  update "better_supabase"."mail_messages" y set
    "opened_at" = coalesce(y."opened_at", now()),
    "open_count" = y."open_count" + case when track_mail.kind = 'open' then 1 else 0 end,
    "clicked_at" = case when track_mail.kind = 'click' then coalesce(y."clicked_at", now()) else y."clicked_at" end,
    "click_count" = y."click_count" + case when track_mail.kind = 'click' then 1 else 0 end
  where y."id" = v_message.id;
  if track_mail.kind = 'click' then
    null;
  elsif v_message.opened is null then
    null;
  end if;
  return jsonb_build_object('messageId', v_message.id, 'url', v_url);
end;
$$;
revoke execute on function "better_supabase"."track_mail"(text, text, integer, text) from public, anon, authenticated;
grant execute on function "better_supabase"."track_mail"(text, text, integer, text) to service_role;

-- Per template version, how many messages members sent from shared
-- mailboxes since a time, and how many were opened, clicked and replied to.
create or replace function "better_supabase"."mail_template_stats"(tenant uuid, since timestamptz)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not coalesce(better_supabase.can('tenant', mail_template_stats.tenant, 'mail_sync.read'), false) then
    raise exception 'not allowed to read mail' using errcode = '42501', hint = 'MAIL_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(jsonb_build_object('templateVersionId', p.template, 'sent', p.sent, 'opened', p.opened, 'clicked', p.clicked, 'replied', p.replied) order by p.sent desc, p.template), '[]'::jsonb)
    from (
      select y."template_version_id" as template, count(*) as sent, count(y."opened_at") as opened, count(y."clicked_at") as clicked,
        count(*) filter (where exists (
          select 1 from "better_supabase"."mail_messages" r
          where r."thread_id" = y."thread_id" and r."direction" = 'inbound' and r."sent_at" > y."sent_at"
        )) as replied
      from "better_supabase"."mail_messages" y join "better_supabase"."mail_accounts" x on x."id" = y."account_id"
      where y."org_id" = mail_template_stats.tenant and y."direction" = 'outbound'
        and y."template_version_id" is not null
        and (x."share" = 'records' or x."user_id" = auth.uid())
        and (mail_template_stats.since is null or y."sent_at" >= mail_template_stats.since)
      group by y."template_version_id"
    ) p
  );
end;
$$;
revoke execute on function "better_supabase"."mail_template_stats"(uuid, timestamptz) from public, anon;
grant execute on function "better_supabase"."mail_template_stats"(uuid, timestamptz) to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "better_supabase"."mail_accounts" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()) or "org_id" = any(array(select better_supabase.tenant_ids_with('mail_sync.manage'))))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_accounts" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_accounts" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_accounts" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_threads" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_threads" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_threads" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_threads" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_messages" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_messages" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_messages" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_messages" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_tracked_links" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_tracked_links" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_tracked_links" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_tracked_links" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_tracking_events" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (select 1 from "better_supabase"."mail_messages" y where y."id" = "message_id" and "better_supabase"."mail_thread_visible"(y."thread_id")))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_tracking_events" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_tracking_events" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_tracking_events" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_select on "better_supabase"."mail_thread_subjects" as restrictive
  for select to public
  using (
    "org_id" = any(array(select better_supabase.member_organization_ids()))
    or ("better_supabase"."mail_thread_visible"("thread_id"))
  );
create policy bsb_tenant_scope_insert on "better_supabase"."mail_thread_subjects" as restrictive
  for insert to public
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_update on "better_supabase"."mail_thread_subjects" as restrictive
  for update to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("org_id" = any(array(select better_supabase.member_organization_ids())));
create policy bsb_tenant_scope_delete on "better_supabase"."mail_thread_subjects" as restrictive
  for delete to public
  using ("org_id" = any(array(select better_supabase.member_organization_ids())));

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index "mail_messages_tenant_idx" on "better_supabase"."mail_messages" ("org_id");
create index "mail_tracked_links_tenant_idx" on "better_supabase"."mail_tracked_links" ("org_id");
create index "mail_tracking_events_tenant_idx" on "better_supabase"."mail_tracking_events" ("org_id");
create index "mail_thread_subjects_tenant_idx" on "better_supabase"."mail_thread_subjects" ("org_id");

create trigger bsb_updated_at before update on "better_supabase"."mail_accounts"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."mail_threads"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_132_mail_sync.sql
-- better-supabase module: mail-sync
-- @bsb-block-data mail-sync
-- @bsb-hash sha256:aab0799680301f4c069c433816d1bf08c74a3b113b05b9e2fe6c09f0263afe71
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('mail-sync', 3, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
