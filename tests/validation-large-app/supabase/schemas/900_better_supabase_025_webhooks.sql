-- better-supabase module: webhooks
-- @bsb-block webhooks@9 managed
-- @bsb-hash sha256:c115b3c2ae08af98ba61edfa8e6d573cca41e90fd299b6324846e1a152e8f6d5
-- Outgoing webhooks: endpoints subscribed to event types, a delivery log unique per endpoint and event with leases and retries, direct dispatch, secrets in Vault with overlap while rotating, auto-disable after an endpoint keeps failing and redelivery.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

-- large_app.webhook_destinations is the app's table: this block adds only the columns it needs.
alter table "large_app"."webhook_destinations"
  add column if not exists "owner_changed_at" timestamptz;

create index if not exists webhook_endpoints_types_idx on "large_app"."webhook_destinations"
  using gin ("event_kinds");

create index if not exists webhook_endpoints_tenant_idx
  on "large_app"."webhook_destinations" ("organization_id");

create index if not exists webhook_endpoints_created_by_idx
  on "large_app"."webhook_destinations" ("created_by");

alter table "large_app"."webhook_destinations"
  add column if not exists "updated_at" timestamptz not null default now();

create trigger bsb_updated_at
  before update on "large_app"."webhook_destinations"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

alter table "large_app"."webhook_destinations"
  enable row level security;

grant all on "large_app"."webhook_destinations" to service_role;

grant select, insert, update, delete on "large_app"."webhook_destinations" to authenticated;

-- large_app.webhook_destinations: the app's policy webhook_destinations_select already allows what bsb_webhook_endpoints_read would, so the block adds none.
-- large_app.webhook_destinations: the app's policy webhook_destinations_insert already allows what bsb_webhook_endpoints_insert would, so the block adds none.
-- large_app.webhook_destinations: the app's policy webhook_destinations_update already allows what bsb_webhook_endpoints_update would, so the block adds none.
-- large_app.webhook_destinations: the app's policy webhook_destinations_delete already allows what bsb_webhook_endpoints_delete would, so the block adds none.

-- large_app.webhook_destination_secrets is the app's table, and it has every column this block needs.
-- large_app.webhook_destination_secrets already has an index on (destination_id), so this block adds none.
alter table "large_app"."webhook_destination_secrets"
  enable row level security;

grant all on "large_app"."webhook_destination_secrets" to service_role;

-- large_app.webhook_deliveries is the app's table: this block adds only the columns it needs.
alter table "large_app"."webhook_deliveries"
  add column if not exists "read_permission" text;

create index if not exists webhook_deliveries_due_idx
  on "large_app"."webhook_deliveries" ("available_at", "leased_until")
  where "status" in ('pending', 'failed', 'processing');

create index if not exists webhook_deliveries_endpoint_idx
  on "large_app"."webhook_deliveries" ("destination_id", "created_at" desc);

create index if not exists webhook_deliveries_open_idx
  on "large_app"."webhook_deliveries" ("destination_id")
  where "status" in ('pending', 'failed');

create index if not exists webhook_deliveries_finished_idx
  on "large_app"."webhook_deliveries" ("created_at")
  where "status" in ('completed', 'canceled', 'dead_lettered');

create index if not exists webhook_deliveries_tenant_created_idx
  on "large_app"."webhook_deliveries" ("organization_id", "created_at" desc, "id" desc);

-- large_app.webhook_deliveries already has a unique key on (destination_id, event_id), so this block adds none.
alter table "large_app"."webhook_deliveries"
  enable row level security;

grant all on "large_app"."webhook_deliveries" to service_role;

grant select
  ("id", "organization_id", "destination_id", "event_id", "workflow_run_id", "event_kind",
  "read_permission",
  "status",
  "attempt",
  "available_at",
  "leased_until",
  "response_status",
  "response_body", "duration_ms", "last_error", "processed_at", "created_at", "updated_at")
  on "large_app"."webhook_deliveries"
  to authenticated;

create policy bsb_webhook_deliveries_read on "large_app"."webhook_deliveries"
  for select
  to authenticated
  using ("organization_id" = any(array(select better_supabase.tenant_ids_with('webhook.view'))));

create or replace function "better_supabase"."own_webhook_endpoint"()
  returns trigger
  language plpgsql
  security definer
  set search_path = ''
  as $$
begin
  if tg_op = 'UPDATE' and old."created_by" is not null and new."created_by" is null then
    new."enabled" := false;
    update "large_app"."webhook_deliveries" v
    set "status" = 'dead_lettered', "leased_until" = null, "last_error" = 'The endpoint changed owner', "processed_at" = now(), "updated_at" = now()
    where v."destination_id" = new."id"
      and v."status" in ('pending', 'failed', 'processing');
    return new;
  end if;
  if (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) or auth.uid() is null then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new."created_by" := auth.uid();
    return new;
  end if;
  if new."url" is distinct from old."url"
    or new."event_kinds" is distinct from old."event_kinds"
    or new."created_by" is distinct from old."created_by"
    or (new."enabled" and not old."enabled") then
    new."created_by" := auth.uid();
    new."owner_changed_at" := clock_timestamp();
    update "large_app"."webhook_deliveries" v
    set "status" = 'dead_lettered', "leased_until" = null, "last_error" = 'The endpoint changed owner', "processed_at" = now(), "updated_at" = now()
    where v."destination_id" = new."id"
      and v."status" in ('pending', 'failed', 'processing');
  end if;
  return new;
end;
$$;

revoke execute
  on function "better_supabase"."own_webhook_endpoint"()
  from public, anon, authenticated;

create trigger "bsb_webhook_endpoint_owner"
  before insert or update on "large_app"."webhook_destinations"
  for each row
  execute function "better_supabase"."own_webhook_endpoint"();

-- Queues the event for every enabled endpoint subscribed to its type:
-- the exact type, '*', or a prefix pattern such as 'invoice.*'. The
-- patterns that can match are built from the type, so && uses the GIN
-- index on the subscriptions. The same event id never queues twice for one
-- endpoint. An endpoint only gets events its owner may read: a user's
-- endpoint needs read_permission (the module's view permission when unset)
-- in the tenant; one without a user owner is a service principal's: the
-- tenant's default principal needs read_permission through its role when
-- the service-accounts module is installed and the tenant has one, else
-- the endpoint needs read_permission among its declared permissions.
create or replace function "better_supabase"."publish_webhook_event" (
  event_type      text,
  payload         jsonb,
  tenant          uuid  default null,
  event_id        text  default null,
  subject         text  default null,
  read_permission text  default null
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  inserted integer;
  segments text[] := string_to_array(publish_webhook_event.event_type, '.');
  patterns text[];
  v_permission text := coalesce(nullif(publish_webhook_event.read_permission, ''), 'webhook.view');
  v_held text[];
begin
  if coalesce(publish_webhook_event.event_type, '') = '' then
    raise exception 'An event type is required' using errcode = '22023', hint = 'WEBHOOK_TYPE_REQUIRED';
  end if;
  patterns := array[publish_webhook_event.event_type, '*'] || array(
    select array_to_string(segments[1:i], '.') || '.*'
    from generate_series(1, cardinality(segments) - 1) i
  );
  v_held := array[v_permission, '*'] || array(
    select array_to_string(p[1:i], '.') || '.*'
    from (select string_to_array(v_permission, '.') as p) parts,
      generate_series(1, cardinality(parts.p) - 1) i
  );
  insert into "large_app"."webhook_deliveries" ("destination_id", "event_kind", "payload", "organization_id", "event_id", "read_permission")
  select d."id", publish_webhook_event.event_type, coalesce(publish_webhook_event.payload, '{}'), d."organization_id", publish_webhook_event.event_id::uuid, v_permission
  from "large_app"."webhook_destinations" d
  where d."enabled"
    and (d."organization_id" = publish_webhook_event.tenant or (d."organization_id" is null and publish_webhook_event.tenant is null))
    and d."event_kinds" && patterns
    and (case when d."created_by" is not null then d."organization_id"::text in (select t.id::text from large_app.authz_organization_ids_with_for(d."created_by", v_permission) as t(id)) else publish_webhook_event.read_permission is null end)
  on conflict ("destination_id", "event_id") where "event_id" is not null do nothing;
  get diagnostics inserted = row_count;
  return inserted;
end;
$$;

revoke execute
  on function "better_supabase"."publish_webhook_event"(text, jsonb, uuid, text, text, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."publish_webhook_event"(text, jsonb, uuid, text, text, text)
  to service_role;

-- publish_webhook_event for a batch of events in one call (the outbox
-- sink): each element takes its argument names as keys, keeps its checks
-- and returns {"count"} or {"error"} in order.
create or replace function "better_supabase"."publish_webhook_events" (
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
  batch_result integer;
  failed_state text;
  failed_message text;
  failed_hint text;
begin
  if pg_catalog.jsonb_typeof(events) is distinct from 'array' then
    raise exception '"publish_webhook_events" takes a jsonb array of events'
      using errcode = '22023', hint = 'WEBHOOK_BATCH_NOT_ARRAY';
  end if;
  if pg_catalog.jsonb_array_length(events) > 1000 then
    raise exception '"publish_webhook_events" got % events, more than 1000', pg_catalog.jsonb_array_length(events)
      using errcode = '22023', hint = 'WEBHOOK_BATCH_TOO_LARGE';
  end if;
  for batch_event in select e from pg_catalog.jsonb_array_elements(events) e loop
    begin
      batch_result := "better_supabase"."publish_webhook_event"(
        event_type => batch_event ->> 'event_type',
        payload => coalesce(nullif(batch_event -> 'payload', 'null'::jsonb), '{}'),
        tenant => (batch_event ->> 'tenant')::uuid,
        event_id => batch_event ->> 'event_id',
        subject => batch_event ->> 'subject',
        read_permission => batch_event ->> 'read_permission'
      );
      results := results || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object('count', batch_result));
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

revoke execute
  on function "better_supabase"."publish_webhook_events"(jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."publish_webhook_events"(jsonb) to service_role;

-- Sends one event to one endpoint, outside its subscriptions, e.g. from a
-- workflow step. With an event id, dispatching it again returns the first delivery.
create or replace function "better_supabase"."dispatch_webhook" (
  endpoint   uuid,
  event_type text,
  payload    jsonb,
  run_id     text  default null,
  event_id   text  default null
)
  returns uuid
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_enabled boolean;
  v_id uuid;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  if coalesce(dispatch_webhook.event_type, '') = '' then
    raise exception 'An event type is required' using errcode = '22023', hint = 'WEBHOOK_TYPE_REQUIRED';
  end if;
  select d."organization_id", d."enabled" into v_tenant, v_enabled
  from "large_app"."webhook_destinations" d where d."id" = dispatch_webhook.endpoint;
  if not found then
    raise exception 'Webhook endpoint not found' using errcode = 'P0002', hint = 'WEBHOOK_ENDPOINT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.view'), false) then
    raise exception 'Webhook endpoint not found' using errcode = 'P0002', hint = 'WEBHOOK_ENDPOINT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.manage'), false) then
    raise exception 'Not allowed to manage this webhook endpoint' using errcode = '42501', hint = 'WEBHOOK_FORBIDDEN';
  end if;
  if not v_enabled then
    raise exception 'Webhook endpoint is disabled' using errcode = '55000', hint = 'WEBHOOK_ENDPOINT_DISABLED';
  end if;
  if dispatch_webhook.event_id is not null then
    select v."id" into v_id from "large_app"."webhook_deliveries" v
    where v."destination_id" = dispatch_webhook.endpoint and v."event_id" = dispatch_webhook.event_id::uuid;
    if v_id is not null then
      return v_id;
    end if;
  end if;
  insert into "large_app"."webhook_deliveries" ("destination_id", "event_kind", "payload", "organization_id", "workflow_run_id", "event_id")
  values (dispatch_webhook.endpoint, dispatch_webhook.event_type, coalesce(dispatch_webhook.payload, '{}'), v_tenant, dispatch_webhook.run_id::uuid, dispatch_webhook.event_id::uuid)
  on conflict ("destination_id", "event_id") where "event_id" is not null do nothing
  returning "id" into v_id;
  if v_id is null then
    -- Another transaction dispatched the same event first.
    select v."id" into v_id from "large_app"."webhook_deliveries" v
    where v."destination_id" = dispatch_webhook.endpoint and v."event_id" = dispatch_webhook.event_id::uuid;
  end if;
  return v_id;
end;
$$;

revoke execute
  on function "better_supabase"."dispatch_webhook"(uuid, text, jsonb, text, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."dispatch_webhook"(uuid, text, jsonb, text, text)
  to authenticated, service_role;

create or replace function "better_supabase"."webhook_deliveries_has_work"()
  returns boolean
  language sql
  stable
  set search_path = ''
  as $$
  select exists (
    select 1 from "large_app"."webhook_deliveries" v
    where v."status" in ('pending', 'failed', 'processing')
      and v."available_at" <= now()
      and (v."leased_until" is null or v."leased_until" <= now())
  )
$$;

revoke execute
  on function "better_supabase"."webhook_deliveries_has_work"()
  from public, anon, authenticated;

grant execute on function "better_supabase"."webhook_deliveries_has_work"() to service_role;

-- Leases due deliveries to one worker and counts the attempt, so a worker
-- that dies mid-send still uses one up. The attempt is the lease token that
-- complete_webhook_delivery checks. Deliveries of disabled endpoints are
-- canceled instead, a lease that ran out is claimed again, and one that ran
-- out on the last attempt is dead-lettered.
create or replace function "better_supabase"."claim_webhook_deliveries" (
  max_items    integer  default 25,
  lease        interval default '2 minutes',
  max_attempts integer  default 8
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  result jsonb;
begin
  update "large_app"."webhook_deliveries" v
  set "status" = 'canceled', "leased_until" = null, "last_error" = 'Endpoint is disabled', "processed_at" = now(), "updated_at" = now()
  from "large_app"."webhook_destinations" d
  where d."id" = v."destination_id"
    and not d."enabled"
    and v."status" in ('pending', 'failed');

  update "large_app"."webhook_deliveries" v
  set "status" = 'dead_lettered', "leased_until" = null, "last_error" = 'The lease ran out on the last attempt', "processed_at" = now(), "updated_at" = now()
  where v."status" = 'processing'
    and v."leased_until" <= now()
    and v."attempt" >= greatest(1, coalesce(claim_webhook_deliveries.max_attempts, 8));

  with due as (
    select v."id" as id
    from "large_app"."webhook_deliveries" v
    where v."status" in ('pending', 'failed', 'processing')
      and v."available_at" <= now()
      and (v."leased_until" is null or v."leased_until" <= now())
    order by v."available_at", v."created_at"
    for update skip locked
    limit greatest(1, least(coalesce(claim_webhook_deliveries.max_items, 25), 100))
  ),
  claimed as (
    update "large_app"."webhook_deliveries" v
    set "status" = 'processing',
      "attempt" = v."attempt" + 1,
      "leased_until" = now() + coalesce(claim_webhook_deliveries.lease, '2 minutes'), "updated_at" = now()
    from due
    where v."id" = due.id
    returning v.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', c."id",
    'endpoint_id', c."destination_id",
    'type', c."event_kind",
    'payload', c."payload",
    'attempt', c."attempt",
    'url', d."url",
    'created_at', c."created_at", 'tenant', c."organization_id", 'event_id', c."event_id", 'run_id', c."workflow_run_id", 'owner', d."created_by"
  ) order by c."available_at"), '[]')
  into result
  from claimed c
  join "large_app"."webhook_destinations" d on d."id" = c."destination_id";
  return result;
end;
$$;

revoke execute
  on function "better_supabase"."claim_webhook_deliveries"(integer, interval, integer)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."claim_webhook_deliveries"(integer, interval, integer)
  to service_role;

-- Records an attempt for the worker that holds the lease: outcome.attempt
-- must be the attempt the claim returned, and a delivery claimed again in
-- the meantime returns 'stale' unchanged. 'retrying' retries at retry_at, an
-- endpoint that keeps failing for disableAfter is disabled, and one whose
-- receiver answered 410 Gone (outcome.gone) is disabled at once.
create or replace function "better_supabase"."complete_webhook_delivery" (
  delivery uuid,
  outcome  jsonb
)
  returns text
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_status text := complete_webhook_delivery.outcome ->> 'status';
  v_attempt integer := (complete_webhook_delivery.outcome ->> 'attempt')::integer;
  v_endpoint uuid;
  v_tenant uuid;
  v_since timestamptz;
  v_result text := 'ok';
begin
  if v_status is null or v_status not in ('succeeded', 'retrying', 'dead', 'canceled') then
    raise exception 'status must be succeeded, retrying, dead or canceled' using errcode = '22023', hint = 'WEBHOOK_STATUS_UNKNOWN';
  end if;
  if v_attempt is null then
    raise exception 'outcome.attempt must be the attempt the claim returned' using errcode = '22023', hint = 'WEBHOOK_ATTEMPT_REQUIRED';
  end if;
  update "large_app"."webhook_deliveries" v
  set "status" = case v_status when 'pending' then 'pending' when 'delivering' then 'processing' when 'succeeded' then 'completed' when 'retrying' then 'failed' when 'dead' then 'dead_lettered' when 'canceled' then 'canceled' end,
    "attempt" = case when v_status = 'canceled' then greatest(v."attempt" - 1, 0) else v."attempt" end,
    "available_at" = case when v_status = 'retrying' then coalesce((complete_webhook_delivery.outcome ->> 'retry_at')::timestamptz, now()) else v."available_at" end,
    "leased_until" = null,
    "response_status" = (complete_webhook_delivery.outcome ->> 'response_status')::integer,
    "response_body" = complete_webhook_delivery.outcome ->> 'response_body',
    "duration_ms" = (complete_webhook_delivery.outcome ->> 'duration_ms')::integer,
    "last_error" = complete_webhook_delivery.outcome ->> 'error',
    "processed_at" = case when v_status = 'retrying' then null else now() end,
    "updated_at" = now()
  where v."id" = complete_webhook_delivery.delivery
    and v."attempt" = v_attempt
    and v."status" = 'processing'
  returning v."destination_id" into v_endpoint;
  if not found then
    if exists (select 1 from "large_app"."webhook_deliveries" v where v."id" = complete_webhook_delivery.delivery) then
      return 'stale';
    end if;
    raise exception 'Webhook delivery not found' using errcode = 'P0002', hint = 'WEBHOOK_DELIVERY_NOT_FOUND';
  end if;
  if coalesce((complete_webhook_delivery.outcome ->> 'gone')::boolean, false) then
    update "large_app"."webhook_destinations" d set "enabled" = false, "updated_at" = now()
    where d."id" = v_endpoint and d."enabled"
    returning now(), d."organization_id" into v_since, v_tenant;
    if found then
      v_result := 'disabled';
      perform "better_supabase".emit_event('webhook_endpoint.disabled', jsonb_build_object('endpointId', v_endpoint, 'organizationId', v_tenant::text, 'failingSince', v_since), 'webhooks/' || v_endpoint::text, (v_tenant::text)::text, 'webhook_endpoint.disabled:' || v_endpoint::text || ':' || v_since::text, 'domain');
  perform better_supabase.audit_event(
    event_type => 'webhook_endpoint.disabled',
    category => 'integration',
    target_type => 'webhook_endpoint',
    record_id => v_endpoint::text,
    tenant => (v_tenant::text)::uuid,
    metadata => jsonb_build_object('endpointId', v_endpoint, 'organizationId', v_tenant::text, 'failingSince', v_since),
    idempotency_key => 'webhook_endpoint.disabled:' || v_endpoint::text || ':' || v_since::text
  );
    end if;
  end if;
  declare
    v_hook regprocedure := to_regprocedure('"public"."after_webhook_delivery"(uuid, text)');
  begin
    if v_hook is not null then
      execute format('select %s($1::uuid, $2::text)', v_hook::oid::regproc)
        using complete_webhook_delivery.delivery, v_status;
    end if;
  end;
  return v_result;
end;
$$;

revoke execute
  on function "better_supabase"."complete_webhook_delivery"(uuid, jsonb)
  from public, anon, authenticated;

grant execute on function "better_supabase"."complete_webhook_delivery"(uuid, jsonb) to service_role;

-- Queues a finished delivery again, e.g. after the receiver fixed a bug.
create or replace function "better_supabase"."redeliver_webhook" (
  delivery uuid
)
  returns uuid
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_endpoint uuid;
  v_status text;
  v_created timestamptz;
  v_tenant uuid;
  v_enabled boolean;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  select v."destination_id", v."status", v."created_at" into v_endpoint, v_status, v_created
  from "large_app"."webhook_deliveries" v where v."id" = redeliver_webhook.delivery;
  if not found then
    raise exception 'Webhook delivery not found' using errcode = 'P0002', hint = 'WEBHOOK_DELIVERY_NOT_FOUND';
  end if;
  select d."organization_id", d."enabled" into v_tenant, v_enabled
  from "large_app"."webhook_destinations" d where d."id" = v_endpoint;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.view'), false) then
    raise exception 'Webhook delivery not found' using errcode = 'P0002', hint = 'WEBHOOK_DELIVERY_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.manage'), false) then
    raise exception 'Not allowed to manage this webhook endpoint' using errcode = '42501', hint = 'WEBHOOK_FORBIDDEN';
  end if;
  if v_status in ('pending', 'processing') then
    raise exception 'The delivery is still in progress' using errcode = 'PT409', hint = 'WEBHOOK_DELIVERY_IN_PROGRESS';
  end if;
  if not v_enabled then
    raise exception 'Webhook endpoint is disabled' using errcode = '55000', hint = 'WEBHOOK_ENDPOINT_DISABLED';
  end if;
  if exists (
    select 1 from "large_app"."webhook_destinations" d
    where d."id" = v_endpoint and d."owner_changed_at" > v_created
  ) then
    raise exception 'The endpoint changed owner after this delivery was queued' using errcode = 'PT409', hint = 'WEBHOOK_DELIVERY_OWNER_CHANGED';
  end if;
  update "large_app"."webhook_deliveries" v
  set "status" = 'pending', "attempt" = 0, "available_at" = now(), "leased_until" = null, "processed_at" = null, "last_error" = null, "updated_at" = now()
  where v."id" = redeliver_webhook.delivery;
  return redeliver_webhook.delivery;
end;
$$;

revoke execute
  on function "better_supabase"."redeliver_webhook"(uuid)
  from public, anon, authenticated;

grant execute on function "better_supabase"."redeliver_webhook"(uuid) to authenticated, service_role;

-- One delivery as the caller may read it (a member with the read permission, or
-- the service), or null; the job source of dispatch_webhook and redeliver_webhook.
-- The payload is in it only for a caller who may read what the event carries:
-- the permission the event was published with.
create or replace function "better_supabase"."get_webhook_delivery" (
  delivery uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_endpoint uuid;
  v_tenant uuid;
  v_enabled boolean;
begin
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  select v."destination_id" into v_endpoint
  from "large_app"."webhook_deliveries" v where v."id" = get_webhook_delivery.delivery;
  if not found then
    return null;
  end if;
  select d."organization_id", d."enabled" into v_tenant, v_enabled
  from "large_app"."webhook_destinations" d where d."id" = v_endpoint;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.view'), false) then
    return null;
  end if;
  return (
    select jsonb_build_object('id', v."id", 'endpointId', v."destination_id", 'type', v."event_kind", 'status', v."status", 'attempt', v."attempt", 'responseStatus', v."response_status", 'durationMs', v."duration_ms", 'lastError', v."last_error", 'processedAt', v."processed_at", 'createdAt', v."created_at")
      || case when (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) or coalesce(better_supabase.can('tenant', v_tenant, coalesce(v."read_permission", 'webhook.view')), false) then jsonb_build_object('payload', v."payload") else '{}'::jsonb end
    from "large_app"."webhook_deliveries" v where v."id" = get_webhook_delivery.delivery
  );
end;
$$;

revoke execute
  on function "better_supabase"."get_webhook_delivery"(uuid)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."get_webhook_delivery"(uuid)
  to authenticated, service_role;

-- Deletes up to batch finished deliveries (and dead ones with include_dead)
-- created before older_than. A purged event id can be queued again for the
-- same endpoint, so keep older_than above the window you republish in.
-- Nightly with pg_cron: select cron.schedule('purge-webhook-deliveries', '45 3 * * *', 'select "better_supabase"."purge_webhook_deliveries"()');
create or replace function "better_supabase"."purge_webhook_deliveries" (
  older_than   interval default '30 days',
  include_dead boolean  default false,
  batch        integer  default 10000
)
  returns integer
  language plpgsql
  security definer
  set search_path = ''
  as $$
declare
  v_purged integer;
begin
  with purged as (
    delete from "large_app"."webhook_deliveries"
    where "id" in (
      select v."id" from "large_app"."webhook_deliveries" v
      where (v."created_at" < now() - least(purge_webhook_deliveries.older_than, "better_supabase"."retention_floor"('webhook_deliveries'))
      and v."created_at" < now() - coalesce("better_supabase"."retention_for_memo"('webhook_deliveries', (v."organization_id")::text), purge_webhook_deliveries.older_than)
      and not "better_supabase"."is_held_memo"('webhook_deliveries', (v."organization_id")::text))
        and (
          v."status" in ('completed', 'canceled')
          or (purge_webhook_deliveries.include_dead and v."status" = 'dead_lettered')
        )
      limit purge_webhook_deliveries.batch
    )
    returning 1
  )
  select count(*)::integer into v_purged from purged;
  return v_purged;
end;
$$;

revoke execute
  on function "better_supabase"."purge_webhook_deliveries"(interval, boolean, integer)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."purge_webhook_deliveries"(interval, boolean, integer)
  to service_role;

-- A new signing secret, returned once. Older secrets keep signing for
-- overlap, so receivers can switch without dropping deliveries.
create or replace function "better_supabase"."rotate_webhook_secret" (
  endpoint uuid,
  overlap  interval default '24 hours',
  secret   text     default null
)
  returns text
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_enabled boolean;
  v_secret text := coalesce(
    rotate_webhook_secret.secret,
    'whsec_' || encode(extensions.gen_random_bytes(32), 'base64')
  );
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  select d."organization_id", d."enabled" into v_tenant, v_enabled
  from "large_app"."webhook_destinations" d where d."id" = rotate_webhook_secret.endpoint;
  if not found then
    raise exception 'Webhook endpoint not found' using errcode = 'P0002', hint = 'WEBHOOK_ENDPOINT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.view'), false) then
    raise exception 'Webhook endpoint not found' using errcode = 'P0002', hint = 'WEBHOOK_ENDPOINT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.manage'), false) then
    raise exception 'Not allowed to manage this webhook endpoint' using errcode = '42501', hint = 'WEBHOOK_FORBIDDEN';
  end if;
  if length(v_secret) < 16 then
    raise exception 'A webhook secret needs at least 16 characters' using errcode = '22023', hint = 'WEBHOOK_SECRET_TOO_SHORT';
  end if;
  delete from "large_app"."webhook_destination_secrets" s where s."destination_id" = rotate_webhook_secret.endpoint;
  insert into "large_app"."webhook_destination_secrets" ("destination_id", "secret", "organization_id")
  values (rotate_webhook_secret.endpoint, v_secret, v_tenant);
  perform "better_supabase".emit_event('webhook_endpoint.secret_rotated', jsonb_build_object('endpointId', rotate_webhook_secret.endpoint, 'organizationId', v_tenant::text), 'webhooks/' || rotate_webhook_secret.endpoint::text, (v_tenant)::text, null, 'domain');
  perform better_supabase.audit_event(
    event_type => 'webhook_endpoint.secret_rotated',
    category => 'security',
    target_type => 'webhook_endpoint',
    record_id => rotate_webhook_secret.endpoint::text,
    tenant => (v_tenant)::uuid,
    metadata => jsonb_build_object('endpointId', rotate_webhook_secret.endpoint, 'organizationId', v_tenant::text)
  );
  return v_secret;
end;
$$;

revoke execute
  on function "better_supabase"."rotate_webhook_secret"(uuid, interval, text)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."rotate_webhook_secret"(uuid, interval, text)
  to authenticated, service_role;

-- The secrets that sign an endpoint's deliveries: the current one first, then by age.
create or replace function "better_supabase"."webhook_secrets" (
  endpoint uuid
)
  returns text[]
  language sql
  stable
  security definer
  set search_path = ''
  as $$
  select coalesce(array_agg(x.secret order by x.expires desc nulls first, x.created desc), '{}')
  from (
    select s."secret" as secret, null::timestamptz as expires, s."created_at" as created
    from "large_app"."webhook_destination_secrets" s
    where s."destination_id" = webhook_secrets.endpoint
  ) x
$$;

revoke execute
  on function "better_supabase"."webhook_secrets"(uuid)
  from public, anon, authenticated;

grant execute on function "better_supabase"."webhook_secrets"(uuid) to service_role;

-- Adds an endpoint to tenant, from fields such as {"url", "eventTypes",
-- "name"}; returns it. A field it leaves out gets the column default.
create or replace function "better_supabase"."create_webhook_endpoint" (
  tenant uuid,
  fields jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid := create_webhook_endpoint.tenant;
  v_id uuid;
  v_endpoint jsonb;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.manage'), false) then
    raise exception 'Not allowed to manage this webhook endpoint' using errcode = '42501', hint = 'WEBHOOK_FORBIDDEN';
  end if;
  if jsonb_typeof(coalesce(create_webhook_endpoint.fields, '{}')) <> 'object' or exists (
    select 1 from jsonb_each(coalesce(create_webhook_endpoint.fields, '{}')) e
    where case e.key when 'name' then jsonb_typeof(e.value) <> 'string' when 'url' then jsonb_typeof(e.value) <> 'string' when 'enabled' then jsonb_typeof(e.value) <> 'boolean' when 'eventTypes' then (jsonb_typeof(e.value) <> 'array' or exists (select 1 from jsonb_array_elements(e.value) a where jsonb_typeof(a) <> 'string')) else true end
  ) then
    raise exception 'A webhook endpoint field is unknown or has the wrong type' using errcode = '22023', hint = 'WEBHOOK_ENDPOINT_INVALID';
  end if;
  if create_webhook_endpoint.fields ->> 'url' is null or create_webhook_endpoint.fields ->> 'url' !~* '^https://' then
    raise exception 'A webhook endpoint URL must start with https://' using errcode = '22023', hint = 'WEBHOOK_ENDPOINT_URL';
  end if;
  insert into "large_app"."webhook_destinations" ("organization_id", "url", "enabled", "event_kinds", "name")
  values (create_webhook_endpoint.tenant, create_webhook_endpoint.fields ->> 'url', coalesce((create_webhook_endpoint.fields ->> 'enabled')::boolean, true), coalesce(array(select jsonb_array_elements_text(create_webhook_endpoint.fields -> 'eventTypes')), '{}'), create_webhook_endpoint.fields ->> 'name')
  returning "id" into v_id;
  select jsonb_build_object('id', d."id", 'tenant', d."organization_id", 'name', d."name", 'url', d."url", 'enabled', d."enabled", 'eventTypes', d."event_kinds", 'createdBy', d."created_by", 'createdAt', d."created_at", 'updatedAt', d."updated_at") into v_endpoint
  from "large_app"."webhook_destinations" d where d."id" = v_id;
  return v_endpoint;
end;
$$;

revoke execute
  on function "better_supabase"."create_webhook_endpoint"(uuid, jsonb)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."create_webhook_endpoint"(uuid, jsonb)
  to authenticated, service_role;

-- Changes the fields of an endpoint that fields names; returns it. Turning
-- enabled back on clears the failure streak.
create or replace function "better_supabase"."update_webhook_endpoint" (
  endpoint uuid,
  fields   jsonb
)
  returns jsonb
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid;
  v_endpoint jsonb;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  select d."organization_id" into v_tenant
  from "large_app"."webhook_destinations" d where d."id" = update_webhook_endpoint.endpoint;
  if not found then
    raise exception 'Webhook endpoint not found' using errcode = 'P0002', hint = 'WEBHOOK_ENDPOINT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.view'), false) then
    raise exception 'Webhook endpoint not found' using errcode = 'P0002', hint = 'WEBHOOK_ENDPOINT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.manage'), false) then
    raise exception 'Not allowed to manage this webhook endpoint' using errcode = '42501', hint = 'WEBHOOK_FORBIDDEN';
  end if;
  if jsonb_typeof(coalesce(update_webhook_endpoint.fields, '{}')) <> 'object' or exists (
    select 1 from jsonb_each(coalesce(update_webhook_endpoint.fields, '{}')) e
    where case e.key when 'name' then jsonb_typeof(e.value) <> 'string' when 'url' then jsonb_typeof(e.value) <> 'string' when 'enabled' then jsonb_typeof(e.value) <> 'boolean' when 'eventTypes' then (jsonb_typeof(e.value) <> 'array' or exists (select 1 from jsonb_array_elements(e.value) a where jsonb_typeof(a) <> 'string')) else true end
  ) then
    raise exception 'A webhook endpoint field is unknown or has the wrong type' using errcode = '22023', hint = 'WEBHOOK_ENDPOINT_INVALID';
  end if;
  if update_webhook_endpoint.fields ? 'url' then
    if update_webhook_endpoint.fields ->> 'url' is null or update_webhook_endpoint.fields ->> 'url' !~* '^https://' then
    raise exception 'A webhook endpoint URL must start with https://' using errcode = '22023', hint = 'WEBHOOK_ENDPOINT_URL';
  end if;
  end if;
  update "large_app"."webhook_destinations" d set "name" = case when update_webhook_endpoint.fields ? 'name' then update_webhook_endpoint.fields ->> 'name' else d."name" end, "url" = case when update_webhook_endpoint.fields ? 'url' then update_webhook_endpoint.fields ->> 'url' else d."url" end, "enabled" = case when update_webhook_endpoint.fields ? 'enabled' then (update_webhook_endpoint.fields ->> 'enabled')::boolean else d."enabled" end, "event_kinds" = case when update_webhook_endpoint.fields ? 'eventTypes' then array(select jsonb_array_elements_text(update_webhook_endpoint.fields -> 'eventTypes')) else d."event_kinds" end, "updated_at" = now()
  where d."id" = update_webhook_endpoint.endpoint;
  select jsonb_build_object('id', d."id", 'tenant', d."organization_id", 'name', d."name", 'url', d."url", 'enabled', d."enabled", 'eventTypes', d."event_kinds", 'createdBy', d."created_by", 'createdAt', d."created_at", 'updatedAt', d."updated_at") into v_endpoint
  from "large_app"."webhook_destinations" d where d."id" = update_webhook_endpoint.endpoint;
  return v_endpoint;
end;
$$;

revoke execute
  on function "better_supabase"."update_webhook_endpoint"(uuid, jsonb)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."update_webhook_endpoint"(uuid, jsonb)
  to authenticated, service_role;

-- The tenant's endpoints, newest first, without their secrets.
create or replace function "better_supabase"."list_webhook_endpoints" (
  tenant uuid
)
  returns jsonb
  language plpgsql
  stable
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid := list_webhook_endpoints.tenant;
  v_endpoints jsonb;
begin
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.view'), false) then
    raise exception 'Not allowed to manage this webhook endpoint' using errcode = '42501', hint = 'WEBHOOK_FORBIDDEN';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id', d."id", 'tenant', d."organization_id", 'name', d."name", 'url', d."url", 'enabled', d."enabled", 'eventTypes', d."event_kinds", 'createdBy', d."created_by", 'createdAt', d."created_at", 'updatedAt', d."updated_at") order by d."created_at" desc, d."id"), '[]')
  into v_endpoints
  from "large_app"."webhook_destinations" d
  where d."organization_id" = list_webhook_endpoints.tenant;
  return v_endpoints;
end;
$$;

revoke execute
  on function "better_supabase"."list_webhook_endpoints"(uuid)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."list_webhook_endpoints"(uuid)
  to authenticated, service_role;

-- Deletes an endpoint with its secrets and deliveries.
create or replace function "better_supabase"."delete_webhook_endpoint" (
  endpoint uuid
)
  returns boolean
  language plpgsql
  security definer
  set search_path = ''
  as $$
#variable_conflict use_column
declare
  v_tenant uuid;
begin
  if not (large_app.authz_actor_may_write()) then
    raise exception 'This session is read-only' using errcode = '42501', hint = 'ACTOR_READ_ONLY';
  end if;
  if not (select better_supabase.session_active()) then
    raise exception 'This session has ended' using errcode = '28000', hint = 'SESSION_REVOKED';
  end if;
  select d."organization_id" into v_tenant
  from "large_app"."webhook_destinations" d where d."id" = delete_webhook_endpoint.endpoint;
  if not found then
    raise exception 'Webhook endpoint not found' using errcode = 'P0002', hint = 'WEBHOOK_ENDPOINT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.view'), false) then
    raise exception 'Webhook endpoint not found' using errcode = 'P0002', hint = 'WEBHOOK_ENDPOINT_NOT_FOUND';
  end if;
  if not (coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin')) and not coalesce(better_supabase.can('tenant', v_tenant, 'webhook.manage'), false) then
    raise exception 'Not allowed to manage this webhook endpoint' using errcode = '42501', hint = 'WEBHOOK_FORBIDDEN';
  end if;
  delete from "large_app"."webhook_destinations" d
  where d."id" = delete_webhook_endpoint.endpoint;
  return true;
end;
$$;

revoke execute
  on function "better_supabase"."delete_webhook_endpoint"(uuid)
  from public, anon, authenticated;

grant execute
  on function "better_supabase"."delete_webhook_endpoint"(uuid)
  to authenticated, service_role;

-- Tenant isolation (ADR 0099): permissive policies combine with or, so one
-- the app adds would widen the block's. These restrictive policies keep each
-- table to the caller's organizations and what the block's policies grant.
create policy bsb_tenant_scope_select on "large_app"."webhook_destinations"
  as restrictive
  for select
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("organization_id" = any(array(select better_supabase.tenant_ids_with('webhook.view'))))
  );

create policy bsb_tenant_scope_insert on "large_app"."webhook_destinations"
  as restrictive
  for insert
  to public
  with check (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("organization_id" = any(array(select better_supabase.tenant_ids_with('webhook.manage'))))
  );

create policy bsb_tenant_scope_update on "large_app"."webhook_destinations"
  as restrictive
  for update
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("organization_id" = any(array(select better_supabase.tenant_ids_with('webhook.manage'))))
  )
  with check (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("organization_id" = any(array(select better_supabase.tenant_ids_with('webhook.manage'))))
  );

create policy bsb_tenant_scope_delete on "large_app"."webhook_destinations"
  as restrictive
  for delete
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("organization_id" = any(array(select better_supabase.tenant_ids_with('webhook.manage'))))
  );

create policy bsb_tenant_scope_select on "large_app"."webhook_deliveries"
  as restrictive
  for select
  to public
  using (
    "organization_id" = any(array(select better_supabase.member_organization_ids()))
    or ("organization_id" = any(array(select better_supabase.tenant_ids_with('webhook.view'))))
  );

create policy bsb_tenant_scope_insert on "large_app"."webhook_deliveries"
  as restrictive
  for insert
  to public
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_update on "large_app"."webhook_deliveries"
  as restrictive
  for update
  to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())))
  with check ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create policy bsb_tenant_scope_delete on "large_app"."webhook_deliveries"
  as restrictive
  for delete
  to public
  using ("organization_id" = any(array(select better_supabase.member_organization_ids())));

create trigger bsb_updated_at
  before update on "large_app"."webhook_deliveries"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What webhooks declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_webhooks"()
  returns jsonb
  language sql
  immutable
  set search_path = ''
  as $$
  select '{"block":"webhooks","level":1,"operations":{"manage":"webhook.manage","read":"webhook.view"},"tables":[
  {"name":"large_app.webhook_destinations","table":"\"large_app\".\"webhook_destinations\"","tenant":"organization_id"},
  {"name":"large_app.webhook_destination_secrets","table":"\"large_app\".\"webhook_destination_secrets\"","tenant":"organization_id","export":false,"restore":false},
  {"name":"large_app.webhook_deliveries","table":"\"large_app\".\"webhook_deliveries\"","tenant":"organization_id"}
]}'::jsonb
$$;

revoke execute
  on function better_supabase."block_manifest_webhooks"()
  from public, anon, authenticated;

grant execute on function better_supabase."block_manifest_webhooks"() to service_role;
