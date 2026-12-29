-- better-supabase module: notifications
-- @bsb-block notifications@12 managed
-- @bsb-hash sha256:f7eed25a197afa0ebd8422449f96b0f38efa250196386bb303563f42fc8083a1
-- In-app notifications sent through a security definer notify(): one event per change, per-recipient read, dismissed and resolved state, per-channel deliveries, subject subscriptions, preferences with a tenant override, and realtime on a private topic.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- large_app.notification_events is the app's table, and it has every column this block needs.
create index if not exists notification_events_subject_idx
  on "large_app"."notification_events" ("subject_type", "subject_id");

create index if not exists notification_events_actor_idx
  on "large_app"."notification_events" ("actor_user_id");

create index if not exists notification_events_created_by_idx
  on "large_app"."notification_events" ("created_by");

create index if not exists notification_events_created_at_idx
  on "large_app"."notification_events" ("created_at");

alter table "large_app"."notification_events"
  enable row level security;

grant select on "large_app"."notification_events" to authenticated;

grant all on "large_app"."notification_events" to service_role;

-- large_app.notification_recipients is the app's table: this block adds only the columns it needs.
alter table "large_app"."notification_recipients"
  add column if not exists "snoozed_until" timestamptz;

alter table "large_app"."notification_events"
  add column if not exists "actions" jsonb;

alter table "large_app"."notification_recipients"
  add column if not exists "resolution" jsonb;

create index if not exists notification_recipients_inbox_idx
  on "large_app"."notification_recipients" ("recipient_user_id", "created_at" desc, "id" desc)
  where "dismissed_at" is null;

create index if not exists notification_recipients_unread_idx
  on "large_app"."notification_recipients" ("recipient_user_id")
  where "read_at" is null and "dismissed_at" is null;

create index if not exists notification_recipients_user_idx
  on "large_app"."notification_recipients" ("recipient_user_id");

alter table "large_app"."notification_recipients"
  enable row level security;

grant select on "large_app"."notification_recipients" to authenticated;

grant update ("read_at", "dismissed_at", "snoozed_until")
  on "large_app"."notification_recipients"
  to authenticated;

grant all on "large_app"."notification_recipients" to service_role;

create policy bsb_notification_recipients_read on "large_app"."notification_recipients"
  for select
  to authenticated
  using ("recipient_user_id" = (select auth.uid()));

create policy bsb_notification_recipients_update on "large_app"."notification_recipients"
  for update
  to authenticated
  using (("recipient_user_id" = (select auth.uid())) and (select large_app.authz_actor_may_write()))
  with
    check
    (("recipient_user_id" = (select auth.uid())) and (select large_app.authz_actor_may_write()));

create policy bsb_notification_events_read on "large_app"."notification_events"
  for select
  to authenticated
  using (
  exists (
    select 1 from "large_app"."notification_recipients" r
    where r."event_id" = "large_app"."notification_events"."id"
      and r."recipient_user_id" = (select auth.uid())
  )
);

create or replace function "better_supabase"."snooze_notification" (
  id    uuid,
  until timestamptz
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_count integer;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  update "large_app"."notification_recipients" rc
  set "snoozed_until" = snooze_notification.until
  where rc."id" = snooze_notification.id
    and rc."recipient_user_id" = auth.uid();
  get diagnostics v_count = row_count;
  return v_count > 0;
end;
$$;

revoke execute
  on function "better_supabase"."snooze_notification"(uuid, timestamptz)
  from public, anon;

grant execute
  on function "better_supabase"."snooze_notification"(uuid, timestamptz)
  to authenticated, service_role;

-- large_app.notification_deliveries is the app's table, and it has every column this block needs.
create index if not exists notification_deliveries_pending_idx
  on "large_app"."notification_deliveries" ("channel", "created_at")
  where "status" = 'pending';

create index if not exists notification_deliveries_leased_idx
  on "large_app"."notification_deliveries" ("channel", "attempted_at")
  where "status" = 'pending' and "attempted_at" is not null;

alter table "large_app"."notification_deliveries"
  enable row level security;

grant select on "large_app"."notification_deliveries" to authenticated;

grant all on "large_app"."notification_deliveries" to service_role;

create policy bsb_notification_deliveries_read on "large_app"."notification_deliveries"
  for select
  to authenticated
  using (
  exists (
    select 1 from "large_app"."notification_recipients" r
    where r."id" = "large_app"."notification_deliveries"."recipient_id"
      and r."recipient_user_id" = (select auth.uid())
  )
);

-- large_app.notification_subscriptions is the app's table, and it has every column this block needs.
create index if not exists notification_subscriptions_user_idx
  on "large_app"."notification_subscriptions" ("user_id");

create index if not exists notification_subscriptions_subject_idx
  on "large_app"."notification_subscriptions" ("organization_id", "subject_type", "subject_id");

alter table "large_app"."notification_subscriptions"
  enable row level security;

grant select, insert, update, delete on "large_app"."notification_subscriptions" to authenticated;

grant all on "large_app"."notification_subscriptions" to service_role;

create policy "bsb_notification_subscriptions_own_read" on "large_app"."notification_subscriptions"
  for select
  to authenticated
  using ("user_id" = (select auth.uid()));

create policy "bsb_notification_subscriptions_own_insert"
  on "large_app"."notification_subscriptions"
  for insert
  to authenticated
  with
    check
    (("user_id" = (select auth.uid()) and ("organization_id" is null or "organization_id" =
    any(array(select better_supabase.tenant_ids_with('notifications.read'))))) and
    (select large_app.authz_actor_may_write()));

create policy "bsb_notification_subscriptions_own_update"
  on "large_app"."notification_subscriptions"
  for update
  to authenticated
  using (("user_id" = (select auth.uid())) and (select large_app.authz_actor_may_write()))
  with
    check
    (("user_id" = (select auth.uid()) and ("organization_id" is null or "organization_id" =
    any(array(select better_supabase.tenant_ids_with('notifications.read'))))) and
    (select large_app.authz_actor_may_write()));

create policy "bsb_notification_subscriptions_own_delete"
  on "large_app"."notification_subscriptions"
  for delete
  to authenticated
  using (("user_id" = (select auth.uid())) and (select large_app.authz_actor_may_write()));

-- large_app.notification_preferences is the app's table, and it has every column this block needs.
alter table "large_app"."notification_preferences"
  enable row level security;

grant select, insert, update, delete on "large_app"."notification_preferences" to authenticated;

grant all on "large_app"."notification_preferences" to service_role;

create policy "bsb_notification_preferences_own_read" on "large_app"."notification_preferences"
  for select
  to authenticated
  using ("user_id" = (select auth.uid()));

create policy "bsb_notification_preferences_own_insert" on "large_app"."notification_preferences"
  for insert
  to authenticated
  with
    check
    (("user_id" = (select auth.uid()) and ("organization_id" is null or "organization_id" =
    any(array(select better_supabase.tenant_ids_with('notifications.read'))))) and
    (select large_app.authz_actor_may_write()));

create policy "bsb_notification_preferences_own_update" on "large_app"."notification_preferences"
  for update
  to authenticated
  using (("user_id" = (select auth.uid())) and (select large_app.authz_actor_may_write()))
  with
    check
    (("user_id" = (select auth.uid()) and ("organization_id" is null or "organization_id" =
    any(array(select better_supabase.tenant_ids_with('notifications.read'))))) and
    (select large_app.authz_actor_may_write()));

create policy "bsb_notification_preferences_own_delete" on "large_app"."notification_preferences"
  for delete
  to authenticated
  using (("user_id" = (select auth.uid())) and (select large_app.authz_actor_may_write()));

create table "better_supabase"."notification_suppressions" (
  "id"                uuid        primary key default gen_random_uuid(),
  "channel"           text        not null default 'email',
  "address"           text        not null constraint bsb_notification_suppressions_address_check
    check ("address" = lower("address")),
  "user_id"           uuid        references auth.users (id) on delete cascade,
  "reason"            text        not null constraint bsb_notification_suppressions_reason_check
    check ("reason" in ('bounce', 'complaint', 'manual')),
  "provider"          text,
  "provider_event_id" text,
  "detail"            jsonb       not null default '{}',
  "created_at"        timestamptz not null default now(),
  unique ("channel", "address")
);

create index notification_suppressions_user_idx
  on "better_supabase"."notification_suppressions" ("user_id");

alter table "better_supabase"."notification_suppressions"
  enable row level security;

revoke all on "better_supabase"."notification_suppressions" from public, anon, authenticated;

grant select on "better_supabase"."notification_suppressions" to authenticated;

grant all on "better_supabase"."notification_suppressions" to service_role;

create policy bsb_notification_suppressions_read on "better_supabase"."notification_suppressions"
  for select
  to authenticated
  using ("user_id" = (select auth.uid()));

alter table "large_app"."notification_deliveries"
  add column if not exists "provider_status" text
    constraint bsb_notification_deliveries_provider_status_check
    check
    ("provider_status" in ('delayed', 'delivered', 'opened', 'clicked', 'bounced', 'complained'));

alter table "large_app"."notification_deliveries"
  add column if not exists "provider_status_at" timestamptz;

alter table "large_app"."notification_deliveries"
  add column if not exists "template_key" text;

create index if not exists notification_deliveries_provider_message_idx
  on "large_app"."notification_deliveries" ("provider", "provider_message_id")
  where "provider_message_id" is not null;

create table "better_supabase"."notification_delivery_events" (
  "id"                uuid        primary key default gen_random_uuid(),
  "delivery_id"       uuid        not null references "large_app"."notification_deliveries" ("id")
    on delete cascade,
  "tenant_id"         uuid,
  "kind"              text        not null constraint bsb_notification_delivery_events_kind_check
    check ("kind" in ('delayed', 'delivered', 'opened', 'clicked', 'bounced', 'complained')),
  "provider"          text,
  "provider_event_id" text        unique,
  "occurred_at"       timestamptz not null default now(),
  "detail"            jsonb       not null default '{}',
  "created_at"        timestamptz not null default now()
);

create index notification_delivery_events_delivery_idx
  on "better_supabase"."notification_delivery_events" ("delivery_id", "occurred_at");

alter table "better_supabase"."notification_delivery_events"
  enable row level security;

revoke all on "better_supabase"."notification_delivery_events" from public, anon, authenticated;

grant select on "better_supabase"."notification_delivery_events" to authenticated;

grant all on "better_supabase"."notification_delivery_events" to service_role;

create policy bsb_notification_delivery_events_read
  on "better_supabase"."notification_delivery_events"
  for select
  to authenticated
  using (exists (
    select 1 from "large_app"."notification_deliveries" d
    join "large_app"."notification_recipients" r on r."id" = d."recipient_id"
    where d."id" = "better_supabase"."notification_delivery_events"."delivery_id"
      and r."recipient_user_id" = (select auth.uid())
  ));

-- One email of the notifications a member held back: what was folded, and how
-- sending it went.
create table "better_supabase"."notification_digests" (
  "id"                  uuid        primary key default gen_random_uuid(),
  "user_id"             uuid        not null references auth.users (id) on delete cascade,
  "tenant_id"           uuid,
  "channel"             text        not null,
  "cadence"             text        not null constraint bsb_notification_digests_cadence_check
    check ("cadence" in ('daily', 'weekly')),
  "items"               jsonb       not null,
  "item_count"          integer     not null,
  "status"              text        not null default 'pending'
    constraint bsb_notification_digests_status_check
    check ("status" in ('pending', 'sent', 'failed', 'skipped')),
  "attempts"            integer     not null default 0,
  "attempted_at"        timestamptz,
  "error"               text,
  "provider_message_id" text,
  "sent_at"             timestamptz,
  "created_at"          timestamptz not null default now()
);

create index notification_digests_tenant_idx
  on "better_supabase"."notification_digests" ("tenant_id");

create index notification_digests_user_idx on "better_supabase"."notification_digests" ("user_id");

create index notification_digests_pending_idx
  on "better_supabase"."notification_digests" ("created_at")
  where "status" = 'pending';

alter table "better_supabase"."notification_digests"
  enable row level security;

revoke all on "better_supabase"."notification_digests" from public, anon, authenticated;

grant all on "better_supabase"."notification_digests" to service_role;

-- A member's choice for a type on a channel: the tenant's exact type, the
-- tenant's '*', the exact type anywhere, '*' anywhere, then the channel default.
create or replace function "better_supabase"."notification_enabled" (
  member  uuid,
  tenant  uuid,
  type    text,
  channel text
)
  returns boolean
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce((
    select p."enabled" and p."cadence" is distinct from 'off'
    from "large_app"."notification_preferences" p
    where p."user_id" = notification_enabled.member
      and p."channel" = notification_enabled.channel
      and (p."type" = notification_enabled.type or p."type" = '*')
      and (p."organization_id" is null or p."organization_id" = notification_enabled.tenant)
    order by p."organization_id" is null, p."type" = '*'
    limit 1
  ), case notification_enabled.channel when 'in_app' then true else false end)
$$;

revoke execute
  on function "better_supabase"."notification_enabled"(uuid, uuid, text, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."notification_enabled"(uuid, uuid, text, text)
  to service_role;

-- Sends one notification: the event once (per key), a recipient row per
-- member who wants it on some channel, and a delivery per enabled channel.
-- Clients can't insert notifications; they call this, which checks the send
-- permission and records them as the actor.
create or replace function "better_supabase"."send_notification" (
  notification jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_type text := notification ->> 'type';
  v_tenant uuid := nullif(notification ->> 'tenant', '')::uuid;
  v_actor uuid := coalesce(nullif(notification ->> 'actor', '')::uuid, auth.uid());
  v_subject_type text := notification ->> 'subject_type';
  v_subject_id text := notification ->> 'subject_id';
  v_priority text := coalesce(notification ->> 'priority', 'normal');
  v_key text := nullif(notification ->> 'key', '');
  v_activity text := coalesce(notification ->> 'activity', 'participating');
  v_channels text[] := case
    when jsonb_typeof(notification -> 'channels') = 'array'
      then array(select jsonb_array_elements_text(notification -> 'channels'))
    else array['in_app', 'email']::text[]
  end;
  v_recipients uuid[] := array(
    select x::uuid from jsonb_array_elements_text(coalesce(notification -> 'recipients', '[]')) x
  );
  v_extra uuid[];
  v_event uuid;
  v_hash text;
  v_want_members uuid[];
  v_want_channels text[];
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_type is null or btrim(v_type) = '' then
    raise exception 'A notification needs a type' using errcode = '22023', hint = 'NOTIFICATION_TYPE_REQUIRED';
  end if;
  if not (v_priority = any(array['low', 'normal', 'high', 'urgent']::text[])) then
    raise exception 'Unknown notification priority' using errcode = '22023', hint = 'NOTIFICATION_PRIORITY_UNKNOWN';
  end if;
  if v_activity not in ('participating', 'all') then
    raise exception 'activity must be participating or all' using errcode = '22023', hint = 'NOTIFICATION_ACTIVITY_UNKNOWN';
  end if;
  if notification ? 'actions' and jsonb_typeof(notification -> 'actions') <> 'null' and (
    jsonb_typeof(notification -> 'actions') <> 'array'
    or jsonb_array_length(notification -> 'actions') > 10
    or exists (
      select 1 from jsonb_array_elements(notification -> 'actions') a
      where jsonb_typeof(a) <> 'object'
        or jsonb_typeof(a -> 'key') is distinct from 'string'
        or (a ->> 'key') !~ '^[A-Za-z0-9_.:-]{1,64}$'
        or jsonb_typeof(a -> 'label') is distinct from 'string'
        or length(a ->> 'label') not between 1 and 100
        or (a ? 'operation' and jsonb_typeof(a -> 'operation') <> 'null' and (jsonb_typeof(a -> 'operation') <> 'string' or length(a ->> 'operation') not between 1 and 200))
        or (a ? 'payload' and jsonb_typeof(a -> 'payload') not in ('object', 'null'))
        or exists (select 1 from jsonb_object_keys(a) k where k not in ('key', 'label', 'operation', 'payload'))
    )
    or (select count(distinct a ->> 'key') from jsonb_array_elements(notification -> 'actions') a) <> jsonb_array_length(notification -> 'actions')
  ) then
    raise exception 'actions must be at most 10 { key, label, operation, payload } objects with unique keys' using errcode = '22023', hint = 'NOTIFICATION_ACTIONS_INVALID';
  end if;
  -- An action runs an operation for whoever presses it, so only the app's
  -- server (the service role) sends one.
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and jsonb_typeof(notification -> 'actions') = 'array' and jsonb_array_length(notification -> 'actions') > 0 then
    raise exception 'Only the service role sends notifications with actions' using errcode = '42501', hint = 'NOTIFICATION_ACTIONS_FORBIDDEN';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    if v_tenant is null or not coalesce(better_supabase.member_can(auth.uid(), v_tenant, 'notifications.send'), false) then
      raise exception 'Not allowed to send notifications here' using errcode = '42501', hint = 'NOTIFICATION_FORBIDDEN';
    end if;
    v_actor := auth.uid();
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."before_notification_send"(jsonb)');
  begin
    if v_hook is not null then
      execute format('select %s($1::jsonb)', v_hook::oid::regproc)
        using notification;
    end if;
  end;
  if to_regprocedure('"public"."notification_audience"(jsonb)') is not null then
    execute format('select %s($1)', to_regprocedure('"public"."notification_audience"(jsonb)')::oid::regproc) into v_extra using notification;
    v_recipients := v_recipients || coalesce(v_extra, '{}');
  end if;
  if v_subject_type is not null and v_subject_id is not null then
    -- watchers: false sends to the named recipients only; ignore still holds.
    if coalesce((notification ->> 'watchers')::boolean, true) then
      v_recipients := v_recipients || array(
        select s."user_id" from "large_app"."notification_subscriptions" s
        where s."subject_type" = v_subject_type and s."subject_id" = v_subject_id and (s."organization_id" = v_tenant or (s."organization_id" is null and v_tenant is null))
          and (s."level" = 'all' or (v_activity = 'participating' and s."level" = 'participating'))
      );
    end if;
    v_recipients := array(
      select x from unnest(v_recipients) x
      where not exists (
        select 1 from "large_app"."notification_subscriptions" s
        where s."subject_type" = v_subject_type and s."subject_id" = v_subject_id and (s."organization_id" = v_tenant or (s."organization_id" is null and v_tenant is null))
          and s."level" = 'ignore' and s."user_id" = x
      )
    );
  end if;
  
  if nullif(notification ->> 'permission', '') is not null and v_tenant is null then
    raise exception 'A permission audience needs a tenant' using errcode = '22023', hint = 'NOTIFICATION_PERMISSION_NEEDS_TENANT';
  end if;
  if nullif(notification ->> 'permission', '') is not null then
    v_recipients := v_recipients || coalesce(array(select u from large_app.authz_organization_users_with((notification ->> 'permission'), v_tenant) as t(u)), '{}');
  end if;
  -- exclude: users the composer already reached (the mentioned ones, say).
  if jsonb_typeof(notification -> 'exclude') = 'array' then
    v_recipients := array(
      select x from unnest(v_recipients) x
      where not x = any (array(select e::uuid from jsonb_array_elements_text(notification -> 'exclude') e))
    );
  end if;
  if v_actor is not null and not coalesce((notification ->> 'include_actor')::boolean, false) then
    v_recipients := array_remove(v_recipients, v_actor);
  end if;
  if v_tenant is not null then
    v_recipients := array(
      select x from unnest(v_recipients) x
      where coalesce(better_supabase.member_can(x, v_tenant, 'notifications.read'), false)
    );
  end if;
  v_recipients := array(select distinct x from unnest(v_recipients) x where x is not null);
  if cardinality(v_recipients) > 1000 then
    raise exception 'A notification reaches at most 1000 recipients' using errcode = '22023', hint = 'NOTIFICATION_TOO_MANY_RECIPIENTS';
  end if;
  select coalesce(array_agg(w.member), '{}'), coalesce(array_agg(w.channel), '{}')
  into v_want_members, v_want_channels
  from (
    select w.member, w.channel from (
      select distinct on (x, c) x as member, c as channel, coalesce(p."enabled", case c when 'in_app' then true else false end) and p."cadence" is distinct from 'off' as enabled
      from unnest(v_recipients) x cross join unnest(v_channels) c
      left join "large_app"."notification_preferences" p
        on p."user_id" = x and p."channel" = c
        and (p."type" = v_type or p."type" = '*')
        and (p."organization_id" is null or p."organization_id" = v_tenant)
      order by x, c, p."organization_id" is null, p."type" = '*'
    ) w
    where w.enabled
  ) w;
  v_recipients := array(select distinct x from unnest(v_want_members) x);
  if cardinality(v_recipients) = 0 then
    return null;
  end if;

  -- Without a key column, a keyed event gets an id derived from the key.
  if v_key is null then
    v_event := gen_random_uuid();
  else
    v_hash := md5(coalesce(v_tenant::text, '') || ':' || v_key);
    select ev."id" into v_event from "large_app"."notification_events" ev where ev."id" = v_hash::uuid;
    v_event := coalesce(v_event, overlay(overlay(v_hash placing '8' from 13 for 1) placing to_hex(8 | (('x' || substr(v_hash, 17, 1))::bit(4)::integer & 3)) from 17 for 1)::uuid);
  end if;
  insert into "large_app"."notification_events" ("id", "type", "metadata", "organization_id", "actor_user_id", "subject_type", "subject_id", "subject_label", "summary", "action_path", "actions", "priority", "created_by")
  values (v_event, v_type, coalesce(notification -> 'data', '{}'), v_tenant, v_actor, v_subject_type, v_subject_id, notification ->> 'subject_label', notification ->> 'summary', notification ->> 'action_path', nullif(notification -> 'actions', 'null'::jsonb), v_priority, auth.uid())
  on conflict do nothing;

  insert into "large_app"."notification_recipients" ("event_id", "organization_id", "recipient_user_id", "dismissed_at", "resolved_at", "created_at")
  select v_event, v_tenant, x, case when exists (select 1 from unnest(v_want_members, v_want_channels) w(member, channel) where w.member = x and w.channel = 'in_app') then null else now() end, case when coalesce((notification ->> 'resolved')::boolean, false) then now() end, clock_timestamp()
  from unnest(v_recipients) x
  on conflict do nothing;
  insert into "large_app"."notification_deliveries" ("recipient_id", "organization_id", "channel", "status", "delivered_at")
  select rc."id", v_tenant, c, case when c = 'in_app' then 'sent' else case when "better_supabase"."notification_cadence"(rc."recipient_user_id", v_tenant, v_type, c) in ('daily', 'weekly') then 'held' else 'pending' end end, case when c = 'in_app' then now() end
  from "large_app"."notification_recipients" rc
  join unnest(v_want_members, v_want_channels) w(member, c) on w.member = rc."recipient_user_id"
  where rc."event_id" = v_event
  on conflict do nothing;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_notify"(uuid)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid)', v_hook::oid::regproc)
        using v_event;
    end if;
  end;
  perform "better_supabase".emit_event('notification.created', jsonb_build_object('notificationId', v_event, 'organizationId', v_tenant::text, 'type', v_type, 'recipientIds', to_jsonb(v_recipients)), 'notifications/' || v_event::text, (v_tenant)::text, 'notification.created:' || v_event::text, 'domain');
  return jsonb_build_object('id', v_event, 'recipients', to_jsonb(v_recipients));
end;
$$;

create or replace function "better_supabase"."notify" (
  notification jsonb
)
  returns uuid
  language sql
  security invoker
  set search_path = ''
  as $$
  select ("better_supabase"."send_notification"(notification) ->> 'id')::uuid
$$;

-- send_notification for a batch in one call (the outbox sink): each
-- element is one notification, keeps its checks and returns
-- {"notification"} (null when nobody was left) or {"error"} in order.
create or replace function "better_supabase"."send_notifications" (
  events jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  batch_event jsonb;
  results jsonb := '[]';
  batch_result jsonb;
  failed_state text;
  failed_message text;
  failed_hint text;
begin
  if pg_catalog.jsonb_typeof(events) is distinct from 'array' then
    raise exception '"send_notifications" takes a jsonb array of events'
      using errcode = '22023', hint = 'NOTIFICATION_BATCH_NOT_ARRAY';
  end if;
  if pg_catalog.jsonb_array_length(events) > 1000 then
    raise exception '"send_notifications" got % events, more than 1000', pg_catalog.jsonb_array_length(events)
      using errcode = '22023', hint = 'NOTIFICATION_BATCH_TOO_LARGE';
  end if;
  for batch_event in select e from pg_catalog.jsonb_array_elements(events) e loop
    begin
      batch_result := "better_supabase"."send_notification"(
        notification => batch_event
      );
      results := results || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('notification', batch_result));
    exception when others then
      get stacked diagnostics
        failed_state = returned_sqlstate,
        failed_message = message_text,
        failed_hint = pg_exception_hint;
      results := results || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'error', pg_catalog.jsonb_build_object('code', failed_state, 'message', failed_message, 'hint', nullif(failed_hint, ''))
      ));
    end;
  end loop;
  return results;
end;
$$;

revoke execute on function "better_supabase"."send_notification"(jsonb) from public, anon;

grant execute
  on function "better_supabase"."send_notification"(jsonb)
  to authenticated, service_role;

revoke execute on function "better_supabase"."notify"(jsonb) from public, anon;

grant execute on function "better_supabase"."notify"(jsonb) to authenticated, service_role;

revoke execute on function "better_supabase"."send_notifications"(jsonb) from public, anon;

grant execute
  on function "better_supabase"."send_notifications"(jsonb)
  to authenticated, service_role;

-- The signed-in user's notifications, newest first, without dismissed ones.
-- status: all, unread, read or unresolved. Page with the last item's
-- created_at and id (before, before_id).
create or replace function "better_supabase"."list_notifications" (
  tenant        uuid        default null,
  status        text        default 'all',
  types         text[]      default null,
  before        timestamptz default null,
  max_items     integer     default 50,
  before_id     uuid        default null,
  subject_types text[]      default null,
  search        text        default null,
  read          boolean     default null,
  resolved      boolean     default null,
  dismissed     boolean     default false
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_where text;
  result jsonb;
begin
  v_where := $q$rc."recipient_user_id" = $1 and (rc."snoozed_until" <= now() or rc."snoozed_until" is null)$q$;
  if coalesce(list_notifications.status, 'all') = 'settled' then
    v_where := v_where || $q$ and (rc."resolved_at" is not null or rc."dismissed_at" is not null)$q$;
  elsif list_notifications.dismissed is not null then
    v_where := v_where || case when list_notifications.dismissed
      then $q$ and rc."dismissed_at" is not null$q$
      else $q$ and rc."dismissed_at" is null$q$ end;
  end if;
  if list_notifications.read is not null then
    v_where := v_where || case when list_notifications.read
      then $q$ and rc."read_at" is not null$q$
      else $q$ and rc."read_at" is null$q$ end;
  end if;
  if list_notifications.resolved is not null then
    v_where := v_where || case when list_notifications.resolved
      then $q$ and rc."resolved_at" is not null$q$
      else $q$ and rc."resolved_at" is null$q$ end;
  end if;
  if list_notifications.tenant is not null then
    v_where := v_where || $q$ and rc."organization_id" = $2$q$;
  end if;
  if list_notifications.types is not null then
    v_where := v_where || $q$ and ev."type" = any($3)$q$;
  end if;
  if list_notifications.subject_types is not null then
    v_where := v_where || $q$ and ev."subject_type" = any($4)$q$;
  end if;
  if btrim(coalesce(list_notifications.search, '')) <> '' then
    v_where := v_where || $q$ and (concat_ws(' ', ev."summary", ev."subject_label", ev."type") ilike $5 or exists (select 1 from "large_app"."profiles" pr where pr."user_id" = ev."actor_user_id" and concat_ws(' ', pr."username", pr."first_name", pr."last_name") ilike $5))$q$;
  end if;
  case coalesce(list_notifications.status, 'all')
    when 'unread' then v_where := v_where || $q$ and rc."read_at" is null$q$;
    when 'read' then v_where := v_where || $q$ and rc."read_at" is not null$q$;
    when 'unresolved' then v_where := v_where || $q$ and rc."resolved_at" is null$q$;
    else null;
  end case;
  if list_notifications.before is not null then
    v_where := v_where || $q$ and (rc."created_at", rc."id") < ($9, $10)$q$;
  end if;
  execute $q$select coalesce(jsonb_agg(x.item order by x.created_at desc, x.id desc), '[]')
  from (
    select jsonb_build_object('id', rc."id", 'event_id', ev."id", 'type', ev."type", 'data', ev."metadata", 'created_at', rc."created_at", 'read_at', rc."read_at", 'tenant', ev."organization_id", 'actor_id', ev."actor_user_id", 'subject_type', ev."subject_type", 'subject_id', ev."subject_id", 'subject_label', ev."subject_label", 'summary', ev."summary", 'action_path', ev."action_path", 'actions', ev."actions", 'priority', ev."priority", 'resolved_at', rc."resolved_at", 'resolution', rc."resolution") as item, rc."created_at" as created_at, rc."id" as id
    from "large_app"."notification_recipients" rc
    join "large_app"."notification_events" ev on ev."id" = rc."event_id"
    where $q$ || v_where || $q$
    order by rc."created_at" desc, rc."id" desc
    limit $11
  ) x$q$
  into result
  using auth.uid(), list_notifications.tenant, list_notifications.types, list_notifications.subject_types,
    case when btrim(coalesce(list_notifications.search, '')) = '' then null else '%' || replace(replace(replace(btrim(list_notifications.search), chr(92), chr(92) || chr(92)), '%', chr(92) || '%'), '_', chr(92) || '_') || '%' end, list_notifications.read, list_notifications.resolved, list_notifications.dismissed,
    list_notifications.before, coalesce(list_notifications.before_id, '00000000-0000-0000-0000-000000000000'::uuid),
    least(coalesce(list_notifications.max_items, 50), 500);
  return result;
end;
$$;

create or replace function "better_supabase"."notification_page" (
  tenant        uuid        default null,
  status        text        default 'all',
  types         text[]      default null,
  subject_types text[]      default null,
  search        text        default null,
  max_items     integer     default 50,
  read          boolean     default null,
  resolved      boolean     default null,
  dismissed     boolean     default false,
  before        timestamptz default null,
  before_id     uuid        default null,
  total_cap     integer     default 10000,
  exclude_types text[]      default null,
  subject_ids   text[]      default null,
  any_of        jsonb       default null,
  order_by      text        default 'newest'
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
declare
  v_where text;
  v_total_where text;
  v_any text;
  v_limit integer := least(greatest(coalesce(notification_page.max_items, 50), 1), 500);
  v_order text;
  v_items jsonb;
  v_total bigint;
  v_args_cap integer := notification_page.total_cap;
begin
  v_order := case coalesce(notification_page.order_by, 'newest')
    when 'newest' then 'rc."created_at" desc, rc."id" desc'
    when 'oldest' then 'rc."created_at", rc."id"'
    when 'type' then 'ev."type" collate "C", rc."created_at" desc, rc."id" desc'
    when 'type_desc' then 'ev."type" collate "C" desc, rc."created_at" desc, rc."id" desc'
    when 'subject' then 'lower(coalesce(ev."subject_label", '''')) collate "C", rc."created_at" desc, rc."id" desc'
    when 'subject_desc' then 'lower(coalesce(ev."subject_label", '''')) collate "C" desc, rc."created_at" desc, rc."id" desc'
    when 'status' then 'case when rc."resolved_at" is not null then 2 when rc."read_at" is null then 0 else 1 end, rc."created_at" desc, rc."id" desc'
    when 'status_desc' then 'case when rc."resolved_at" is not null then 2 when rc."read_at" is null then 0 else 1 end desc, rc."created_at" desc, rc."id" desc'
  end;
  if v_order is null then
    raise exception 'order_by is one of newest, oldest, type, type_desc, subject, subject_desc, status, status_desc, not %', notification_page.order_by using errcode = '22023';
  end if;
  if notification_page.before is not null and notification_page.before_id is null and coalesce(notification_page.order_by, 'newest') not in ('newest', 'oldest') then
    raise exception 'order % continues from the last item (its createdAt and id), not an instant', notification_page.order_by using errcode = '22023';
  end if;
  v_where := $q$rc."recipient_user_id" = $1 and (rc."snoozed_until" <= now() or rc."snoozed_until" is null)$q$;
  if coalesce(notification_page.status, 'all') = 'settled' then
    v_where := v_where || $q$ and (rc."resolved_at" is not null or rc."dismissed_at" is not null)$q$;
  elsif notification_page.dismissed is not null then
    v_where := v_where || case when notification_page.dismissed
      then $q$ and rc."dismissed_at" is not null$q$
      else $q$ and rc."dismissed_at" is null$q$ end;
  end if;
  if notification_page.read is not null then
    v_where := v_where || case when notification_page.read
      then $q$ and rc."read_at" is not null$q$
      else $q$ and rc."read_at" is null$q$ end;
  end if;
  if notification_page.resolved is not null then
    v_where := v_where || case when notification_page.resolved
      then $q$ and rc."resolved_at" is not null$q$
      else $q$ and rc."resolved_at" is null$q$ end;
  end if;
  if notification_page.tenant is not null then
    v_where := v_where || $q$ and rc."organization_id" = $2$q$;
  end if;
  if notification_page.types is not null then
    v_where := v_where || $q$ and ev."type" = any($3)$q$;
  end if;
  if notification_page.subject_types is not null then
    v_where := v_where || $q$ and ev."subject_type" = any($4)$q$;
  end if;
  if btrim(coalesce(notification_page.search, '')) <> '' then
    v_where := v_where || $q$ and (concat_ws(' ', ev."summary", ev."subject_label", ev."type") ilike $5 or exists (select 1 from "large_app"."profiles" pr where pr."user_id" = ev."actor_user_id" and concat_ws(' ', pr."username", pr."first_name", pr."last_name") ilike $5))$q$;
  end if;
  case coalesce(notification_page.status, 'all')
    when 'unread' then v_where := v_where || $q$ and rc."read_at" is null$q$;
    when 'read' then v_where := v_where || $q$ and rc."read_at" is not null$q$;
    when 'unresolved' then v_where := v_where || $q$ and rc."resolved_at" is null$q$;
    else null;
  end case;
  if notification_page.exclude_types is not null then
    v_where := v_where || $q$ and ev."type" <> all($11)$q$;
  end if;
  if notification_page.subject_ids is not null then
    v_where := v_where || $q$ and ev."subject_id" = any($12)$q$;
  end if;
  if notification_page.any_of is not null then
    if jsonb_typeof(notification_page.any_of) <> 'array'
      or exists (select 1 from jsonb_array_elements(notification_page.any_of) g where jsonb_typeof(g) <> 'object') then
      raise exception 'any_of is an array of filter objects' using errcode = '22023';
    end if;
    select coalesce(string_agg('(' || concat_ws(' and ', 'true', case when g ? 'types' then format('ev."type" = any(%L::text[])', array(select jsonb_array_elements_text(g -> 'types'))) end, case when g ? 'exclude_types' then format('ev."type" <> all(%L::text[])', array(select jsonb_array_elements_text(g -> 'exclude_types'))) end, case when g ? 'subject_types' then format('ev."subject_type" = any(%L::text[])', array(select jsonb_array_elements_text(g -> 'subject_types'))) end, case (g ->> 'read')::boolean when true then 'rc."read_at" is not null' when false then 'rc."read_at" is null' end, case (g ->> 'resolved')::boolean when true then 'rc."resolved_at" is not null' when false then 'rc."resolved_at" is null' end) || ')', ' or '), 'false')
    into v_any
    from jsonb_array_elements(notification_page.any_of) g;
    v_where := v_where || ' and (' || v_any || ')';
  end if;
  -- The total counts every match, also the rows before the cursor.
  v_total_where := v_where;
  -- The page continues after the cursor row in its own order, by key, so it
  -- never reads the rows before it.
  if notification_page.before is not null then
    v_where := v_where || ' and ' || case coalesce(notification_page.order_by, 'newest')
      when 'newest' then '(rc."created_at", rc."id") < ($9, $10)'
      when 'oldest' then '(rc."created_at", rc."id") > ($9, $10)'
      when 'type' then '(ev."type" collate "C" > (select ce."type" from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) collate "C" or (ev."type" collate "C" = (select ce."type" from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) collate "C" and (rc."created_at", rc."id") < ($9, $10)))'
      when 'type_desc' then '(ev."type" collate "C" < (select ce."type" from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) collate "C" or (ev."type" collate "C" = (select ce."type" from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) collate "C" and (rc."created_at", rc."id") < ($9, $10)))'
      when 'subject' then '(lower(coalesce(ev."subject_label", '''')) collate "C" > (select lower(coalesce(ce."subject_label", '''')) from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) collate "C" or (lower(coalesce(ev."subject_label", '''')) collate "C" = (select lower(coalesce(ce."subject_label", '''')) from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) collate "C" and (rc."created_at", rc."id") < ($9, $10)))'
      when 'subject_desc' then '(lower(coalesce(ev."subject_label", '''')) collate "C" < (select lower(coalesce(ce."subject_label", '''')) from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) collate "C" or (lower(coalesce(ev."subject_label", '''')) collate "C" = (select lower(coalesce(ce."subject_label", '''')) from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) collate "C" and (rc."created_at", rc."id") < ($9, $10)))'
      when 'status' then '(case when rc."resolved_at" is not null then 2 when rc."read_at" is null then 0 else 1 end > (select case when cr."resolved_at" is not null then 2 when cr."read_at" is null then 0 else 1 end from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) or (case when rc."resolved_at" is not null then 2 when rc."read_at" is null then 0 else 1 end = (select case when cr."resolved_at" is not null then 2 when cr."read_at" is null then 0 else 1 end from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) and (rc."created_at", rc."id") < ($9, $10)))'
      when 'status_desc' then '(case when rc."resolved_at" is not null then 2 when rc."read_at" is null then 0 else 1 end < (select case when cr."resolved_at" is not null then 2 when cr."read_at" is null then 0 else 1 end from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) or (case when rc."resolved_at" is not null then 2 when rc."read_at" is null then 0 else 1 end = (select case when cr."resolved_at" is not null then 2 when cr."read_at" is null then 0 else 1 end from "large_app"."notification_recipients" cr join "large_app"."notification_events" ce on ce."id" = cr."event_id" where cr."id" = $10 and cr."recipient_user_id" = $1) and (rc."created_at", rc."id") < ($9, $10)))'
    end;
  end if;
  -- One row more than the page says whether another page exists, and the
  -- total stops counting at total_cap (null counts every row), so a large
  -- inbox never counts all of it.
  execute $q$select coalesce(jsonb_agg(p.item order by p.n), '[]')
  from (
    select row_number() over () as n, q.item
    from (
      select jsonb_build_object('id', rc."id", 'event_id', ev."id", 'type', ev."type", 'data', ev."metadata", 'created_at', rc."created_at", 'read_at', rc."read_at", 'tenant', ev."organization_id", 'actor_id', ev."actor_user_id", 'subject_type', ev."subject_type", 'subject_id', ev."subject_id", 'subject_label', ev."subject_label", 'summary', ev."summary", 'action_path', ev."action_path", 'actions', ev."actions", 'priority', ev."priority", 'resolved_at', rc."resolved_at", 'resolution', rc."resolution") as item
      from "large_app"."notification_recipients" rc
      join "large_app"."notification_events" ev on ev."id" = rc."event_id"
      where $q$ || v_where || $q$
      order by $q$ || v_order || $q$
      limit $13 + 1
    ) q
  ) p$q$
  into v_items
  using auth.uid(), notification_page.tenant, notification_page.types, notification_page.subject_types,
    case when btrim(coalesce(notification_page.search, '')) = '' then null else '%' || replace(replace(replace(btrim(notification_page.search), chr(92), chr(92) || chr(92)), '%', chr(92) || '%'), '_', chr(92) || '_') || '%' end, notification_page.read, notification_page.resolved, notification_page.dismissed,
    notification_page.before, coalesce(notification_page.before_id, '00000000-0000-0000-0000-000000000000'::uuid),
    notification_page.exclude_types, notification_page.subject_ids, v_limit;
  execute $q$select count(*) from (
    select 1 from "large_app"."notification_recipients" rc
    join "large_app"."notification_events" ev on ev."id" = rc."event_id"
    where $q$ || v_total_where || case when v_args_cap is null then '' else format(' limit %s', greatest(v_args_cap, 1)) end || $q$
  ) c$q$
  into v_total
  using auth.uid(), notification_page.tenant, notification_page.types, notification_page.subject_types,
    case when btrim(coalesce(notification_page.search, '')) = '' then null else '%' || replace(replace(replace(btrim(notification_page.search), chr(92), chr(92) || chr(92)), '%', chr(92) || '%'), '_', chr(92) || '_') || '%' end, notification_page.read, notification_page.resolved, notification_page.dismissed,
    notification_page.before, coalesce(notification_page.before_id, '00000000-0000-0000-0000-000000000000'::uuid),
    notification_page.exclude_types, notification_page.subject_ids;
  return jsonb_build_object(
    'items', coalesce((select jsonb_agg(x.value order by x.ordinality) from jsonb_array_elements(v_items) with ordinality x(value, ordinality) where x.ordinality <= v_limit), '[]'),
    'hasMore', jsonb_array_length(v_items) > v_limit,
    'limit', v_limit,
    'total', v_total,
    'totalCapped', v_args_cap is not null and v_total >= v_args_cap
  );
end;
$$;

-- Unread and, for the types in actionable, unresolved counts. Each count stops
-- at cap (default 100, null counts every row), so a badge reads at most cap
-- rows through the unread index however large the inbox is.
create or replace function "better_supabase"."notification_counts" (
  tenant     uuid    default null,
  actionable text[]  default null,
  cap        integer default 100
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_build_object(
    'unread', (
      select count(*) from (
        select 1 from "large_app"."notification_recipients" rc
        where rc."recipient_user_id" = auth.uid()
          and rc."read_at" is null
          and rc."dismissed_at" is null
          and (rc."snoozed_until" <= now() or rc."snoozed_until" is null)
          and (notification_counts.tenant is null or rc."organization_id" = notification_counts.tenant)
        limit notification_counts.cap
      ) u
    ),
    'actionable', coalesce(act.rows, 0),
    'actionable_subjects', coalesce(act.subjects, 0)
  )
  from (select 1) one
  left join lateral (
    select count(*) as rows, count(distinct a.subject_key) as subjects
    from (
      select case when ev."subject_type" is not null and ev."subject_id" is not null then jsonb_build_array(ev."organization_id", ev."subject_type", ev."subject_id")::text else rc."id"::text end as subject_key
      from "large_app"."notification_recipients" rc
      join "large_app"."notification_events" ev on ev."id" = rc."event_id"
      where cardinality(coalesce(notification_counts.actionable, '{}')) > 0
        and rc."recipient_user_id" = auth.uid()
        and rc."dismissed_at" is null
        and rc."resolved_at" is null and ev."type" = any(coalesce(notification_counts.actionable, '{}'))
        and (notification_counts.tenant is null or rc."organization_id" = notification_counts.tenant)
      limit notification_counts.cap
    ) a
  ) act on true
$$;

create or replace function "better_supabase"."get_notification" (
  id uuid
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select jsonb_build_object('id', rc."id", 'event_id', ev."id", 'type', ev."type", 'data', ev."metadata", 'created_at', rc."created_at", 'read_at', rc."read_at", 'tenant', ev."organization_id", 'actor_id', ev."actor_user_id", 'subject_type', ev."subject_type", 'subject_id', ev."subject_id", 'subject_label', ev."subject_label", 'summary', ev."summary", 'action_path', ev."action_path", 'actions', ev."actions", 'priority', ev."priority", 'resolved_at', rc."resolved_at", 'resolution', rc."resolution")
  from "large_app"."notification_recipients" rc
  join "large_app"."notification_events" ev on ev."id" = rc."event_id"
  where rc."id" = get_notification.id
    and rc."recipient_user_id" = auth.uid()
$$;

create or replace function "better_supabase"."mark_notifications_unread" (
  ids    uuid[],
  tenant uuid   default null
)
  returns jsonb
  language sql
  security definer
  set search_path = ''
  as $$
  select better_supabase.raise_actor_readonly() where not (large_app.authz_actor_may_write());

  with rc as (
    update "large_app"."notification_recipients" rc set "read_at" = null
    where rc."recipient_user_id" = auth.uid()
      and rc."read_at" is not null
      and rc."dismissed_at" is null
      and rc."id" = any(mark_notifications_unread.ids)
      and (mark_notifications_unread.tenant is null or rc."organization_id" = mark_notifications_unread.tenant)
    returning rc.*
  )
  select jsonb_build_object(
    'count', count(*),
    'items', coalesce(jsonb_agg(jsonb_build_object('id', rc."id", 'event_id', ev."id", 'type', ev."type", 'data', ev."metadata", 'created_at', rc."created_at", 'read_at', rc."read_at", 'tenant', ev."organization_id", 'actor_id', ev."actor_user_id", 'subject_type', ev."subject_type", 'subject_id', ev."subject_id", 'subject_label', ev."subject_label", 'summary', ev."summary", 'action_path', ev."action_path", 'actions', ev."actions", 'priority', ev."priority", 'resolved_at', rc."resolved_at", 'resolution', rc."resolution") order by rc."created_at" desc, rc."id" desc) filter (where rc."recipient_user_id" = auth.uid()), '[]')
  )
  from rc
  join "large_app"."notification_events" ev on ev."id" = rc."event_id"
$$;

create or replace function "better_supabase"."mark_notifications_read" (
  ids    uuid[] default null,
  tenant uuid   default null
)
  returns jsonb
  language sql
  security definer
  set search_path = ''
  as $$
  select better_supabase.raise_actor_readonly() where not (large_app.authz_actor_may_write());

  with rc as (
    update "large_app"."notification_recipients" rc set "read_at" = now()
    where rc."recipient_user_id" = auth.uid()
      and rc."read_at" is null
      and rc."dismissed_at" is null
      and rc."id" in (
        select picked from unnest(mark_notifications_read.ids) picked
        union all
        select all_rc."id" from "large_app"."notification_recipients" all_rc
        where mark_notifications_read.ids is null and all_rc."recipient_user_id" = auth.uid() and all_rc."read_at" is null
      )
      and (mark_notifications_read.tenant is null or rc."organization_id" = mark_notifications_read.tenant)
    returning rc.*
  )
  select jsonb_build_object(
    'count', count(*),
    'items', coalesce(jsonb_agg(jsonb_build_object('id', rc."id", 'event_id', ev."id", 'type', ev."type", 'data', ev."metadata", 'created_at', rc."created_at", 'read_at', rc."read_at", 'tenant', ev."organization_id", 'actor_id', ev."actor_user_id", 'subject_type', ev."subject_type", 'subject_id', ev."subject_id", 'subject_label', ev."subject_label", 'summary', ev."summary", 'action_path', ev."action_path", 'actions', ev."actions", 'priority', ev."priority", 'resolved_at', rc."resolved_at", 'resolution', rc."resolution") order by rc."created_at" desc, rc."id" desc) filter (where rc."recipient_user_id" = auth.uid()), '[]')
  )
  from rc
  join "large_app"."notification_events" ev on ev."id" = rc."event_id"
$$;

create or replace function "better_supabase"."dismiss_notifications" (
  ids uuid[]
)
  returns jsonb
  language sql
  security definer
  set search_path = ''
  as $$
  select better_supabase.raise_actor_readonly() where not (large_app.authz_actor_may_write());

  with rc as (
    update "large_app"."notification_recipients" rc
    set "dismissed_at" = now(), "read_at" = coalesce(rc."read_at", now())
    where rc."recipient_user_id" = auth.uid()
      and rc."dismissed_at" is null
      and rc."id" = any(dismiss_notifications.ids)
    returning rc.*
  )
  select jsonb_build_object(
    'count', count(*),
    'items', coalesce(jsonb_agg(jsonb_build_object('id', rc."id", 'event_id', ev."id", 'type', ev."type", 'data', ev."metadata", 'created_at', rc."created_at", 'read_at', rc."read_at", 'tenant', ev."organization_id", 'actor_id', ev."actor_user_id", 'subject_type', ev."subject_type", 'subject_id', ev."subject_id", 'subject_label', ev."subject_label", 'summary', ev."summary", 'action_path', ev."action_path", 'actions', ev."actions", 'priority', ev."priority", 'resolved_at', rc."resolved_at", 'resolution', rc."resolution") order by rc."created_at" desc, rc."id" desc) filter (where rc."recipient_user_id" = auth.uid()), '[]')
  )
  from rc
  join "large_app"."notification_events" ev on ev."id" = rc."event_id"
$$;

-- Marks every recipient's notification of this type about this subject
-- resolved (and read), e.g. once the approval it asked for is given.
-- resolution records how, e.g. {"action": "approve"}.

create or replace function "better_supabase"."resolve_notifications" (
  type         text,
  subject_type text,
  subject_id   text,
  tenant       uuid  default null,
  resolution   jsonb default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_changed jsonb;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) or coalesce(better_supabase.member_can(auth.uid(), resolve_notifications.tenant, 'notifications.send'), false)) then
    raise exception 'Not allowed to resolve notifications here' using errcode = '42501', hint = 'NOTIFICATION_FORBIDDEN';
  end if;
  if resolve_notifications.resolution is not null and jsonb_typeof(resolve_notifications.resolution) <> 'object' then
    raise exception 'resolution must be a JSON object' using errcode = '22023', hint = 'NOTIFICATION_RESOLUTION_INVALID';
  end if;
  with rc as (
    update "large_app"."notification_recipients" rc
    set "resolved_at" = now(), "read_at" = coalesce(rc."read_at", now()), "resolution" = resolve_notifications.resolution
    from "large_app"."notification_events" ev
    where ev."id" = rc."event_id"
      and ev."type" = resolve_notifications.type
      and ev."subject_type" = resolve_notifications.subject_type
      and ev."subject_id" = resolve_notifications.subject_id
      and ev."organization_id" is not distinct from resolve_notifications.tenant
      and rc."resolved_at" is null
      and rc."dismissed_at" is null
    returning rc.*
  )
  select jsonb_build_object(
    'count', count(*),
    'items', coalesce(jsonb_agg(jsonb_build_object('id', rc."id", 'event_id', ev."id", 'type', ev."type", 'data', ev."metadata", 'created_at', rc."created_at", 'read_at', rc."read_at", 'tenant', ev."organization_id", 'actor_id', ev."actor_user_id", 'subject_type', ev."subject_type", 'subject_id', ev."subject_id", 'subject_label', ev."subject_label", 'summary', ev."summary", 'action_path', ev."action_path", 'actions', ev."actions", 'priority', ev."priority", 'resolved_at', rc."resolved_at", 'resolution', rc."resolution") order by rc."created_at" desc, rc."id" desc) filter (where rc."recipient_user_id" = auth.uid()), '[]')
  )
  from rc
  join "large_app"."notification_events" ev on ev."id" = rc."event_id" into v_changed;
  return v_changed;
end;
$$;

-- The public profile fields of the actors behind the caller's notifications,
-- keyed by user id, for list({ include: ['actor'] }). Only actors of the
-- caller's own notifications.
create or replace function "better_supabase"."notification_actors" (
  ids uuid[]
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_object_agg(pr."user_id"::text, jsonb_build_object('id', pr."user_id", 'username', pr."username", 'firstName', pr."first_name", 'lastName', pr."last_name", 'avatar', pr."avatar_path")), '{}')
  from "large_app"."profiles" pr
  where pr."user_id" = any(notification_actors.ids)
    and exists (
      select 1 from "large_app"."notification_recipients" rc
      join "large_app"."notification_events" ev on ev."id" = rc."event_id"
      where rc."recipient_user_id" = auth.uid() and ev."actor_user_id" = pr."user_id"
    )
$$;

revoke execute
  on function
    "better_supabase".list_notifications(uuid, text, text[], timestamptz, integer, uuid, text[],
    text, boolean, boolean, boolean)
  from public, anon;

grant execute
  on function
    "better_supabase".list_notifications(uuid, text, text[], timestamptz, integer, uuid, text[],
    text, boolean, boolean, boolean)
  to authenticated, service_role;

revoke execute
  on function
    "better_supabase".notification_page(uuid, text, text[], text[], text, integer, boolean, boolean,
    boolean, timestamptz, uuid, integer, text[], text[], jsonb, text)
  from public, anon;

grant execute
  on function
    "better_supabase".notification_page(uuid, text, text[], text[], text, integer, boolean, boolean,
    boolean, timestamptz, uuid, integer, text[], text[], jsonb, text)
  to authenticated, service_role;

revoke execute
  on function "better_supabase".notification_counts(uuid, text[], integer)
  from public, anon;

grant execute
  on function "better_supabase".notification_counts(uuid, text[], integer)
  to authenticated, service_role;

revoke execute
  on function "better_supabase".mark_notifications_unread(uuid[], uuid)
  from public, anon;

grant execute
  on function "better_supabase".mark_notifications_unread(uuid[], uuid)
  to authenticated, service_role;

revoke execute on function "better_supabase".mark_notifications_read(uuid[], uuid) from public, anon;

grant execute
  on function "better_supabase".mark_notifications_read(uuid[], uuid)
  to authenticated, service_role;

revoke execute on function "better_supabase".dismiss_notifications(uuid[]) from public, anon;

grant execute
  on function "better_supabase".dismiss_notifications(uuid[])
  to authenticated, service_role;

revoke execute on function "better_supabase".get_notification(uuid) from public, anon;

grant execute on function "better_supabase".get_notification(uuid) to authenticated, service_role;

revoke execute
  on function "better_supabase".resolve_notifications(text, text, text, uuid, jsonb)
  from public, anon;

grant execute
  on function "better_supabase".resolve_notifications(text, text, text, uuid, jsonb)
  to authenticated, service_role;

revoke execute on function "better_supabase".notification_actors(uuid[]) from public, anon;

grant execute
  on function "better_supabase".notification_actors(uuid[])
  to authenticated, service_role;

-- Watches (all), follows (participating) or ignores a subject; a null level
-- removes the choice. The service can set it for another member. With
-- if_absent it only adds a level for a member without one, and then a
-- sender (the send permission in the tenant) may set it for another member,
-- to make the author or an assignee follow without overriding their choice.

create or replace function "better_supabase"."set_notification_subscription" (
  subject_type text,
  subject_id   text,
  level        text,
  tenant       uuid    default null,
  member       uuid    default null,
  if_absent    boolean default false
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_user uuid := coalesce(set_notification_subscription.member, auth.uid());
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is distinct from auth.uid() and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not (
    coalesce(set_notification_subscription.if_absent, false) and set_notification_subscription.level is not null and set_notification_subscription.tenant is not null
    and coalesce(better_supabase.member_can(auth.uid(), set_notification_subscription.tenant, 'notifications.send'), false)
    and coalesce(better_supabase.member_can(v_user, set_notification_subscription.tenant, 'notifications.read'), false)
  ) then
    raise exception 'Only the service, or a sender with if_absent, sets subscriptions for others' using errcode = '42501', hint = 'NOTIFICATION_FORBIDDEN';
  end if;
  if set_notification_subscription.level is not null and set_notification_subscription.level not in ('participating', 'all', 'ignore') then
    raise exception 'level must be participating, all or ignore' using errcode = '22023', hint = 'NOTIFICATION_LEVEL_UNKNOWN';
  end if;
  if set_notification_subscription.tenant is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'))
    and not coalesce(better_supabase.member_can(auth.uid(), set_notification_subscription.tenant, 'notifications.read'), false) then
    raise exception 'Not a member of this organization' using errcode = '42501', hint = 'NOTIFICATION_FORBIDDEN';
  end if;
  if coalesce(set_notification_subscription.if_absent, false) then
    if set_notification_subscription.level is not null and not exists (
      select 1 from "large_app"."notification_subscriptions" s
      where s."user_id" = v_user
        and s."subject_type" = set_notification_subscription.subject_type
        and s."subject_id" = set_notification_subscription.subject_id
        and s."organization_id" is not distinct from set_notification_subscription.tenant
    ) then
      insert into "large_app"."notification_subscriptions" ("organization_id", "user_id", "subject_type", "subject_id", "level")
      values (set_notification_subscription.tenant, v_user, set_notification_subscription.subject_type, set_notification_subscription.subject_id, set_notification_subscription.level);
    end if;
    return;
  end if;
  delete from "large_app"."notification_subscriptions" s
  where s."user_id" = v_user
    and s."subject_type" = set_notification_subscription.subject_type
    and s."subject_id" = set_notification_subscription.subject_id
    and s."organization_id" is not distinct from set_notification_subscription.tenant;
  if set_notification_subscription.level is not null then
    insert into "large_app"."notification_subscriptions" ("organization_id", "user_id", "subject_type", "subject_id", "level")
    values (set_notification_subscription.tenant, v_user, set_notification_subscription.subject_type, set_notification_subscription.subject_id, set_notification_subscription.level);
  end if;
end;
$$;

revoke execute
  on function
    "better_supabase"."set_notification_subscription"(text, text, text, uuid, uuid, boolean)
  from public, anon;

grant execute
  on function
    "better_supabase"."set_notification_subscription"(text, text, text, uuid, uuid, boolean)
  to authenticated, service_role;

-- Turns a type ('*' for all) on or off on a channel, for one organization or
-- everywhere (tenant null); a null enabled removes the choice. The service
-- sets it for another member, such as a one-click unsubscribe (RFC 8058).

create or replace function "better_supabase"."set_notification_preference" (
  type    text,
  channel text,
  enabled boolean,
  tenant  uuid    default null,
  member  uuid    default null
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_user uuid := coalesce(set_notification_preference.member, auth.uid());
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if v_user is null then
    raise exception 'Sign in to change notification preferences' using errcode = '42501', hint = 'NOTIFICATION_FORBIDDEN';
  end if;
  if v_user is distinct from auth.uid() and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) then
    raise exception 'Only the service sets preferences for another member' using errcode = '42501', hint = 'NOTIFICATION_FORBIDDEN';
  end if;
  if set_notification_preference.tenant is not null and not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin'))
    and not coalesce(better_supabase.member_can(auth.uid(), set_notification_preference.tenant, 'notifications.read'), false) then
    raise exception 'Not a member of this organization' using errcode = '42501', hint = 'NOTIFICATION_FORBIDDEN';
  end if;
  delete from "large_app"."notification_preferences" p
  where p."user_id" = v_user
    and p."type" = set_notification_preference.type
    and p."channel" = set_notification_preference.channel
    and p."organization_id" is not distinct from set_notification_preference.tenant;
  if set_notification_preference.enabled is not null then
    insert into "large_app"."notification_preferences" ("user_id", "organization_id", "type", "channel", "enabled")
    values (v_user, set_notification_preference.tenant, set_notification_preference.type, set_notification_preference.channel, set_notification_preference.enabled);
  end if;
end;
$$;

revoke execute
  on function "better_supabase"."set_notification_preference"(text, text, boolean, uuid, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."set_notification_preference"(text, text, boolean, uuid, uuid)
  to authenticated, service_role;

create or replace function "better_supabase"."list_notification_subscriptions" (
  tenant       uuid default null,
  subject_type text default null,
  subject_id   text default null
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'subject_type', s."subject_type",
    'subject_id', s."subject_id",
    'level', s."level",
    'tenant', s."organization_id",
    'created_at', s."created_at"
  ) order by s."created_at" desc, s."id"), '[]')
  from "large_app"."notification_subscriptions" s
  where s."user_id" = auth.uid()
    and (list_notification_subscriptions.tenant is null or s."organization_id" = list_notification_subscriptions.tenant)
    and (list_notification_subscriptions.subject_type is null or s."subject_type" = list_notification_subscriptions.subject_type)
    and (list_notification_subscriptions.subject_id is null or s."subject_id" = list_notification_subscriptions.subject_id)
$$;

revoke execute
  on function "better_supabase"."list_notification_subscriptions"(uuid, text, text)
  from public, anon;

grant execute
  on function "better_supabase"."list_notification_subscriptions"(uuid, text, text)
  to authenticated, service_role;

create or replace function "better_supabase"."list_notification_preferences" (
  tenant uuid default null
)
  returns jsonb
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'type', p."type",
    'channel', p."channel",
    'enabled', p."enabled",
    'cadence', p."cadence",
    'tenant', p."organization_id"
  ) order by p."organization_id" nulls first, p."type", p."channel"), '[]')
  from "large_app"."notification_preferences" p
  where p."user_id" = auth.uid()
    and (list_notification_preferences.tenant is null or p."organization_id" is null or p."organization_id" = list_notification_preferences.tenant)
$$;

revoke execute on function "better_supabase"."list_notification_preferences"(uuid) from public, anon;

grant execute
  on function "better_supabase"."list_notification_preferences"(uuid)
  to authenticated, service_role;

-- Leases up to max_items due deliveries of one channel and returns them
-- with the notification and the recipient's email, for a NotificationChannel.
create or replace function "better_supabase"."claim_notification_deliveries" (
  channel      text,
  max_items    integer  default 50,
  lease        interval default '5 minutes',
  max_attempts integer  default 5
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  claimed jsonb;
begin
  with picked as (
    select d."id" as id from "large_app"."notification_deliveries" d
    where d."channel" = claim_notification_deliveries.channel
      and d."status" = 'pending'
      and (d."attempted_at" is null or d."attempted_at" < now() - claim_notification_deliveries.lease)
    order by d."created_at"
    limit claim_notification_deliveries.max_items
    for update skip locked
  ), leased as (
    update "large_app"."notification_deliveries" d set "attempted_at" = now()
    from picked where d."id" = picked.id
    returning d.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'delivery_id', l."id",
    'channel', l."channel",
    'attempts', 1,
    'user_id', rc."recipient_user_id",
    'email', u.email,
    'locale', null::text,
    'notification', jsonb_build_object('id', rc."id", 'event_id', ev."id", 'type', ev."type", 'data', ev."metadata", 'created_at', rc."created_at", 'read_at', rc."read_at", 'tenant', ev."organization_id", 'actor_id', ev."actor_user_id", 'subject_type', ev."subject_type", 'subject_id', ev."subject_id", 'subject_label', ev."subject_label", 'summary', ev."summary", 'action_path', ev."action_path", 'actions', ev."actions", 'priority', ev."priority", 'resolved_at', rc."resolved_at", 'resolution', rc."resolution"),
    'suppressed', s."reason"
  )), '[]') into claimed
  from leased l
  join "large_app"."notification_recipients" rc on rc."id" = l."recipient_id"
  join "large_app"."notification_events" ev on ev."id" = rc."event_id"
  left join auth.users u on u.id = rc."recipient_user_id"
  left join "better_supabase"."notification_suppressions" s on s."channel" = l."channel" and s."address" = lower(u.email);
  return claimed;
end;
$$;

-- Records the outcome: sent, failed, skipped, or pending to retry. A retry
-- waits a random time up to 30 seconds, doubling per attempt to an hour,
-- and after max_attempts the delivery is failed instead. template_key
-- names the template the channel composed, for list_subject_deliveries.
create or replace function "better_supabase"."complete_notification_delivery" (
  delivery            uuid,
  status              text,
  provider            text    default null,
  provider_message_id text    default null,
  error               text    default null,
  max_attempts        integer default 5,
  template_key        text    default null
)
  returns text
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_status text := complete_notification_delivery.status;
begin
  if v_status is null or v_status not in ('sent', 'failed', 'skipped', 'pending') then
    raise exception 'status must be sent, failed, skipped or pending' using errcode = '22023', hint = 'NOTIFICATION_STATUS_UNKNOWN';
  end if;
  update "large_app"."notification_deliveries" d
  set "status" = v_status,
    "provider" = coalesce(complete_notification_delivery.provider, d."provider"),
    "provider_message_id" = coalesce(complete_notification_delivery.provider_message_id, d."provider_message_id"),
    "error" = complete_notification_delivery.error,
    "template_key" = coalesce(complete_notification_delivery.template_key, d."template_key"),
    "delivered_at" = case when v_status = 'sent' then now() else d."delivered_at" end,
    "attempted_at" = case when v_status = 'pending' then null else d."attempted_at" end
  where d."id" = complete_notification_delivery.delivery;
  return v_status;
end;
$$;

revoke execute
  on function "better_supabase"."claim_notification_deliveries"(text, integer, interval, integer)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."claim_notification_deliveries"(text, integer, interval, integer)
  to service_role;

revoke execute
  on function
    "better_supabase"."complete_notification_delivery"(uuid, text, text, text, text, integer, text)
  from public, anon, authenticated;

grant execute
  on function
    "better_supabase"."complete_notification_delivery"(uuid, text, text, text, text, integer, text)
  to service_role;

-- How a member wants a type on a channel: immediate, daily, weekly or off,
-- chosen the way notification_enabled chooses, immediate when nothing is set.
create or replace function "better_supabase"."notification_cadence" (
  member  uuid,
  tenant  uuid,
  type    text,
  channel text
)
  returns text
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce((
    select p."cadence" from "large_app"."notification_preferences" p
    where p."user_id" = notification_cadence.member
      and p."channel" = notification_cadence.channel
      and (p."type" = notification_cadence.type or p."type" = '*')
      and (p."organization_id" is null or p."organization_id" = notification_cadence.tenant)
    order by p."organization_id" is null, p."type" = '*'
    limit 1
  ), 'immediate')
$$;

revoke execute
  on function "better_supabase"."notification_cadence"(uuid, uuid, text, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."notification_cadence"(uuid, uuid, text, text)
  to service_role;

-- Sets how often a type on a channel reaches the caller: immediate, daily,
-- weekly or off, for one organization or everywhere (tenant null).
create or replace function "better_supabase"."set_notification_cadence" (
  type    text,
  channel text,
  cadence text,
  tenant  uuid default null
)
  returns void
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if auth.uid() is null then
    raise exception 'Sign in to change notification preferences' using errcode = '42501', hint = 'NOTIFICATION_FORBIDDEN';
  end if;
  if set_notification_cadence.cadence is null or set_notification_cadence.cadence not in ('immediate', 'daily', 'weekly', 'off') then
    raise exception 'cadence must be immediate, daily, weekly or off' using errcode = '22023', hint = 'NOTIFICATION_CADENCE_UNKNOWN';
  end if;
  update "large_app"."notification_preferences" x set "cadence" = set_notification_cadence.cadence
  where x."user_id" = auth.uid() and x."type" = set_notification_cadence.type
    and x."channel" = set_notification_cadence.channel
    and x."organization_id" is not distinct from set_notification_cadence.tenant;
  if not found then
    insert into "large_app"."notification_preferences" ("user_id", "organization_id", "type", "channel", "cadence")
    values (auth.uid(), set_notification_cadence.tenant, set_notification_cadence.type, set_notification_cadence.channel, set_notification_cadence.cadence);
  end if;
end;
$$;

revoke execute
  on function "better_supabase"."set_notification_cadence"(text, text, text, uuid)
  from public, anon;

grant execute
  on function "better_supabase"."set_notification_cadence"(text, text, text, uuid)
  to authenticated, service_role;

-- Folds each member's held deliveries into one pending digest per channel once
-- the oldest of them is a day (daily) or a week (weekly) old. Returns how many
-- digests and deliveries it folded. The 'digest_run' housekeeping job.
create or replace function "better_supabase"."run_notification_digests" (
  max_digests integer default 100
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_group record;
  v_ids uuid[];
  v_digests integer := 0;
  v_items integer := 0;
  v_count integer;
begin
  for v_group in
    select rc."recipient_user_id" as member, ev."organization_id" as tenant, d."channel" as channel,
      min(case "better_supabase"."notification_cadence"(rc."recipient_user_id", ev."organization_id", ev."type", d."channel") when 'weekly' then 'weekly' else 'daily' end) as cadence
    from "large_app"."notification_deliveries" d
    join "large_app"."notification_recipients" rc on rc."id" = d."recipient_id"
    join "large_app"."notification_events" ev on ev."id" = rc."event_id"
    where d."status" = 'held'
      and d."created_at" <= now() - case "better_supabase"."notification_cadence"(rc."recipient_user_id", ev."organization_id", ev."type", d."channel") when 'weekly' then interval '7 days' else interval '1 day' end
    group by 1, 2, 3
    limit greatest(1, coalesce(run_notification_digests.max_digests, 100))
  loop
    select coalesce(array_agg(d."id"), '{}') into v_ids
    from (
      select d."id" from "large_app"."notification_deliveries" d
      join "large_app"."notification_recipients" rc on rc."id" = d."recipient_id"
      join "large_app"."notification_events" ev on ev."id" = rc."event_id"
      where d."status" = 'held' and d."channel" = v_group.channel
        and rc."recipient_user_id" = v_group.member and ev."organization_id" is not distinct from v_group.tenant
      for update of d skip locked
    ) d;
    if cardinality(v_ids) = 0 then
      continue;
    end if;
    insert into "better_supabase"."notification_digests" ("user_id", "tenant_id", "channel", "cadence", "items", "item_count")
    select v_group.member, v_group.tenant, v_group.channel, v_group.cadence,
      coalesce(jsonb_agg(jsonb_build_object('id', rc."id", 'event_id', ev."id", 'type', ev."type", 'data', ev."metadata", 'created_at', rc."created_at", 'read_at', rc."read_at", 'tenant', ev."organization_id", 'actor_id', ev."actor_user_id", 'subject_type', ev."subject_type", 'subject_id', ev."subject_id", 'subject_label', ev."subject_label", 'summary', ev."summary", 'action_path', ev."action_path", 'actions', ev."actions", 'priority', ev."priority", 'resolved_at', rc."resolved_at", 'resolution', rc."resolution") order by rc."created_at", rc."id"), '[]'), count(*)
    from "large_app"."notification_deliveries" d
    join "large_app"."notification_recipients" rc on rc."id" = d."recipient_id"
    join "large_app"."notification_events" ev on ev."id" = rc."event_id"
    where d."id" = any(v_ids);
    update "large_app"."notification_deliveries" d set "status" = 'digested' where d."id" = any(v_ids);
    get diagnostics v_count = row_count;
    v_digests := v_digests + 1;
    v_items := v_items + v_count;
  end loop;
  return jsonb_build_object('digests', v_digests, 'items', v_items);
end;
$$;

revoke execute
  on function "better_supabase"."run_notification_digests"(integer)
  from public, anon, authenticated;

grant execute on function "better_supabase"."run_notification_digests"(integer) to service_role;

-- Leases up to max_items pending digests with the recipient's email, for a
-- sender that mails each one.
create or replace function "better_supabase"."claim_notification_digests" (
  max_items    integer  default 50,
  lease        interval default '5 minutes',
  max_attempts integer  default 5
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  claimed jsonb;
begin
  update "better_supabase"."notification_digests" x set "status" = 'failed', "error" = 'The lease ran out on the last attempt'
  where x."status" = 'pending' and x."attempts" >= greatest(1, coalesce(claim_notification_digests.max_attempts, 5))
    and x."attempted_at" < now() - claim_notification_digests.lease;
  with picked as (
    select x."id" as id from "better_supabase"."notification_digests" x
    where x."status" = 'pending'
      and (x."attempted_at" is null or x."attempted_at" < now() - claim_notification_digests.lease)
    order by x."created_at"
    limit claim_notification_digests.max_items
    for update skip locked
  ), leased as (
    update "better_supabase"."notification_digests" x set "attempted_at" = now(), "attempts" = x."attempts" + 1
    from picked where x."id" = picked.id
    returning x.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'digest_id', l."id",
    'user_id', l."user_id",
    'email', u.email,
    'channel', l."channel",
    'cadence', l."cadence",
    'tenant', l."tenant_id",
    'item_count', l."item_count",
    'items', l."items"
  )), '[]') into claimed
  from leased l left join auth.users u on u.id = l."user_id";
  return claimed;
end;
$$;

-- Records how sending a digest went: sent, failed, skipped, or pending to retry.
create or replace function "better_supabase"."complete_notification_digest" (
  digest              uuid,
  status              text,
  provider_message_id text    default null,
  error               text    default null,
  max_attempts        integer default 5
)
  returns text
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_outcome text := complete_notification_digest.status;
begin
  if v_outcome is null or v_outcome not in ('sent', 'failed', 'skipped', 'pending') then
    raise exception 'status must be sent, failed, skipped or pending' using errcode = '22023', hint = 'NOTIFICATION_STATUS_UNKNOWN';
  end if;
  if v_outcome = 'pending' and exists (
    select 1 from "better_supabase"."notification_digests" x
    where x."id" = complete_notification_digest.digest
      and x."attempts" >= greatest(1, coalesce(complete_notification_digest.max_attempts, 5))
  ) then
    v_outcome := 'failed';
  end if;
  update "better_supabase"."notification_digests" x set "status" = v_outcome,
    "provider_message_id" = coalesce(complete_notification_digest.provider_message_id, x."provider_message_id"),
    "error" = complete_notification_digest.error,
    "sent_at" = case when v_outcome = 'sent' then now() else x."sent_at" end,
    "attempted_at" = case when v_outcome = 'pending' then null else x."attempted_at" end
  where x."id" = complete_notification_digest.digest;
  return v_outcome;
end;
$$;

revoke execute
  on function "better_supabase"."claim_notification_digests"(integer, interval, integer)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."claim_notification_digests"(integer, interval, integer)
  to service_role;

revoke execute
  on function "better_supabase"."complete_notification_digest"(uuid, text, text, text, integer)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."complete_notification_digest"(uuid, text, text, text, integer)
  to service_role;

-- Stops a channel from sending to an address after a bounce, a complaint
-- or by hand. The first suppression wins; returns whether it is new.
create or replace function "better_supabase"."suppress_notification_address" (
  address           text,
  reason            text,
  channel           text  default 'email',
  provider          text  default null,
  provider_event_id text  default null,
  detail            jsonb default '{}'
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_address text := lower(btrim(suppress_notification_address.address));
begin
  if v_address is null or v_address = '' then
    raise exception 'address is required' using errcode = '22023', hint = 'NOTIFICATION_SUPPRESSION_ADDRESS';
  end if;
  if suppress_notification_address.reason is null or suppress_notification_address.reason not in ('bounce', 'complaint', 'manual') then
    raise exception 'reason must be bounce, complaint or manual' using errcode = '22023', hint = 'NOTIFICATION_SUPPRESSION_REASON';
  end if;
  insert into "better_supabase"."notification_suppressions" ("channel", "address", "user_id", "reason", "provider", "provider_event_id", "detail")
  values (
    coalesce(suppress_notification_address.channel, 'email'),
    v_address,
    (select u.id from auth.users u where lower(u.email) = v_address order by u.created_at limit 1),
    suppress_notification_address.reason,
    suppress_notification_address.provider,
    suppress_notification_address.provider_event_id,
    coalesce(suppress_notification_address.detail, '{}')
  )
  on conflict ("channel", "address") do nothing;
  return found;
end;
$$;

revoke execute
  on function "better_supabase"."suppress_notification_address"(text, text, text, text, text, jsonb)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."suppress_notification_address"(text, text, text, text, text, jsonb)
  to service_role;

create or replace function "better_supabase"."unsuppress_notification_address" (
  address text,
  channel text default 'email'
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  delete from "better_supabase"."notification_suppressions" s
  where s."channel" = coalesce(unsuppress_notification_address.channel, 'email')
    and s."address" = lower(btrim(unsuppress_notification_address.address));
  return found;
end;
$$;

revoke execute
  on function "better_supabase"."unsuppress_notification_address"(text, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."unsuppress_notification_address"(text, text)
  to service_role;

-- The caller's suppressions, newest first; the service sees every row.
create or replace function "better_supabase"."list_notification_suppressions" (
  max_items integer default 50
)
  returns jsonb
  language sql
  stable
  set search_path = ''
  as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'channel', s."channel",
    'address', s."address",
    'user_id', s."user_id",
    'reason', s."reason",
    'provider', s."provider",
    'created_at', s."created_at"
  ) order by s."created_at" desc), '[]')
  from (
    select * from "better_supabase"."notification_suppressions" s
    where s."user_id" = (select auth.uid()) or coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')
    order by s."created_at" desc
    limit least(greatest(coalesce(max_items, 50), 1), 200)
  ) s
$$;

revoke execute
  on function "better_supabase"."list_notification_suppressions"(integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_notification_suppressions"(integer)
  to authenticated, service_role;

-- Records what a provider reported about a sent message (a webhook): finds
-- the delivery by the provider's message id, stores the event once per
-- provider event id, moves provider_status forward, suppresses the
-- recipient's address on a bounce or a complaint (unless suppress is
-- false), and writes notification.<kind>. Null when no delivery matches.
create or replace function "better_supabase"."record_delivery_event" (
  provider            text,
  provider_message_id text,
  kind                text,
  provider_event_id   text        default null,
  occurred_at         timestamptz default null,
  detail              jsonb       default '{}',
  suppress            boolean     default null
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_kind text := record_delivery_event.kind;
  v_at timestamptz := coalesce(record_delivery_event.occurred_at, now());
  v_delivery uuid;
  v_channel text;
  v_user uuid;
  v_event uuid;
  v_type text;
  v_tenant uuid;
  v_subject_type text;
  v_subject_id text;
  v_row uuid;
  v_email text;
begin
  if v_kind is null or not (v_kind = any(array['delayed', 'delivered', 'opened', 'clicked', 'bounced', 'complained']::text[])) then
    raise exception 'kind must be delayed, delivered, opened, clicked, bounced, complained' using errcode = '22023', hint = 'NOTIFICATION_DELIVERY_EVENT_KIND';
  end if;
  if record_delivery_event.provider_message_id is null or btrim(record_delivery_event.provider_message_id) = '' then
    raise exception 'provider_message_id is required' using errcode = '22023', hint = 'NOTIFICATION_DELIVERY_MESSAGE_ID';
  end if;
  select d."id", d."channel", rc."recipient_user_id", ev."id", ev."type", d."organization_id",
    coalesce(ev."subject_type", 'notification'),
    coalesce(ev."subject_id", ev."id"::text)
  into v_delivery, v_channel, v_user, v_event, v_type, v_tenant, v_subject_type, v_subject_id
  from "large_app"."notification_deliveries" d
  join "large_app"."notification_recipients" rc on rc."id" = d."recipient_id"
  join "large_app"."notification_events" ev on ev."id" = rc."event_id"
  where d."provider_message_id" = record_delivery_event.provider_message_id
    and (record_delivery_event.provider is null or d."provider" = record_delivery_event.provider)
  order by d."created_at" desc
  limit 1;
  if v_delivery is null then
    return null;
  end if;
  insert into "better_supabase"."notification_delivery_events" ("delivery_id", "tenant_id", "kind", "provider", "provider_event_id", "occurred_at", "detail")
  values (v_delivery, v_tenant, v_kind, record_delivery_event.provider, nullif(record_delivery_event.provider_event_id, ''), v_at, coalesce(record_delivery_event.detail, '{}'))
  on conflict ("provider_event_id") do nothing
  returning "id" into v_row;
  if v_row is not null then
    update "large_app"."notification_deliveries" d
    set "provider_status" = v_kind, "provider_status_at" = v_at
    where d."id" = v_delivery
      and coalesce(array_position(array['delayed', 'delivered', 'opened', 'clicked', 'bounced', 'complained']::text[], d."provider_status"), 0) <= array_position(array['delayed', 'delivered', 'opened', 'clicked', 'bounced', 'complained']::text[], v_kind);
    if v_kind in ('bounced', 'complained') and coalesce(record_delivery_event.suppress, true) then
      select u.email into v_email from auth.users u where u.id = v_user;
      if v_email is not null and btrim(v_email) <> '' then
        perform "better_supabase"."suppress_notification_address"(
          v_email,
          case when v_kind = 'bounced' then 'bounce' else 'complaint' end,
          v_channel,
          record_delivery_event.provider,
          record_delivery_event.provider_event_id,
          coalesce(record_delivery_event.detail, '{}')
        );
      end if;
    end if;
    if v_kind = 'delayed' then
      perform "better_supabase".emit_event('notification.delayed', jsonb_build_object('notificationId', v_event, 'organizationId', v_tenant::text, 'type', v_type, 'channel', v_channel, 'deliveryId', v_delivery, 'provider', record_delivery_event.provider, 'providerEventId', record_delivery_event.provider_event_id, 'subjectType', v_subject_type, 'subjectId', v_subject_id), 'notifications/' || v_event::text, (v_tenant)::text, 'notification.delayed:' || v_row::text, 'domain');
    elsif v_kind = 'delivered' then
      perform "better_supabase".emit_event('notification.delivered', jsonb_build_object('notificationId', v_event, 'organizationId', v_tenant::text, 'type', v_type, 'channel', v_channel, 'deliveryId', v_delivery, 'provider', record_delivery_event.provider, 'providerEventId', record_delivery_event.provider_event_id, 'subjectType', v_subject_type, 'subjectId', v_subject_id), 'notifications/' || v_event::text, (v_tenant)::text, 'notification.delivered:' || v_row::text, 'domain');
    elsif v_kind = 'opened' then
      perform "better_supabase".emit_event('notification.opened', jsonb_build_object('notificationId', v_event, 'organizationId', v_tenant::text, 'type', v_type, 'channel', v_channel, 'deliveryId', v_delivery, 'provider', record_delivery_event.provider, 'providerEventId', record_delivery_event.provider_event_id, 'subjectType', v_subject_type, 'subjectId', v_subject_id), 'notifications/' || v_event::text, (v_tenant)::text, 'notification.opened:' || v_row::text, 'domain');
    elsif v_kind = 'clicked' then
      perform "better_supabase".emit_event('notification.clicked', jsonb_build_object('notificationId', v_event, 'organizationId', v_tenant::text, 'type', v_type, 'channel', v_channel, 'deliveryId', v_delivery, 'provider', record_delivery_event.provider, 'providerEventId', record_delivery_event.provider_event_id, 'subjectType', v_subject_type, 'subjectId', v_subject_id), 'notifications/' || v_event::text, (v_tenant)::text, 'notification.clicked:' || v_row::text, 'domain');
    elsif v_kind = 'bounced' then
      perform "better_supabase".emit_event('notification.bounced', jsonb_build_object('notificationId', v_event, 'organizationId', v_tenant::text, 'type', v_type, 'channel', v_channel, 'deliveryId', v_delivery, 'provider', record_delivery_event.provider, 'providerEventId', record_delivery_event.provider_event_id, 'subjectType', v_subject_type, 'subjectId', v_subject_id), 'notifications/' || v_event::text, (v_tenant)::text, 'notification.bounced:' || v_row::text, 'domain');
    elsif v_kind = 'complained' then
      perform "better_supabase".emit_event('notification.complained', jsonb_build_object('notificationId', v_event, 'organizationId', v_tenant::text, 'type', v_type, 'channel', v_channel, 'deliveryId', v_delivery, 'provider', record_delivery_event.provider, 'providerEventId', record_delivery_event.provider_event_id, 'subjectType', v_subject_type, 'subjectId', v_subject_id), 'notifications/' || v_event::text, (v_tenant)::text, 'notification.complained:' || v_row::text, 'domain');
    end if;
  end if;
  return jsonb_build_object(
    'delivery_id', v_delivery,
    'notification_id', v_event,
    'tenant', v_tenant,
    'type', v_type,
    'channel', v_channel,
    'user_id', v_user,
    'subject_type', v_subject_type,
    'subject_id', v_subject_id,
    'kind', v_kind,
    'provider_status', (select d."provider_status" from "large_app"."notification_deliveries" d where d."id" = v_delivery),
    'recorded', v_row is not null
  );
end;
$$;

revoke execute
  on function
    "better_supabase"."record_delivery_event"(text, text, text, text, timestamptz, jsonb, boolean)
  from public, anon, authenticated;

grant execute
  on function
    "better_supabase"."record_delivery_event"(text, text, text, text, timestamptz, jsonb, boolean)
  to service_role;

-- The deliveries of the notifications about one record, newest first, each
-- with its provider events: for a record's "emails sent" panel. The service
-- reads every tenant's; a member needs the send permission in tenant.
create or replace function "better_supabase"."list_subject_deliveries" (
  subject_type text,
  subject_id   text,
  tenant       uuid    default null,
  max_items    integer default 50
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
begin
  if not ((coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) or (list_subject_deliveries.tenant is not null and coalesce(better_supabase.member_can(auth.uid(), list_subject_deliveries.tenant, 'notifications.send'), false))) then
    raise exception 'Not allowed to read this record''s deliveries' using errcode = '42501', hint = 'NOTIFICATION_FORBIDDEN';
  end if;
  return (
    select coalesce(jsonb_agg(x.item order by x.created_at desc, x.id desc), '[]')
    from (
      select jsonb_build_object('id', d."id", 'notification_id', ev."id", 'type', ev."type", 'channel', d."channel", 'user_id', rc."recipient_user_id", 'status', d."status", 'provider_message_id', d."provider_message_id", 'created_at', d."created_at", 'provider', d."provider", 'provider_status', d."provider_status", 'provider_status_at', d."provider_status_at", 'template_key', d."template_key", 'error', d."error", 'delivered_at', d."delivered_at", 'events', (
        select coalesce(jsonb_agg(jsonb_build_object('kind', de."kind", 'occurred_at', de."occurred_at", 'detail', de."detail") order by de."occurred_at", de."created_at"), '[]')
        from "better_supabase"."notification_delivery_events" de where de."delivery_id" = d."id"
      )) as item,
        d."created_at" as created_at, d."id" as id
      from "large_app"."notification_deliveries" d
      join "large_app"."notification_recipients" rc on rc."id" = d."recipient_id"
      join "large_app"."notification_events" ev on ev."id" = rc."event_id"
      where ev."subject_type" = list_subject_deliveries.subject_type
        and ev."subject_id" = list_subject_deliveries.subject_id
        and (list_subject_deliveries.tenant is null or ev."organization_id" = list_subject_deliveries.tenant)
      order by d."created_at" desc, d."id" desc
      limit least(greatest(coalesce(list_subject_deliveries.max_items, 50), 1), 200)
    ) x
  );
end;
$$;

revoke execute
  on function "better_supabase"."list_subject_deliveries"(text, text, uuid, integer)
  from public, anon;

grant execute
  on function "better_supabase"."list_subject_deliveries"(text, text, uuid, integer)
  to authenticated, service_role;

-- Deletes up to batch notifications past their retention, with their recipients
-- and deliveries, and returns how many. Run it until it returns less than batch.
create or replace function "better_supabase"."purge_notifications" (
  older_than interval default '90 days',
  batch      integer  default 10000
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare v_purged integer;
begin
  delete from "large_app"."notification_events"
  where "id" in (
    select ev."id" from "large_app"."notification_events" ev
    where (ev."created_at" < now() - least(coalesce(older_than, '90 days'), "better_supabase"."retention_floor"('notifications'))
      and ev."created_at" < now() - coalesce("better_supabase"."retention_for_memo"('notifications', (ev."organization_id")::text), coalesce(older_than, '90 days'))
      and not "better_supabase"."is_held_memo"('notifications', (ev."organization_id")::text))
    order by ev."created_at"
    limit coalesce(batch, 10000)
  );
  get diagnostics v_purged = row_count;
  return v_purged;
end;
$$;

revoke execute
  on function "better_supabase"."purge_notifications"(interval, integer)
  from public, anon, authenticated;

grant execute on function "better_supabase"."purge_notifications"(interval, integer) to service_role;

-- Tells the recipient's private topic that a notification arrived or changed.
-- The payload carries ids only; the client reads the row through RLS.
create or replace function "better_supabase"."broadcast_notification"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  perform realtime.send(
    jsonb_build_object('id', new."id", 'event_id', new."event_id", 'operation', lower(tg_op), 'tenant', new."organization_id"),
    case when tg_op = 'INSERT' then 'notification_created' else 'notification_updated' end,
    'organization:' || new."organization_id"::text || ':notifications:' || new."recipient_user_id"::text,
    true
  );
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."broadcast_notification"()
  from public, anon, authenticated;

create trigger "bsb_notification_broadcast"
  after insert on "large_app"."notification_recipients"
  for each row
  execute function "better_supabase"."broadcast_notification"();

create trigger "bsb_notification_broadcast_update"
  after update of "read_at", "dismissed_at", "resolved_at" on "large_app"."notification_recipients"
  for each row
  when
    (old."read_at" is distinct from new."read_at" or old."dismissed_at" is distinct from
    new."dismissed_at" or old."resolved_at" is distinct from new."resolved_at")
  execute function "better_supabase"."broadcast_notification"();

create policy bsb_notifications_receive on realtime.messages
  for select
  to authenticated
  using
    (realtime.messages.extension = 'broadcast' and (select realtime.topic()) ~ ('^' ||
    'organization:' || '[^:]+' || ':notifications:' || (select auth.uid())::text || '$'));

-- on with cascade: deleting a subject row deletes its notifications rows.
create or replace function "better_supabase"."notifications_subject_deleted_file_node"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_type text := 'file_node';
  v_id text := old."id"::text;
  v_tenant text := old."organization_id"::text;
begin
  if v_tenant is null then
    delete from "large_app"."notification_events" x where x."subject_type" = v_type and x."subject_id" = v_id;
    delete from "large_app"."notification_subscriptions" x where x."subject_type" = v_type and x."subject_id" = v_id;
  else
    delete from "large_app"."notification_events" x where x."organization_id" = v_tenant::uuid and x."subject_type" = v_type and x."subject_id" = v_id;
    delete from "large_app"."notification_subscriptions" x where x."organization_id" = v_tenant::uuid and x."subject_type" = v_type and x."subject_id" = v_id;
  end if;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."notifications_subject_deleted_file_node"()
  from public, anon, authenticated;

create trigger "bsb_notifications_file_node_cascade"
  after delete on "large_app"."file_node"
  for each row
  execute function "better_supabase"."notifications_subject_deleted_file_node"();

create or replace function "better_supabase"."notifications_subject_deleted_task"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_type text := 'task';
  v_id text := old."id"::text;
  v_tenant text := old."organization_id"::text;
begin
  if v_tenant is null then
    delete from "large_app"."notification_events" x where x."subject_type" = v_type and x."subject_id" = v_id;
    delete from "large_app"."notification_subscriptions" x where x."subject_type" = v_type and x."subject_id" = v_id;
  else
    delete from "large_app"."notification_events" x where x."organization_id" = v_tenant::uuid and x."subject_type" = v_type and x."subject_id" = v_id;
    delete from "large_app"."notification_subscriptions" x where x."organization_id" = v_tenant::uuid and x."subject_type" = v_type and x."subject_id" = v_id;
  end if;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."notifications_subject_deleted_task"()
  from public, anon, authenticated;

create trigger "bsb_notifications_task_cascade"
  after delete on "large_app"."tasks"
  for each row
  execute function "better_supabase"."notifications_subject_deleted_task"();

create or replace function "better_supabase"."notifications_subject_deleted_project"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_type text := 'project';
  v_id text := old."id"::text;
  v_tenant text := old."organization_id"::text;
begin
  if v_tenant is null then
    delete from "large_app"."notification_events" x where x."subject_type" = v_type and x."subject_id" = v_id;
    delete from "large_app"."notification_subscriptions" x where x."subject_type" = v_type and x."subject_id" = v_id;
  else
    delete from "large_app"."notification_events" x where x."organization_id" = v_tenant::uuid and x."subject_type" = v_type and x."subject_id" = v_id;
    delete from "large_app"."notification_subscriptions" x where x."organization_id" = v_tenant::uuid and x."subject_type" = v_type and x."subject_id" = v_id;
  end if;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."notifications_subject_deleted_project"()
  from public, anon, authenticated;

create trigger "bsb_notifications_project_cascade"
  after delete on "large_app"."projects"
  for each row
  execute function "better_supabase"."notifications_subject_deleted_project"();

create or replace function "better_supabase"."notifications_subject_deleted_customer"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_type text := 'customer';
  v_id text := old."id"::text;
  v_tenant text := old."organization_id"::text;
begin
  if v_tenant is null then
    delete from "large_app"."notification_events" x where x."subject_type" = v_type and x."subject_id" = v_id;
    delete from "large_app"."notification_subscriptions" x where x."subject_type" = v_type and x."subject_id" = v_id;
  else
    delete from "large_app"."notification_events" x where x."organization_id" = v_tenant::uuid and x."subject_type" = v_type and x."subject_id" = v_id;
    delete from "large_app"."notification_subscriptions" x where x."organization_id" = v_tenant::uuid and x."subject_type" = v_type and x."subject_id" = v_id;
  end if;
  return null;
end;
$$;

revoke execute
  on function "better_supabase"."notifications_subject_deleted_customer"()
  from public, anon, authenticated;

create trigger "bsb_notifications_customer_cascade"
  after delete on "large_app"."customers"
  for each row
  execute function "better_supabase"."notifications_subject_deleted_customer"();

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "large_app"."notification_events"
  as restrictive
  for select
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (
    select 1 from "large_app"."notification_recipients" r
    where r."event_id" = "large_app"."notification_events"."id"
      and r."recipient_user_id" = (select auth.uid())
  ))
  );

create policy bsb_tenant_scope_insert on "large_app"."notification_events"
  as restrictive
  for insert
  to public
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "large_app"."notification_events"
  as restrictive
  for update
  to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "large_app"."notification_events"
  as restrictive
  for delete
  to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "large_app"."notification_recipients"
  as restrictive
  for select
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("recipient_user_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "large_app"."notification_recipients"
  as restrictive
  for insert
  to public
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "large_app"."notification_recipients"
  as restrictive
  for update
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("recipient_user_id" = (select auth.uid()))
  )
  with check (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("recipient_user_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_delete on "large_app"."notification_recipients"
  as restrictive
  for delete
  to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "large_app"."notification_deliveries"
  as restrictive
  for select
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (
    select 1 from "large_app"."notification_recipients" r
    where r."id" = "large_app"."notification_deliveries"."recipient_id"
      and r."recipient_user_id" = (select auth.uid())
  ))
  );

create policy bsb_tenant_scope_insert on "large_app"."notification_deliveries"
  as restrictive
  for insert
  to public
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "large_app"."notification_deliveries"
  as restrictive
  for update
  to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "large_app"."notification_deliveries"
  as restrictive
  for delete
  to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "better_supabase"."notification_delivery_events"
  as restrictive
  for select
  to public
  using (
    "tenant_id" = any(array(select better_supabase.member_organization_ids()))
    or (exists (
    select 1 from "large_app"."notification_deliveries" d
    join "large_app"."notification_recipients" r on r."id" = d."recipient_id"
    where d."id" = "better_supabase"."notification_delivery_events"."delivery_id"
      and r."recipient_user_id" = (select auth.uid())
  ))
  );

create policy bsb_tenant_scope_insert on "better_supabase"."notification_delivery_events"
  as restrictive
  for insert
  to public
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "better_supabase"."notification_delivery_events"
  as restrictive
  for update
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "better_supabase"."notification_delivery_events"
  as restrictive
  for delete
  to public
  using ("tenant_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_select on "large_app"."notification_subscriptions"
  as restrictive
  for select
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "large_app"."notification_subscriptions"
  as restrictive
  for insert
  to public
  with check (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or
      ("user_id" = (select auth.uid()) and ("organization_id" is null or "organization_id" =
      any(array(select better_supabase.tenant_ids_with('notifications.read')))))
  );

create policy bsb_tenant_scope_update on "large_app"."notification_subscriptions"
  as restrictive
  for update
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  )
  with check (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or
      ("user_id" = (select auth.uid()) and ("organization_id" is null or "organization_id" =
      any(array(select better_supabase.tenant_ids_with('notifications.read')))))
  );

create policy bsb_tenant_scope_delete on "large_app"."notification_subscriptions"
  as restrictive
  for delete
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_select on "large_app"."notification_preferences"
  as restrictive
  for select
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );

create policy bsb_tenant_scope_insert on "large_app"."notification_preferences"
  as restrictive
  for insert
  to public
  with check (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or
      ("user_id" = (select auth.uid()) and ("organization_id" is null or "organization_id" =
      any(array(select better_supabase.tenant_ids_with('notifications.read')))))
  );

create policy bsb_tenant_scope_update on "large_app"."notification_preferences"
  as restrictive
  for update
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  )
  with check (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or
      ("user_id" = (select auth.uid()) and ("organization_id" is null or "organization_id" =
      any(array(select better_supabase.tenant_ids_with('notifications.read')))))
  );

create policy bsb_tenant_scope_delete on "large_app"."notification_preferences"
  as restrictive
  for delete
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("user_id" = (select auth.uid()))
  );

-- The tenant column every policy above filters on, for tables whose keys
-- don't start with it.
create index if not exists "notification_events_tenant_idx"
  on "large_app"."notification_events" ("organization_id");

create index if not exists "notification_recipients_tenant_idx"
  on "large_app"."notification_recipients" ("organization_id");

create index if not exists "notification_deliveries_tenant_idx"
  on "large_app"."notification_deliveries" ("organization_id");

create index "notification_delivery_events_tenant_idx"
  on "better_supabase"."notification_delivery_events" ("tenant_id");

create index if not exists "notification_preferences_tenant_idx"
  on "large_app"."notification_preferences" ("organization_id");

-- What notifications declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_notifications"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"notifications","level":1,"operations":{"send":"notifications.send","read":"notifications.read"},"tables":[
  {"name":"large_app.notification_events","table":"\"large_app\".\"notification_events\"","tenant":"organization_id","record":{"type":"subject_type","id":"subject_id","tenant":"organization_id"}},
  {"name":"large_app.notification_recipients","table":"\"large_app\".\"notification_recipients\"","user":"recipient_user_id","tenant":"organization_id"},
  {"name":"large_app.notification_deliveries","table":"\"large_app\".\"notification_deliveries\"","tenant":"organization_id"},
  {"name":"better_supabase.notification_delivery_events","table":"\"better_supabase\".\"notification_delivery_events\"","tenant":"tenant_id"},
  {"name":"large_app.notification_subscriptions","table":"\"large_app\".\"notification_subscriptions\"","user":"user_id","tenant":"organization_id","record":{"type":"subject_type","id":"subject_id","tenant":"organization_id"}},
  {"name":"large_app.notification_preferences","table":"\"large_app\".\"notification_preferences\"","user":"user_id","tenant":"organization_id"},
  {"name":"better_supabase.notification_digests","table":"\"better_supabase\".\"notification_digests\"","user":"user_id","tenant":"tenant_id"},
  {"name":"better_supabase.notification_suppressions","table":"\"better_supabase\".\"notification_suppressions\"","user":"user_id"}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_notifications"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_notifications"() to service_role;
