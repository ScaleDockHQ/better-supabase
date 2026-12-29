-- ==== alone: schema supabase/schemas/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block outbox@8 managed
-- @bsb-hash sha256:22be8e6ccb86a77c9dba8d468377af82e1acd47637c1f34fba1a5c562052d21f
-- Events written in the same transaction as the change, read by named consumers with their own cursor and lease, kept for history and relayed as CloudEvents.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."outbox_events" (
  "id" uuid primary key default gen_random_uuid(),
  "position" bigint generated always as identity unique,
  "type" text not null,
  "source" text,
  "subject" text,
  "tenant_id" uuid,
  "key" text,
  "payload" jsonb not null default '{}',
  "actor_id" uuid,
  "traceparent" text,
  "tracestate" text,
  "schema_version" integer,
  "causation_id" text,
  "correlation_id" text,
  "created_at" timestamptz not null default now(),
  "xid" xid8 not null default pg_current_xact_id()
);
create unique index outbox_events_key_idx on "better_supabase"."outbox_events" ("key", "tenant_id") nulls not distinct where "key" is not null;
create index outbox_events_subject_idx on "better_supabase"."outbox_events" ("subject", "position");
create index outbox_events_type_idx on "better_supabase"."outbox_events" ("type", "position");
create index outbox_events_created_idx on "better_supabase"."outbox_events" ("created_at");
create index outbox_events_xid_idx on "better_supabase"."outbox_events" ("xid", "position");
create or replace function "better_supabase"."outbox_stamp_xid"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new."xid" := pg_current_xact_id();
  else
    new."xid" := old."xid";
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."outbox_stamp_xid"() from public, anon, authenticated;
create trigger "bsb_outbox_stamp_xid" before insert or update of "xid" on "better_supabase"."outbox_events"
for each row execute function "better_supabase"."outbox_stamp_xid"();
alter table "better_supabase"."outbox_events" enable row level security;
revoke all on "better_supabase"."outbox_events" from public, anon, authenticated;
grant all on "better_supabase"."outbox_events" to service_role;

create table "better_supabase"."outbox_consumers" (
  "name" text primary key,
  -- The last event passed, ordered by (transaction id, position). Without
  -- the xid column, cursor_xid stays 0 and the position alone orders.
  "cursor_xid" xid8 not null default '0',
  "cursor_position" bigint not null default 0,
  -- Type patterns ('organization.*', 'invoice.paid'); null takes every event.
  "types" text[],
  "lease_owner" text,
  "lease_expires_at" timestamptz,
  -- Failed claims in a row since the cursor last moved, and when to try again.
  "attempts" integer not null default 0,
  "last_error" text,
  "retry_at" timestamptz,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."outbox_consumers" enable row level security;
revoke all on "better_supabase"."outbox_consumers" from public, anon, authenticated;
grant all on "better_supabase"."outbox_consumers" to service_role;

-- Events a consumer skipped after max_attempts failures, with a copy of the
-- event, so one bad event can't stop the consumer.
create table "better_supabase"."outbox_dead_letters" (
  "consumer" text not null references "better_supabase"."outbox_consumers" ("name") on delete cascade,
  "position" bigint not null,
  "event_id" text not null,
  "type" text not null,
  "event" jsonb not null,
  "attempts" integer not null,
  "error" text,
  "dead_at" timestamptz not null default now(),
  primary key ("consumer", "position")
);
create index outbox_dead_letters_dead_at_idx on "better_supabase"."outbox_dead_letters" ("dead_at");
alter table "better_supabase"."outbox_dead_letters" enable row level security;
revoke all on "better_supabase"."outbox_dead_letters" from public, anon, authenticated;
grant all on "better_supabase"."outbox_dead_letters" to service_role;
create table "better_supabase"."outbox_consumer_tenants" (
  consumer text not null,
  "tenant_id" text not null,
  attempts integer not null default 0,
  retry_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (consumer, "tenant_id")
);
create index outbox_consumer_tenants_tenant_idx on "better_supabase"."outbox_consumer_tenants" ("tenant_id");
alter table "better_supabase"."outbox_consumer_tenants" enable row level security;
revoke all on "better_supabase"."outbox_consumer_tenants" from public, anon, authenticated;
grant all on "better_supabase"."outbox_consumer_tenants" to service_role;
create table "better_supabase"."outbox_keys" (
  event_key text primary key,
  created_at timestamptz not null default now()
);
create index outbox_keys_created_at_idx on "better_supabase"."outbox_keys" (created_at);
alter table "better_supabase"."outbox_keys" enable row level security;
revoke all on "better_supabase"."outbox_keys" from public, anon, authenticated;
grant all on "better_supabase"."outbox_keys" to service_role;


-- create or replace can't change the return type or the arguments of an
-- earlier install.

-- Appends an event in the caller's transaction, so it exists only if the
-- transaction commits, and returns its id. A repeated key (per tenant)
-- returns the first event's id. The payload is at most 65536 bytes as JSON.
-- traceparent and tracestate (W3C Trace Context) default to the request
-- headers PostgREST exposes; a malformed traceparent is dropped, not refused.
-- causation_id is the id of the event that caused this one and correlation_id
-- the id of the chain both belong to. They default to the transaction settings
-- better_supabase.causation_id and better_supabase.correlation_id, then, for the
-- service role only, to the request headers x-bsb-causation-id and
-- x-bsb-correlation-id. Without a correlation_id an event joins its
-- cause's chain. schema_version is null for version 1 of the event's schema.
create or replace function "better_supabase"."emit_event"(
  event_type text,
  payload jsonb default '{}',
  subject text default null,
  tenant text default null,
  key text default null,
  source text default null,
  traceparent text default null,
  tracestate text default null,
  schema_version integer default null,
  causation_id text default null,
  correlation_id text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  found_id text;
  v_run uuid := better_supabase.import_run();
  v_mode text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_traceparent text := left(coalesce(traceparent, v_headers ->> 'traceparent'), 55);
  v_tracestate text := coalesce(tracestate, case when traceparent is null then v_headers ->> 'tracestate' end);
  v_service boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin');
  v_causation text := left(coalesce(
    nullif(btrim(causation_id), ''),
    nullif(current_setting('better_supabase.causation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-causation-id'), '') end
  ), 200);
  v_correlation text := left(coalesce(
    nullif(btrim(correlation_id), ''),
    nullif(current_setting('better_supabase.correlation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-correlation-id'), '') end
  ), 200);
begin
  if event_type is null or btrim(event_type) = '' then
    raise exception 'An event needs a type' using errcode = '22023', hint = 'OUTBOX_TYPE_REQUIRED';
  end if;
  if octet_length(coalesce(payload, '{}')::text) > 65536 then
    raise exception 'An event payload is at most 65536 bytes; store the data and send its id' using errcode = '22023', hint = 'OUTBOX_PAYLOAD_TOO_LARGE';
  end if;
  -- Version 00 has four fields; a later version's extra fields are cut off.
  if v_traceparent is null
    or v_traceparent !~ '^[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}$'
    or left(v_traceparent, 2) = 'ff'
    or substr(v_traceparent, 4, 32) = repeat('0', 32)
    or substr(v_traceparent, 37, 16) = repeat('0', 16) then
    v_traceparent := null;
    v_tracestate := null;
  end if;
  if octet_length(v_tracestate) > 512 then
    v_tracestate := null;
  end if;
  -- In import mode (ADR 0141) the run's imports.events policy decides: the
  -- event type's own entry, then the default, then skip.
  if v_run is not null then
    v_mode := coalesce(
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> event_type,
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> 'default',
      'skip'
    );
    if v_mode = 'skip' then
      return null;
    elsif v_mode = 'tag' then
      payload := coalesce(payload, '{}'::jsonb) || jsonb_build_object('importRunId', v_run);
    end if;
  end if;
  if key is not null then
    select e."id"::text into found_id from "better_supabase"."outbox_events" e
    where e."key" = key and (e."tenant_id" = tenant::uuid or (e."tenant_id" is null and tenant::uuid is null));
    if found_id is not null then
      return found_id;
    end if;
  end if;
  if v_correlation is null and v_causation is not null then
    select coalesce(e."correlation_id", e."id"::text) into v_correlation from "better_supabase"."outbox_events" e
    where e."id" = better_supabase.try_column_type(v_causation, (null::"better_supabase"."outbox_events")."id");
  end if;
  insert into "better_supabase"."outbox_events" ("type", "payload", "source", "subject", "tenant_id", "key", "actor_id", "traceparent", "tracestate", "schema_version", "causation_id", "correlation_id")
  values (event_type, coalesce(payload, '{}'), source, coalesce(subject, payload ->> 'subject'), tenant::uuid, key, auth.uid(), v_traceparent, v_tracestate, schema_version, v_causation, v_correlation)
  on conflict do nothing
  returning "id"::text into found_id;
  if found_id is null then
    -- Another transaction emitted the same key first.
    select e."id"::text into found_id from "better_supabase"."outbox_events" e
    where e."key" = key and (e."tenant_id" = tenant::uuid or (e."tenant_id" is null and tenant::uuid is null));
  end if;
  return found_id;
end;
$$;
revoke execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) to service_role;

-- Registers a consumer. A new one starts after the latest event, or at the
-- first with from_start. Registering again changes only its types. The start
-- never passes the snapshot's xmax: an event stamped with a transaction id the
-- database has not reached (rows restored from another database) would
-- otherwise hide every new event until the counter caught up. It never starts
-- before the caller's own events either: their id passes xmax while an older
-- transaction is open.
create or replace function "better_supabase"."outbox_register"(consumer text, types text[] default null, from_start boolean default false)
returns bigint
language sql
security definer
set search_path = ''
as $$
  insert into "better_supabase"."outbox_consumers" ("name", "cursor_xid", "cursor_position", "types")
  select consumer, start.xid, start.position, types
  from (select 1) one
  left join lateral (
    select e."xid" as xid, e."position" as position from "better_supabase"."outbox_events" e
    where not from_start
    order by e."xid" desc, e."position" desc
    limit 1
  ) latest on true
  left join lateral (
    select e."xid" as xid, e."position" as position from "better_supabase"."outbox_events" e
    where not from_start and e."xid" = pg_current_xact_id_if_assigned()
    order by e."position" desc
    limit 1
  ) mine on true
  cross join lateral (
    select v.xid, v.position from (values (least(coalesce(latest.xid, '0'), pg_snapshot_xmax(pg_current_snapshot())), coalesce(latest.position, 0)), (mine.xid, mine.position)) v (xid, position)
    where v.xid is not null
    order by v.xid desc, v.position desc
    limit 1
  ) start
  on conflict ("name") do update set "types" = excluded."types", "updated_at" = now()
  returning "cursor_position"
$$;

create or replace function "better_supabase"."outbox_has_work"()
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."outbox_consumers" c
    where (c."retry_at" is null or c."retry_at" <= now())
      and exists (select 1 from "better_supabase"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position"))
  )
$$;

-- Deletes a consumer and its cursor, so purge_outbox no longer waits for it.
create or replace function "better_supabase"."outbox_unregister"(consumer text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  delete from "better_supabase"."outbox_consumers" k where k."name" = consumer;
  return found;
end;
$$;

-- Leases the consumer to owner and returns its next events after the
-- cursor. Events of transactions still running are held back, and
-- events sort by (xid, position), so a transaction that commits late sorts
-- after the cursor and is never skipped. When no event matches the consumer's types,
-- the cursor moves past the settled events it scanned. After a failure
-- (outbox_fail) the consumer waits until retry_at, then claims one event at
-- a time, so the next failure belongs to that event.
create or replace function "better_supabase"."outbox_claim"(consumer text, owner text, max_events integer default 100, lease interval default '1 minute')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "better_supabase"."outbox_consumers";
  events jsonb;
  v_xmin xid8 := pg_snapshot_xmin(pg_current_snapshot());
begin
  update "better_supabase"."outbox_consumers" k
  set "lease_owner" = owner, "lease_expires_at" = now() + lease, "updated_at" = now()
  where k."name" = consumer
    and (k."lease_expires_at" is null or k."lease_expires_at" < now() or k."lease_owner" = owner)
    and (k."retry_at" is null or k."retry_at" <= now())
  returning k.* into c;
  if not found then
    if not exists (select 1 from "better_supabase"."outbox_consumers" k where k."name" = consumer) then
      raise exception 'Unknown outbox consumer %', consumer using errcode = 'P0002', hint = 'OUTBOX_UNKNOWN_CONSUMER';
    end if;
    return '[]';
  end if;
  select jsonb_agg(x.event order by x.n) into events
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, row_number() over (order by e."xid", e."position") as n
    from "better_supabase"."outbox_events" e
    where (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
      and e."xid" < v_xmin
      and (c."types" is null or exists (
        select 1 from unnest(c."types") p
        where p = '*' or p = e."type"
          or (right(p, 2) = '.*' and starts_with(e."type", left(p, -1)))
          or (left(p, 2) = '*.' and right(e."type", length(p) - 1) = substr(p, 2))
      ))
    order by e."xid", e."position"
    limit case when c."attempts" > 0 then 1 else max_events end
  ) x;
  if events is null then
    update "better_supabase"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "better_supabase"."outbox_events" e
      where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin
      order by e."xid" desc, e."position" desc
      limit 1
    )
    where k."name" = consumer
      and exists (select 1 from "better_supabase"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin);
  end if;
  return coalesce(events, '[]');
end;
$$;

-- Moves the cursor to the event at position upto (when given), clears the
-- failure count and releases the lease. False when owner no longer holds it.
create or replace function "better_supabase"."outbox_ack"(consumer text, owner text, upto bigint default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  update "better_supabase"."outbox_consumers" k
  set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "better_supabase"."outbox_events" e where e."position" = upto
    ),
    "attempts" = 0, "last_error" = null, "retry_at" = null,
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
    and upto is not null
    and exists (select 1 from "better_supabase"."outbox_events" e where e."position" = upto and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
  if found then
    return true;
  end if;
  update "better_supabase"."outbox_consumers" k
  set "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner;
  return found;
end;
$$;

-- Records a failed claim and releases the lease. The consumer waits
-- 2^attempts seconds (at most max_backoff) before its next claim. When the
-- claim held the one event at position failed and the consumer has failed
-- max_attempts times, the event goes to the dead letters and the cursor
-- moves past it. Returns 'retrying', 'dead', or null when owner no longer
-- holds the lease.
create or replace function "better_supabase"."outbox_fail"(
  consumer text,
  owner text,
  failed bigint default null,
  error text default null,
  max_attempts integer default 10,
  max_backoff interval default '10 minutes'
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "better_supabase"."outbox_consumers";
begin
  update "better_supabase"."outbox_consumers" k
  set "attempts" = k."attempts" + 1, "last_error" = left(error, 4000),
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
  returning k.* into c;
  if not found then
    return null;
  end if;
  if failed is not null and c."attempts" >= greatest(coalesce(max_attempts, 10), 1) then
    insert into "better_supabase"."outbox_dead_letters" ("consumer", "position", "event_id", "type", "event", "attempts", "error")
    select consumer, e."position", e."id"::text, e."type", jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ), c."attempts", c."last_error"
    from "better_supabase"."outbox_events" e
    where e."position" = failed and (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
    on conflict do nothing;
    update "better_supabase"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
        select e."xid", e."position" from "better_supabase"."outbox_events" e where e."position" = failed
      ),
      "attempts" = 0, "retry_at" = null
    where k."name" = consumer
      and exists (select 1 from "better_supabase"."outbox_events" e where e."position" = failed and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
    if found then
      return 'dead';
    end if;
  end if;
  update "better_supabase"."outbox_consumers" k
  set "retry_at" = now() + least(
    coalesce(max_backoff, '10 minutes'),
    interval '1 second' * power(2, least(c."attempts", 20))
  )
  where k."name" = consumer;
  return 'retrying';
end;
$$;

-- A consumer's dead letters, newest first, with keyset paging (B5).

create or replace function "better_supabase"."outbox_dead_letters"(
  consumer text,
  max_rows integer default 100,
  before timestamptz default null,
  before_position bigint default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'consumer', x."consumer",
    'position', x."position",
    'event', x."event",
    'attempts', x."attempts",
    'error', x."error",
    'dead_at', x."dead_at"
  ) order by x."dead_at" desc, x."position" desc), '[]')
  from (
    select * from "better_supabase"."outbox_dead_letters" d
    where d."consumer" = outbox_dead_letters.consumer
      and (
        outbox_dead_letters.before is null
        or (d."dead_at", d."position") < (outbox_dead_letters.before, coalesce(outbox_dead_letters.before_position, 9223372036854775807))
      )
    order by d."dead_at" desc, d."position" desc
    limit least(greatest(coalesce(max_rows, 100), 1), 1000)
  ) x
$$;


-- Replays a dead-lettered event once by re-emitting its payload and deleting the dead letter (B5).
create or replace function "better_supabase"."outbox_replay_dead_letter"(consumer text, dead_position bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."outbox_dead_letters"%rowtype;
  v_ev jsonb;
begin
  delete from "better_supabase"."outbox_dead_letters" d
    where d."consumer" = outbox_replay_dead_letter.consumer
      and d."position" = outbox_replay_dead_letter.dead_position
    returning * into v_row;
  if not found then
    return false;
  end if;
  v_ev := v_row."event";
  insert into "better_supabase"."outbox_events" ("type", "payload", "subject")
  values (
    coalesce(v_ev ->> 'type', 'replayed.event'),
    coalesce(v_ev -> 'data', v_ev -> 'payload', '{}'::jsonb), v_ev ->> 'subject'
  );
  return true;
end;
$$;

-- Kept events, by subject and type, oldest first.
create or replace function "better_supabase"."outbox_history"(subject text default null, event_type text default null, after bigint default 0, max_events integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.event order by x.position), '[]')
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, e."position" as position
    from "better_supabase"."outbox_events" e
    where e."position" > "outbox_history".after
      and ("outbox_history".subject is null or e."subject" = "outbox_history".subject)
      and ("outbox_history".event_type is null or e."type" = "outbox_history".event_type)
    order by e."position"
    limit "outbox_history".max_events
  ) x
$$;

-- Deletes up to batch events older than older_than that every consumer has
-- passed, and returns how many, along with dead letters older than
-- older_than. With ignore_idle, a consumer that hasn't claimed for that long
-- no longer holds events back. Run it until it returns less than batch.
-- A null older_than or batch takes its default.
create or replace function "better_supabase"."purge_outbox"(older_than interval default '30 days', batch integer default 10000, ignore_idle interval default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_purged integer;
begin
  with active as (
    select k."cursor_xid", k."cursor_position" from "better_supabase"."outbox_consumers" k
    where ignore_idle is null or k."updated_at" >= now() - ignore_idle
  ),
  letters as (
    delete from "better_supabase"."outbox_dead_letters" x
    where x."dead_at" < now() - coalesce(older_than, '30 days'::interval)
  ),
  gone as (
    delete from "better_supabase"."outbox_events" e
    where e."id" in (
      select d."id" from "better_supabase"."outbox_events" d
      where d."created_at" < now() - coalesce(older_than, '30 days'::interval)
        and (
          not exists (select 1 from active)
          or (d."xid", d."position") <= (
            select a."cursor_xid", a."cursor_position" from active a
            order by a."cursor_xid", a."cursor_position"
            limit 1
          )
        )
      order by d."created_at"
      limit coalesce(batch, 10000)
    )
    returning 1
  )
  select count(*)::integer into v_purged from gone;
  return v_purged;
end;
$$;
revoke execute on function "better_supabase"."outbox_register"(text, text[], boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_register"(text, text[], boolean) to service_role;
revoke execute on function "better_supabase"."outbox_unregister"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_unregister"(text) to service_role;
revoke execute on function "better_supabase"."outbox_claim"(text, text, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_claim"(text, text, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_ack"(text, text, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_ack"(text, text, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_fail"(text, text, bigint, text, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_fail"(text, text, bigint, text, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_dead_letters"(text, integer, timestamptz, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_dead_letters"(text, integer, timestamptz, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_replay_dead_letter"(text, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_replay_dead_letter"(text, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_history"(text, text, bigint, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_history"(text, text, bigint, integer) to service_role;
revoke execute on function "better_supabase"."purge_outbox"(interval, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."purge_outbox"(interval, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_has_work"() from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_has_work"() to service_role;

-- A row trigger that emits <prefix>.created, .updated and .deleted with the
-- row as payload. prefix defaults to the table name.
create or replace function "better_supabase"."outbox_row_event"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  row_data jsonb := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  prefix text := coalesce(nullif(tg_argv[0], ''), tg_table_name);
  tenant_column text := nullif(tg_argv[1], '');
begin
  perform "better_supabase"."emit_event"(
    prefix || '.' || case tg_op when 'INSERT' then 'created' when 'UPDATE' then 'updated' else 'deleted' end,
    jsonb_build_object('table', tg_table_schema || '.' || tg_table_name, 'row', row_data),
    tg_table_name || '/' || coalesce(row_data ->> 'id', ''),
    case when tenant_column is null then null else row_data ->> tenant_column end,
    null,
    'better-supabase/track_events'
  );
  return null;
end;
$$;
revoke execute on function "better_supabase"."outbox_row_event"() from public, anon, authenticated;

create or replace function "better_supabase"."track_events"(target regclass, type_prefix text default null, tenant_column text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  execute format('drop trigger if exists "bsb_outbox_events" on %s', target);
  execute format('drop trigger if exists "bsb_outbox_events_update" on %s', target);
  execute format(
    'create trigger "bsb_outbox_events" after insert or delete on %s for each row execute function "better_supabase"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
  -- jsonb, not the row: a row comparison fails on columns without equality (json).
  execute format(
    'create trigger "bsb_outbox_events_update" after update on %s for each row when (to_jsonb(old) is distinct from to_jsonb(new)) execute function "better_supabase"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
end;
$$;
revoke execute on function "better_supabase"."track_events"(regclass, text, text) from public, anon, authenticated;
-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function "better_supabase"."outbox_notify"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', '{"kind":"outbox"}');
  end if;
  return null;
end;
$$;
revoke all on function "better_supabase"."outbox_notify"() from public;
create or replace trigger bsb_notify_work
  after insert on "better_supabase"."outbox_events"
  referencing new table as new_rows
  for each statement execute function "better_supabase"."outbox_notify"();

-- ==== alone: data supabase/better-supabase-data/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block-data outbox
-- @bsb-hash sha256:48483668b4b2e5dee5403e6e5f9284ce6c062d512935d241cefd877d78a0f91d
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('outbox', 8, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== with every module: schema supabase/schemas/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block outbox@8 managed
-- @bsb-hash sha256:1a60afbaf7f839a9b8e35aca35625db3a3817903338d6f2c3d7f89ba395205dd
-- Events written in the same transaction as the change, read by named consumers with their own cursor and lease, kept for history and relayed as CloudEvents.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."outbox_events" (
  "id" uuid primary key default gen_random_uuid(),
  "position" bigint generated always as identity unique,
  "type" text not null,
  "source" text,
  "subject" text,
  "tenant_id" uuid,
  "key" text,
  "payload" jsonb not null default '{}',
  "actor_id" uuid,
  "traceparent" text,
  "tracestate" text,
  "schema_version" integer,
  "causation_id" text,
  "correlation_id" text,
  "created_at" timestamptz not null default now(),
  "xid" xid8 not null default pg_current_xact_id()
);
create unique index outbox_events_key_idx on "better_supabase"."outbox_events" ("key", "tenant_id") nulls not distinct where "key" is not null;
create index outbox_events_subject_idx on "better_supabase"."outbox_events" ("subject", "position");
create index outbox_events_type_idx on "better_supabase"."outbox_events" ("type", "position");
create index outbox_events_created_idx on "better_supabase"."outbox_events" ("created_at");
create index outbox_events_xid_idx on "better_supabase"."outbox_events" ("xid", "position");
create or replace function "better_supabase"."outbox_stamp_xid"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new."xid" := pg_current_xact_id();
  else
    new."xid" := old."xid";
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."outbox_stamp_xid"() from public, anon, authenticated;
create trigger "bsb_outbox_stamp_xid" before insert or update of "xid" on "better_supabase"."outbox_events"
for each row execute function "better_supabase"."outbox_stamp_xid"();
alter table "better_supabase"."outbox_events" enable row level security;
revoke all on "better_supabase"."outbox_events" from public, anon, authenticated;
grant all on "better_supabase"."outbox_events" to service_role;

create table "better_supabase"."outbox_consumers" (
  "name" text primary key,
  -- The last event passed, ordered by (transaction id, position). Without
  -- the xid column, cursor_xid stays 0 and the position alone orders.
  "cursor_xid" xid8 not null default '0',
  "cursor_position" bigint not null default 0,
  -- Type patterns ('organization.*', 'invoice.paid'); null takes every event.
  "types" text[],
  "lease_owner" text,
  "lease_expires_at" timestamptz,
  -- Failed claims in a row since the cursor last moved, and when to try again.
  "attempts" integer not null default 0,
  "last_error" text,
  "retry_at" timestamptz,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."outbox_consumers" enable row level security;
revoke all on "better_supabase"."outbox_consumers" from public, anon, authenticated;
grant all on "better_supabase"."outbox_consumers" to service_role;

-- Events a consumer skipped after max_attempts failures, with a copy of the
-- event, so one bad event can't stop the consumer.
create table "better_supabase"."outbox_dead_letters" (
  "consumer" text not null references "better_supabase"."outbox_consumers" ("name") on delete cascade,
  "position" bigint not null,
  "event_id" text not null,
  "type" text not null,
  "event" jsonb not null,
  "attempts" integer not null,
  "error" text,
  "dead_at" timestamptz not null default now(),
  primary key ("consumer", "position")
);
create index outbox_dead_letters_dead_at_idx on "better_supabase"."outbox_dead_letters" ("dead_at");
alter table "better_supabase"."outbox_dead_letters" enable row level security;
revoke all on "better_supabase"."outbox_dead_letters" from public, anon, authenticated;
grant all on "better_supabase"."outbox_dead_letters" to service_role;
create table "better_supabase"."outbox_consumer_tenants" (
  consumer text not null,
  "tenant_id" text not null,
  attempts integer not null default 0,
  retry_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (consumer, "tenant_id")
);
create index outbox_consumer_tenants_tenant_idx on "better_supabase"."outbox_consumer_tenants" ("tenant_id");
alter table "better_supabase"."outbox_consumer_tenants" enable row level security;
revoke all on "better_supabase"."outbox_consumer_tenants" from public, anon, authenticated;
grant all on "better_supabase"."outbox_consumer_tenants" to service_role;
create table "better_supabase"."outbox_keys" (
  event_key text primary key,
  created_at timestamptz not null default now()
);
create index outbox_keys_created_at_idx on "better_supabase"."outbox_keys" (created_at);
alter table "better_supabase"."outbox_keys" enable row level security;
revoke all on "better_supabase"."outbox_keys" from public, anon, authenticated;
grant all on "better_supabase"."outbox_keys" to service_role;


-- create or replace can't change the return type or the arguments of an
-- earlier install.

-- Appends an event in the caller's transaction, so it exists only if the
-- transaction commits, and returns its id. A repeated key (per tenant)
-- returns the first event's id. The payload is at most 65536 bytes as JSON.
-- traceparent and tracestate (W3C Trace Context) default to the request
-- headers PostgREST exposes; a malformed traceparent is dropped, not refused.
-- causation_id is the id of the event that caused this one and correlation_id
-- the id of the chain both belong to. They default to the transaction settings
-- better_supabase.causation_id and better_supabase.correlation_id, then, for the
-- service role only, to the request headers x-bsb-causation-id and
-- x-bsb-correlation-id. Without a correlation_id an event joins its
-- cause's chain. schema_version is null for version 1 of the event's schema.
create or replace function "better_supabase"."emit_event"(
  event_type text,
  payload jsonb default '{}',
  subject text default null,
  tenant text default null,
  key text default null,
  source text default null,
  traceparent text default null,
  tracestate text default null,
  schema_version integer default null,
  causation_id text default null,
  correlation_id text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  found_id text;
  v_run uuid := better_supabase.import_run();
  v_mode text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_traceparent text := left(coalesce(traceparent, v_headers ->> 'traceparent'), 55);
  v_tracestate text := coalesce(tracestate, case when traceparent is null then v_headers ->> 'tracestate' end);
  v_service boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin');
  v_causation text := left(coalesce(
    nullif(btrim(causation_id), ''),
    nullif(current_setting('better_supabase.causation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-causation-id'), '') end
  ), 200);
  v_correlation text := left(coalesce(
    nullif(btrim(correlation_id), ''),
    nullif(current_setting('better_supabase.correlation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-correlation-id'), '') end
  ), 200);
begin
  if event_type is null or btrim(event_type) = '' then
    raise exception 'An event needs a type' using errcode = '22023', hint = 'OUTBOX_TYPE_REQUIRED';
  end if;
  if octet_length(coalesce(payload, '{}')::text) > 65536 then
    raise exception 'An event payload is at most 65536 bytes; store the data and send its id' using errcode = '22023', hint = 'OUTBOX_PAYLOAD_TOO_LARGE';
  end if;
  -- Version 00 has four fields; a later version's extra fields are cut off.
  if v_traceparent is null
    or v_traceparent !~ '^[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}$'
    or left(v_traceparent, 2) = 'ff'
    or substr(v_traceparent, 4, 32) = repeat('0', 32)
    or substr(v_traceparent, 37, 16) = repeat('0', 16) then
    v_traceparent := null;
    v_tracestate := null;
  end if;
  if octet_length(v_tracestate) > 512 then
    v_tracestate := null;
  end if;
  -- In import mode (ADR 0141) the run's imports.events policy decides: the
  -- event type's own entry, then the default, then skip.
  if v_run is not null then
    v_mode := coalesce(
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> event_type,
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> 'default',
      'skip'
    );
    if v_mode = 'skip' then
      return null;
    elsif v_mode = 'tag' then
      payload := coalesce(payload, '{}'::jsonb) || jsonb_build_object('importRunId', v_run);
    end if;
  end if;
  if key is not null then
    select e."id"::text into found_id from "better_supabase"."outbox_events" e
    where e."key" = key and (e."tenant_id" = tenant::uuid or (e."tenant_id" is null and tenant::uuid is null));
    if found_id is not null then
      return found_id;
    end if;
  end if;
  if v_correlation is null and v_causation is not null then
    select coalesce(e."correlation_id", e."id"::text) into v_correlation from "better_supabase"."outbox_events" e
    where e."id" = better_supabase.try_column_type(v_causation, (null::"better_supabase"."outbox_events")."id");
  end if;
  insert into "better_supabase"."outbox_events" ("type", "payload", "source", "subject", "tenant_id", "key", "actor_id", "traceparent", "tracestate", "schema_version", "causation_id", "correlation_id")
  values (event_type, coalesce(payload, '{}'), source, coalesce(subject, payload ->> 'subject'), tenant::uuid, key, auth.uid(), v_traceparent, v_tracestate, schema_version, v_causation, v_correlation)
  on conflict do nothing
  returning "id"::text into found_id;
  if found_id is null then
    -- Another transaction emitted the same key first.
    select e."id"::text into found_id from "better_supabase"."outbox_events" e
    where e."key" = key and (e."tenant_id" = tenant::uuid or (e."tenant_id" is null and tenant::uuid is null));
  end if;
  return found_id;
end;
$$;
revoke execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) to service_role;

-- Registers a consumer. A new one starts after the latest event, or at the
-- first with from_start. Registering again changes only its types. The start
-- never passes the snapshot's xmax: an event stamped with a transaction id the
-- database has not reached (rows restored from another database) would
-- otherwise hide every new event until the counter caught up. It never starts
-- before the caller's own events either: their id passes xmax while an older
-- transaction is open.
create or replace function "better_supabase"."outbox_register"(consumer text, types text[] default null, from_start boolean default false)
returns bigint
language sql
security definer
set search_path = ''
as $$
  insert into "better_supabase"."outbox_consumers" ("name", "cursor_xid", "cursor_position", "types")
  select consumer, start.xid, start.position, types
  from (select 1) one
  left join lateral (
    select e."xid" as xid, e."position" as position from "better_supabase"."outbox_events" e
    where not from_start
    order by e."xid" desc, e."position" desc
    limit 1
  ) latest on true
  left join lateral (
    select e."xid" as xid, e."position" as position from "better_supabase"."outbox_events" e
    where not from_start and e."xid" = pg_current_xact_id_if_assigned()
    order by e."position" desc
    limit 1
  ) mine on true
  cross join lateral (
    select v.xid, v.position from (values (least(coalesce(latest.xid, '0'), pg_snapshot_xmax(pg_current_snapshot())), coalesce(latest.position, 0)), (mine.xid, mine.position)) v (xid, position)
    where v.xid is not null
    order by v.xid desc, v.position desc
    limit 1
  ) start
  on conflict ("name") do update set "types" = excluded."types", "updated_at" = now()
  returning "cursor_position"
$$;

create or replace function "better_supabase"."outbox_has_work"()
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."outbox_consumers" c
    where (c."retry_at" is null or c."retry_at" <= now())
      and exists (select 1 from "better_supabase"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position"))
  )
$$;

-- Deletes a consumer and its cursor, so purge_outbox no longer waits for it.
create or replace function "better_supabase"."outbox_unregister"(consumer text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  delete from "better_supabase"."outbox_consumers" k where k."name" = consumer;
  return found;
end;
$$;

-- Leases the consumer to owner and returns its next events after the
-- cursor. Events of transactions still running are held back, and
-- events sort by (xid, position), so a transaction that commits late sorts
-- after the cursor and is never skipped. When no event matches the consumer's types,
-- the cursor moves past the settled events it scanned. After a failure
-- (outbox_fail) the consumer waits until retry_at, then claims one event at
-- a time, so the next failure belongs to that event.
create or replace function "better_supabase"."outbox_claim"(consumer text, owner text, max_events integer default 100, lease interval default '1 minute')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "better_supabase"."outbox_consumers";
  events jsonb;
  v_xmin xid8 := pg_snapshot_xmin(pg_current_snapshot());
begin
  update "better_supabase"."outbox_consumers" k
  set "lease_owner" = owner, "lease_expires_at" = now() + lease, "updated_at" = now()
  where k."name" = consumer
    and (k."lease_expires_at" is null or k."lease_expires_at" < now() or k."lease_owner" = owner)
    and (k."retry_at" is null or k."retry_at" <= now())
  returning k.* into c;
  if not found then
    if not exists (select 1 from "better_supabase"."outbox_consumers" k where k."name" = consumer) then
      raise exception 'Unknown outbox consumer %', consumer using errcode = 'P0002', hint = 'OUTBOX_UNKNOWN_CONSUMER';
    end if;
    return '[]';
  end if;
  select jsonb_agg(x.event order by x.n) into events
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, row_number() over (order by e."xid", e."position") as n
    from "better_supabase"."outbox_events" e
    where (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
      and e."xid" < v_xmin
      and (c."types" is null or exists (
        select 1 from unnest(c."types") p
        where p = '*' or p = e."type"
          or (right(p, 2) = '.*' and starts_with(e."type", left(p, -1)))
          or (left(p, 2) = '*.' and right(e."type", length(p) - 1) = substr(p, 2))
      ))
    order by e."xid", e."position"
    limit case when c."attempts" > 0 then 1 else max_events end
  ) x;
  if events is null then
    update "better_supabase"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "better_supabase"."outbox_events" e
      where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin
      order by e."xid" desc, e."position" desc
      limit 1
    )
    where k."name" = consumer
      and exists (select 1 from "better_supabase"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin);
  end if;
  return coalesce(events, '[]');
end;
$$;

-- Moves the cursor to the event at position upto (when given), clears the
-- failure count and releases the lease. False when owner no longer holds it.
create or replace function "better_supabase"."outbox_ack"(consumer text, owner text, upto bigint default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  update "better_supabase"."outbox_consumers" k
  set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "better_supabase"."outbox_events" e where e."position" = upto
    ),
    "attempts" = 0, "last_error" = null, "retry_at" = null,
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
    and upto is not null
    and exists (select 1 from "better_supabase"."outbox_events" e where e."position" = upto and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
  if found then
    return true;
  end if;
  update "better_supabase"."outbox_consumers" k
  set "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner;
  return found;
end;
$$;

-- Records a failed claim and releases the lease. The consumer waits
-- 2^attempts seconds (at most max_backoff) before its next claim. When the
-- claim held the one event at position failed and the consumer has failed
-- max_attempts times, the event goes to the dead letters and the cursor
-- moves past it. Returns 'retrying', 'dead', or null when owner no longer
-- holds the lease.
create or replace function "better_supabase"."outbox_fail"(
  consumer text,
  owner text,
  failed bigint default null,
  error text default null,
  max_attempts integer default 10,
  max_backoff interval default '10 minutes'
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "better_supabase"."outbox_consumers";
begin
  update "better_supabase"."outbox_consumers" k
  set "attempts" = k."attempts" + 1, "last_error" = left(error, 4000),
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
  returning k.* into c;
  if not found then
    return null;
  end if;
  if failed is not null and c."attempts" >= greatest(coalesce(max_attempts, 10), 1) then
    insert into "better_supabase"."outbox_dead_letters" ("consumer", "position", "event_id", "type", "event", "attempts", "error")
    select consumer, e."position", e."id"::text, e."type", jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ), c."attempts", c."last_error"
    from "better_supabase"."outbox_events" e
    where e."position" = failed and (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
    on conflict do nothing;
    update "better_supabase"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
        select e."xid", e."position" from "better_supabase"."outbox_events" e where e."position" = failed
      ),
      "attempts" = 0, "retry_at" = null
    where k."name" = consumer
      and exists (select 1 from "better_supabase"."outbox_events" e where e."position" = failed and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
    if found then
      return 'dead';
    end if;
  end if;
  update "better_supabase"."outbox_consumers" k
  set "retry_at" = now() + least(
    coalesce(max_backoff, '10 minutes'),
    interval '1 second' * power(2, least(c."attempts", 20))
  )
  where k."name" = consumer;
  return 'retrying';
end;
$$;

-- A consumer's dead letters, newest first, with keyset paging (B5).

create or replace function "better_supabase"."outbox_dead_letters"(
  consumer text,
  max_rows integer default 100,
  before timestamptz default null,
  before_position bigint default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'consumer', x."consumer",
    'position', x."position",
    'event', x."event",
    'attempts', x."attempts",
    'error', x."error",
    'dead_at', x."dead_at"
  ) order by x."dead_at" desc, x."position" desc), '[]')
  from (
    select * from "better_supabase"."outbox_dead_letters" d
    where d."consumer" = outbox_dead_letters.consumer
      and (
        outbox_dead_letters.before is null
        or (d."dead_at", d."position") < (outbox_dead_letters.before, coalesce(outbox_dead_letters.before_position, 9223372036854775807))
      )
    order by d."dead_at" desc, d."position" desc
    limit least(greatest(coalesce(max_rows, 100), 1), 1000)
  ) x
$$;


-- Replays a dead-lettered event once by re-emitting its payload and deleting the dead letter (B5).
create or replace function "better_supabase"."outbox_replay_dead_letter"(consumer text, dead_position bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."outbox_dead_letters"%rowtype;
  v_ev jsonb;
begin
  delete from "better_supabase"."outbox_dead_letters" d
    where d."consumer" = outbox_replay_dead_letter.consumer
      and d."position" = outbox_replay_dead_letter.dead_position
    returning * into v_row;
  if not found then
    return false;
  end if;
  v_ev := v_row."event";
  insert into "better_supabase"."outbox_events" ("type", "payload", "subject")
  values (
    coalesce(v_ev ->> 'type', 'replayed.event'),
    coalesce(v_ev -> 'data', v_ev -> 'payload', '{}'::jsonb), v_ev ->> 'subject'
  );
  return true;
end;
$$;

-- Kept events, by subject and type, oldest first.
create or replace function "better_supabase"."outbox_history"(subject text default null, event_type text default null, after bigint default 0, max_events integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.event order by x.position), '[]')
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, e."position" as position
    from "better_supabase"."outbox_events" e
    where e."position" > "outbox_history".after
      and ("outbox_history".subject is null or e."subject" = "outbox_history".subject)
      and ("outbox_history".event_type is null or e."type" = "outbox_history".event_type)
    order by e."position"
    limit "outbox_history".max_events
  ) x
$$;

-- Deletes up to batch events older than older_than that every consumer has
-- passed, and returns how many, along with dead letters older than
-- older_than. With ignore_idle, a consumer that hasn't claimed for that long
-- no longer holds events back. Run it until it returns less than batch.
-- A null older_than or batch takes its default.
create or replace function "better_supabase"."purge_outbox"(older_than interval default '30 days', batch integer default 10000, ignore_idle interval default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_purged integer;
begin
  with active as (
    select k."cursor_xid", k."cursor_position" from "better_supabase"."outbox_consumers" k
    where ignore_idle is null or k."updated_at" >= now() - ignore_idle
  ),
  letters as (
    delete from "better_supabase"."outbox_dead_letters" x
    where (x."dead_at" < now() - least(coalesce(older_than, '30 days'::interval), "better_supabase"."retention_floor"('outbox'))
      and x."dead_at" < now() - coalesce("better_supabase"."retention_for_memo"('outbox', (null)::text), coalesce(older_than, '30 days'::interval))
      and not "better_supabase"."is_held_memo"('outbox', (null)::text))
  ),
  gone as (
    delete from "better_supabase"."outbox_events" e
    where e."id" in (
      select d."id" from "better_supabase"."outbox_events" d
      where (d."created_at" < now() - least(coalesce(older_than, '30 days'::interval), "better_supabase"."retention_floor"('outbox'))
      and d."created_at" < now() - coalesce("better_supabase"."retention_for_memo"('outbox', (d."tenant_id")::text), coalesce(older_than, '30 days'::interval))
      and not "better_supabase"."is_held_memo"('outbox', (d."tenant_id")::text))
        and (
          not exists (select 1 from active)
          or (d."xid", d."position") <= (
            select a."cursor_xid", a."cursor_position" from active a
            order by a."cursor_xid", a."cursor_position"
            limit 1
          )
        )
      order by d."created_at"
      limit coalesce(batch, 10000)
    )
    returning 1
  )
  select count(*)::integer into v_purged from gone;
  return v_purged;
end;
$$;
revoke execute on function "better_supabase"."outbox_register"(text, text[], boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_register"(text, text[], boolean) to service_role;
revoke execute on function "better_supabase"."outbox_unregister"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_unregister"(text) to service_role;
revoke execute on function "better_supabase"."outbox_claim"(text, text, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_claim"(text, text, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_ack"(text, text, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_ack"(text, text, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_fail"(text, text, bigint, text, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_fail"(text, text, bigint, text, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_dead_letters"(text, integer, timestamptz, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_dead_letters"(text, integer, timestamptz, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_replay_dead_letter"(text, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_replay_dead_letter"(text, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_history"(text, text, bigint, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_history"(text, text, bigint, integer) to service_role;
revoke execute on function "better_supabase"."purge_outbox"(interval, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."purge_outbox"(interval, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_has_work"() from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_has_work"() to service_role;

-- A row trigger that emits <prefix>.created, .updated and .deleted with the
-- row as payload. prefix defaults to the table name.
create or replace function "better_supabase"."outbox_row_event"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  row_data jsonb := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  prefix text := coalesce(nullif(tg_argv[0], ''), tg_table_name);
  tenant_column text := nullif(tg_argv[1], '');
begin
  perform "better_supabase"."emit_event"(
    prefix || '.' || case tg_op when 'INSERT' then 'created' when 'UPDATE' then 'updated' else 'deleted' end,
    jsonb_build_object('table', tg_table_schema || '.' || tg_table_name, 'row', row_data),
    tg_table_name || '/' || coalesce(row_data ->> 'id', ''),
    case when tenant_column is null then null else row_data ->> tenant_column end,
    null,
    'better-supabase/track_events'
  );
  return null;
end;
$$;
revoke execute on function "better_supabase"."outbox_row_event"() from public, anon, authenticated;

create or replace function "better_supabase"."track_events"(target regclass, type_prefix text default null, tenant_column text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  execute format('drop trigger if exists "bsb_outbox_events" on %s', target);
  execute format('drop trigger if exists "bsb_outbox_events_update" on %s', target);
  execute format(
    'create trigger "bsb_outbox_events" after insert or delete on %s for each row execute function "better_supabase"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
  -- jsonb, not the row: a row comparison fails on columns without equality (json).
  execute format(
    'create trigger "bsb_outbox_events_update" after update on %s for each row when (to_jsonb(old) is distinct from to_jsonb(new)) execute function "better_supabase"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
end;
$$;
revoke execute on function "better_supabase"."track_events"(regclass, text, text) from public, anon, authenticated;
-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function "better_supabase"."outbox_notify"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', '{"kind":"outbox"}');
  end if;
  return null;
end;
$$;
revoke all on function "better_supabase"."outbox_notify"() from public;
create or replace trigger bsb_notify_work
  after insert on "better_supabase"."outbox_events"
  referencing new table as new_rows
  for each statement execute function "better_supabase"."outbox_notify"();

create trigger bsb_updated_at before update on "better_supabase"."outbox_consumers"
  for each row
  execute function better_supabase.set_updated_at('updated_at');
create trigger bsb_updated_at before update on "better_supabase"."outbox_consumer_tenants"
  for each row
  execute function better_supabase.set_updated_at('updated_at');

-- What outbox declares to the functions every block shares: the tables
-- that exports, restores and the purge read, and the key per operation.
create or replace function better_supabase."block_manifest_outbox"()
returns jsonb
language sql
immutable
set search_path = ''
as $$
  select '{"block":"outbox","level":0,"tables":[
  {"name":"better_supabase.outbox_events","table":"\"better_supabase\".\"outbox_events\"","tenant":"tenant_id","restore":false},
  {"name":"better_supabase.outbox_consumer_tenants","table":"\"better_supabase\".\"outbox_consumer_tenants\"","tenant":"tenant_id","restore":false}
]}'::jsonb
$$;
revoke execute on function better_supabase."block_manifest_outbox"() from public, anon, authenticated;
grant execute on function better_supabase."block_manifest_outbox"() to service_role;

-- ==== with every module: data supabase/better-supabase-data/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block-data outbox
-- @bsb-hash sha256:48483668b4b2e5dee5403e6e5f9284ce6c062d512935d241cefd877d78a0f91d
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('outbox', 8, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== schema app_private: schema supabase/schemas/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block outbox@8 managed
-- @bsb-hash sha256:93d4f85f30d47cf48a92bea0d09b2fd4d78e8a4c71e0c90cbf326b04a761731a
-- Events written in the same transaction as the change, read by named consumers with their own cursor and lease, kept for history and relayed as CloudEvents.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create schema if not exists "app_private";
grant usage on schema "app_private" to anon, authenticated, service_role;
alter default privileges for role postgres in schema "app_private" revoke all on tables from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on sequences from public, anon, authenticated;
alter default privileges for role postgres in schema "app_private" revoke all on functions from public, anon, authenticated;
create table "app_private"."outbox_events" (
  "id" uuid primary key default gen_random_uuid(),
  "position" bigint generated always as identity unique,
  "type" text not null,
  "source" text,
  "subject" text,
  "tenant_id" uuid,
  "key" text,
  "payload" jsonb not null default '{}',
  "actor_id" uuid,
  "traceparent" text,
  "tracestate" text,
  "schema_version" integer,
  "causation_id" text,
  "correlation_id" text,
  "created_at" timestamptz not null default now(),
  "xid" xid8 not null default pg_current_xact_id()
);
create unique index outbox_events_key_idx on "app_private"."outbox_events" ("key", "tenant_id") nulls not distinct where "key" is not null;
create index outbox_events_subject_idx on "app_private"."outbox_events" ("subject", "position");
create index outbox_events_type_idx on "app_private"."outbox_events" ("type", "position");
create index outbox_events_created_idx on "app_private"."outbox_events" ("created_at");
create index outbox_events_xid_idx on "app_private"."outbox_events" ("xid", "position");
create or replace function "app_private"."outbox_stamp_xid"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new."xid" := pg_current_xact_id();
  else
    new."xid" := old."xid";
  end if;
  return new;
end;
$$;
revoke execute on function "app_private"."outbox_stamp_xid"() from public, anon, authenticated;
create trigger "bsb_outbox_stamp_xid" before insert or update of "xid" on "app_private"."outbox_events"
for each row execute function "app_private"."outbox_stamp_xid"();
alter table "app_private"."outbox_events" enable row level security;
revoke all on "app_private"."outbox_events" from public, anon, authenticated;
grant all on "app_private"."outbox_events" to service_role;

create table "app_private"."outbox_consumers" (
  "name" text primary key,
  -- The last event passed, ordered by (transaction id, position). Without
  -- the xid column, cursor_xid stays 0 and the position alone orders.
  "cursor_xid" xid8 not null default '0',
  "cursor_position" bigint not null default 0,
  -- Type patterns ('organization.*', 'invoice.paid'); null takes every event.
  "types" text[],
  "lease_owner" text,
  "lease_expires_at" timestamptz,
  -- Failed claims in a row since the cursor last moved, and when to try again.
  "attempts" integer not null default 0,
  "last_error" text,
  "retry_at" timestamptz,
  "updated_at" timestamptz not null default now()
);
alter table "app_private"."outbox_consumers" enable row level security;
revoke all on "app_private"."outbox_consumers" from public, anon, authenticated;
grant all on "app_private"."outbox_consumers" to service_role;

-- Events a consumer skipped after max_attempts failures, with a copy of the
-- event, so one bad event can't stop the consumer.
create table "app_private"."outbox_dead_letters" (
  "consumer" text not null references "app_private"."outbox_consumers" ("name") on delete cascade,
  "position" bigint not null,
  "event_id" text not null,
  "type" text not null,
  "event" jsonb not null,
  "attempts" integer not null,
  "error" text,
  "dead_at" timestamptz not null default now(),
  primary key ("consumer", "position")
);
create index outbox_dead_letters_dead_at_idx on "app_private"."outbox_dead_letters" ("dead_at");
alter table "app_private"."outbox_dead_letters" enable row level security;
revoke all on "app_private"."outbox_dead_letters" from public, anon, authenticated;
grant all on "app_private"."outbox_dead_letters" to service_role;
create table "app_private"."outbox_consumer_tenants" (
  consumer text not null,
  "tenant_id" text not null,
  attempts integer not null default 0,
  retry_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (consumer, "tenant_id")
);
create index outbox_consumer_tenants_tenant_idx on "app_private"."outbox_consumer_tenants" ("tenant_id");
alter table "app_private"."outbox_consumer_tenants" enable row level security;
revoke all on "app_private"."outbox_consumer_tenants" from public, anon, authenticated;
grant all on "app_private"."outbox_consumer_tenants" to service_role;
create table "app_private"."outbox_keys" (
  event_key text primary key,
  created_at timestamptz not null default now()
);
create index outbox_keys_created_at_idx on "app_private"."outbox_keys" (created_at);
alter table "app_private"."outbox_keys" enable row level security;
revoke all on "app_private"."outbox_keys" from public, anon, authenticated;
grant all on "app_private"."outbox_keys" to service_role;


-- create or replace can't change the return type or the arguments of an
-- earlier install.

-- Appends an event in the caller's transaction, so it exists only if the
-- transaction commits, and returns its id. A repeated key (per tenant)
-- returns the first event's id. The payload is at most 65536 bytes as JSON.
-- traceparent and tracestate (W3C Trace Context) default to the request
-- headers PostgREST exposes; a malformed traceparent is dropped, not refused.
-- causation_id is the id of the event that caused this one and correlation_id
-- the id of the chain both belong to. They default to the transaction settings
-- better_supabase.causation_id and better_supabase.correlation_id, then, for the
-- service role only, to the request headers x-bsb-causation-id and
-- x-bsb-correlation-id. Without a correlation_id an event joins its
-- cause's chain. schema_version is null for version 1 of the event's schema.
create or replace function "app_private"."emit_event"(
  event_type text,
  payload jsonb default '{}',
  subject text default null,
  tenant text default null,
  key text default null,
  source text default null,
  traceparent text default null,
  tracestate text default null,
  schema_version integer default null,
  causation_id text default null,
  correlation_id text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  found_id text;
  v_run uuid := better_supabase.import_run();
  v_mode text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_traceparent text := left(coalesce(traceparent, v_headers ->> 'traceparent'), 55);
  v_tracestate text := coalesce(tracestate, case when traceparent is null then v_headers ->> 'tracestate' end);
  v_service boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin');
  v_causation text := left(coalesce(
    nullif(btrim(causation_id), ''),
    nullif(current_setting('better_supabase.causation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-causation-id'), '') end
  ), 200);
  v_correlation text := left(coalesce(
    nullif(btrim(correlation_id), ''),
    nullif(current_setting('better_supabase.correlation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-correlation-id'), '') end
  ), 200);
begin
  if event_type is null or btrim(event_type) = '' then
    raise exception 'An event needs a type' using errcode = '22023', hint = 'OUTBOX_TYPE_REQUIRED';
  end if;
  if octet_length(coalesce(payload, '{}')::text) > 65536 then
    raise exception 'An event payload is at most 65536 bytes; store the data and send its id' using errcode = '22023', hint = 'OUTBOX_PAYLOAD_TOO_LARGE';
  end if;
  -- Version 00 has four fields; a later version's extra fields are cut off.
  if v_traceparent is null
    or v_traceparent !~ '^[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}$'
    or left(v_traceparent, 2) = 'ff'
    or substr(v_traceparent, 4, 32) = repeat('0', 32)
    or substr(v_traceparent, 37, 16) = repeat('0', 16) then
    v_traceparent := null;
    v_tracestate := null;
  end if;
  if octet_length(v_tracestate) > 512 then
    v_tracestate := null;
  end if;
  -- In import mode (ADR 0141) the run's imports.events policy decides: the
  -- event type's own entry, then the default, then skip.
  if v_run is not null then
    v_mode := coalesce(
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> event_type,
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> 'default',
      'skip'
    );
    if v_mode = 'skip' then
      return null;
    elsif v_mode = 'tag' then
      payload := coalesce(payload, '{}'::jsonb) || jsonb_build_object('importRunId', v_run);
    end if;
  end if;
  if key is not null then
    select e."id"::text into found_id from "app_private"."outbox_events" e
    where e."key" = key and (e."tenant_id" = tenant::uuid or (e."tenant_id" is null and tenant::uuid is null));
    if found_id is not null then
      return found_id;
    end if;
  end if;
  if v_correlation is null and v_causation is not null then
    select coalesce(e."correlation_id", e."id"::text) into v_correlation from "app_private"."outbox_events" e
    where e."id" = better_supabase.try_column_type(v_causation, (null::"app_private"."outbox_events")."id");
  end if;
  insert into "app_private"."outbox_events" ("type", "payload", "source", "subject", "tenant_id", "key", "actor_id", "traceparent", "tracestate", "schema_version", "causation_id", "correlation_id")
  values (event_type, coalesce(payload, '{}'), source, coalesce(subject, payload ->> 'subject'), tenant::uuid, key, auth.uid(), v_traceparent, v_tracestate, schema_version, v_causation, v_correlation)
  on conflict do nothing
  returning "id"::text into found_id;
  if found_id is null then
    -- Another transaction emitted the same key first.
    select e."id"::text into found_id from "app_private"."outbox_events" e
    where e."key" = key and (e."tenant_id" = tenant::uuid or (e."tenant_id" is null and tenant::uuid is null));
  end if;
  return found_id;
end;
$$;
revoke execute on function "app_private"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) from public, anon, authenticated;
grant execute on function "app_private"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) to service_role;

-- Registers a consumer. A new one starts after the latest event, or at the
-- first with from_start. Registering again changes only its types. The start
-- never passes the snapshot's xmax: an event stamped with a transaction id the
-- database has not reached (rows restored from another database) would
-- otherwise hide every new event until the counter caught up. It never starts
-- before the caller's own events either: their id passes xmax while an older
-- transaction is open.
create or replace function "app_private"."outbox_register"(consumer text, types text[] default null, from_start boolean default false)
returns bigint
language sql
security definer
set search_path = ''
as $$
  insert into "app_private"."outbox_consumers" ("name", "cursor_xid", "cursor_position", "types")
  select consumer, start.xid, start.position, types
  from (select 1) one
  left join lateral (
    select e."xid" as xid, e."position" as position from "app_private"."outbox_events" e
    where not from_start
    order by e."xid" desc, e."position" desc
    limit 1
  ) latest on true
  left join lateral (
    select e."xid" as xid, e."position" as position from "app_private"."outbox_events" e
    where not from_start and e."xid" = pg_current_xact_id_if_assigned()
    order by e."position" desc
    limit 1
  ) mine on true
  cross join lateral (
    select v.xid, v.position from (values (least(coalesce(latest.xid, '0'), pg_snapshot_xmax(pg_current_snapshot())), coalesce(latest.position, 0)), (mine.xid, mine.position)) v (xid, position)
    where v.xid is not null
    order by v.xid desc, v.position desc
    limit 1
  ) start
  on conflict ("name") do update set "types" = excluded."types", "updated_at" = now()
  returning "cursor_position"
$$;

create or replace function "app_private"."outbox_has_work"()
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from "app_private"."outbox_consumers" c
    where (c."retry_at" is null or c."retry_at" <= now())
      and exists (select 1 from "app_private"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position"))
  )
$$;

-- Deletes a consumer and its cursor, so purge_outbox no longer waits for it.
create or replace function "app_private"."outbox_unregister"(consumer text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  delete from "app_private"."outbox_consumers" k where k."name" = consumer;
  return found;
end;
$$;

-- Leases the consumer to owner and returns its next events after the
-- cursor. Events of transactions still running are held back, and
-- events sort by (xid, position), so a transaction that commits late sorts
-- after the cursor and is never skipped. When no event matches the consumer's types,
-- the cursor moves past the settled events it scanned. After a failure
-- (outbox_fail) the consumer waits until retry_at, then claims one event at
-- a time, so the next failure belongs to that event.
create or replace function "app_private"."outbox_claim"(consumer text, owner text, max_events integer default 100, lease interval default '1 minute')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "app_private"."outbox_consumers";
  events jsonb;
  v_xmin xid8 := pg_snapshot_xmin(pg_current_snapshot());
begin
  update "app_private"."outbox_consumers" k
  set "lease_owner" = owner, "lease_expires_at" = now() + lease, "updated_at" = now()
  where k."name" = consumer
    and (k."lease_expires_at" is null or k."lease_expires_at" < now() or k."lease_owner" = owner)
    and (k."retry_at" is null or k."retry_at" <= now())
  returning k.* into c;
  if not found then
    if not exists (select 1 from "app_private"."outbox_consumers" k where k."name" = consumer) then
      raise exception 'Unknown outbox consumer %', consumer using errcode = 'P0002', hint = 'OUTBOX_UNKNOWN_CONSUMER';
    end if;
    return '[]';
  end if;
  select jsonb_agg(x.event order by x.n) into events
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, row_number() over (order by e."xid", e."position") as n
    from "app_private"."outbox_events" e
    where (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
      and e."xid" < v_xmin
      and (c."types" is null or exists (
        select 1 from unnest(c."types") p
        where p = '*' or p = e."type"
          or (right(p, 2) = '.*' and starts_with(e."type", left(p, -1)))
          or (left(p, 2) = '*.' and right(e."type", length(p) - 1) = substr(p, 2))
      ))
    order by e."xid", e."position"
    limit case when c."attempts" > 0 then 1 else max_events end
  ) x;
  if events is null then
    update "app_private"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "app_private"."outbox_events" e
      where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin
      order by e."xid" desc, e."position" desc
      limit 1
    )
    where k."name" = consumer
      and exists (select 1 from "app_private"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin);
  end if;
  return coalesce(events, '[]');
end;
$$;

-- Moves the cursor to the event at position upto (when given), clears the
-- failure count and releases the lease. False when owner no longer holds it.
create or replace function "app_private"."outbox_ack"(consumer text, owner text, upto bigint default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  update "app_private"."outbox_consumers" k
  set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "app_private"."outbox_events" e where e."position" = upto
    ),
    "attempts" = 0, "last_error" = null, "retry_at" = null,
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
    and upto is not null
    and exists (select 1 from "app_private"."outbox_events" e where e."position" = upto and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
  if found then
    return true;
  end if;
  update "app_private"."outbox_consumers" k
  set "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner;
  return found;
end;
$$;

-- Records a failed claim and releases the lease. The consumer waits
-- 2^attempts seconds (at most max_backoff) before its next claim. When the
-- claim held the one event at position failed and the consumer has failed
-- max_attempts times, the event goes to the dead letters and the cursor
-- moves past it. Returns 'retrying', 'dead', or null when owner no longer
-- holds the lease.
create or replace function "app_private"."outbox_fail"(
  consumer text,
  owner text,
  failed bigint default null,
  error text default null,
  max_attempts integer default 10,
  max_backoff interval default '10 minutes'
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "app_private"."outbox_consumers";
begin
  update "app_private"."outbox_consumers" k
  set "attempts" = k."attempts" + 1, "last_error" = left(error, 4000),
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
  returning k.* into c;
  if not found then
    return null;
  end if;
  if failed is not null and c."attempts" >= greatest(coalesce(max_attempts, 10), 1) then
    insert into "app_private"."outbox_dead_letters" ("consumer", "position", "event_id", "type", "event", "attempts", "error")
    select consumer, e."position", e."id"::text, e."type", jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ), c."attempts", c."last_error"
    from "app_private"."outbox_events" e
    where e."position" = failed and (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
    on conflict do nothing;
    update "app_private"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
        select e."xid", e."position" from "app_private"."outbox_events" e where e."position" = failed
      ),
      "attempts" = 0, "retry_at" = null
    where k."name" = consumer
      and exists (select 1 from "app_private"."outbox_events" e where e."position" = failed and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
    if found then
      return 'dead';
    end if;
  end if;
  update "app_private"."outbox_consumers" k
  set "retry_at" = now() + least(
    coalesce(max_backoff, '10 minutes'),
    interval '1 second' * power(2, least(c."attempts", 20))
  )
  where k."name" = consumer;
  return 'retrying';
end;
$$;

-- A consumer's dead letters, newest first, with keyset paging (B5).

create or replace function "app_private"."outbox_dead_letters"(
  consumer text,
  max_rows integer default 100,
  before timestamptz default null,
  before_position bigint default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'consumer', x."consumer",
    'position', x."position",
    'event', x."event",
    'attempts', x."attempts",
    'error', x."error",
    'dead_at', x."dead_at"
  ) order by x."dead_at" desc, x."position" desc), '[]')
  from (
    select * from "app_private"."outbox_dead_letters" d
    where d."consumer" = outbox_dead_letters.consumer
      and (
        outbox_dead_letters.before is null
        or (d."dead_at", d."position") < (outbox_dead_letters.before, coalesce(outbox_dead_letters.before_position, 9223372036854775807))
      )
    order by d."dead_at" desc, d."position" desc
    limit least(greatest(coalesce(max_rows, 100), 1), 1000)
  ) x
$$;


-- Replays a dead-lettered event once by re-emitting its payload and deleting the dead letter (B5).
create or replace function "app_private"."outbox_replay_dead_letter"(consumer text, dead_position bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "app_private"."outbox_dead_letters"%rowtype;
  v_ev jsonb;
begin
  delete from "app_private"."outbox_dead_letters" d
    where d."consumer" = outbox_replay_dead_letter.consumer
      and d."position" = outbox_replay_dead_letter.dead_position
    returning * into v_row;
  if not found then
    return false;
  end if;
  v_ev := v_row."event";
  insert into "app_private"."outbox_events" ("type", "payload", "subject")
  values (
    coalesce(v_ev ->> 'type', 'replayed.event'),
    coalesce(v_ev -> 'data', v_ev -> 'payload', '{}'::jsonb), v_ev ->> 'subject'
  );
  return true;
end;
$$;

-- Kept events, by subject and type, oldest first.
create or replace function "app_private"."outbox_history"(subject text default null, event_type text default null, after bigint default 0, max_events integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.event order by x.position), '[]')
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, e."position" as position
    from "app_private"."outbox_events" e
    where e."position" > "outbox_history".after
      and ("outbox_history".subject is null or e."subject" = "outbox_history".subject)
      and ("outbox_history".event_type is null or e."type" = "outbox_history".event_type)
    order by e."position"
    limit "outbox_history".max_events
  ) x
$$;

-- Deletes up to batch events older than older_than that every consumer has
-- passed, and returns how many, along with dead letters older than
-- older_than. With ignore_idle, a consumer that hasn't claimed for that long
-- no longer holds events back. Run it until it returns less than batch.
-- A null older_than or batch takes its default.
create or replace function "app_private"."purge_outbox"(older_than interval default '30 days', batch integer default 10000, ignore_idle interval default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_purged integer;
begin
  with active as (
    select k."cursor_xid", k."cursor_position" from "app_private"."outbox_consumers" k
    where ignore_idle is null or k."updated_at" >= now() - ignore_idle
  ),
  letters as (
    delete from "app_private"."outbox_dead_letters" x
    where x."dead_at" < now() - coalesce(older_than, '30 days'::interval)
  ),
  gone as (
    delete from "app_private"."outbox_events" e
    where e."id" in (
      select d."id" from "app_private"."outbox_events" d
      where d."created_at" < now() - coalesce(older_than, '30 days'::interval)
        and (
          not exists (select 1 from active)
          or (d."xid", d."position") <= (
            select a."cursor_xid", a."cursor_position" from active a
            order by a."cursor_xid", a."cursor_position"
            limit 1
          )
        )
      order by d."created_at"
      limit coalesce(batch, 10000)
    )
    returning 1
  )
  select count(*)::integer into v_purged from gone;
  return v_purged;
end;
$$;
revoke execute on function "app_private"."outbox_register"(text, text[], boolean) from public, anon, authenticated;
grant execute on function "app_private"."outbox_register"(text, text[], boolean) to service_role;
revoke execute on function "app_private"."outbox_unregister"(text) from public, anon, authenticated;
grant execute on function "app_private"."outbox_unregister"(text) to service_role;
revoke execute on function "app_private"."outbox_claim"(text, text, integer, interval) from public, anon, authenticated;
grant execute on function "app_private"."outbox_claim"(text, text, integer, interval) to service_role;
revoke execute on function "app_private"."outbox_ack"(text, text, bigint) from public, anon, authenticated;
grant execute on function "app_private"."outbox_ack"(text, text, bigint) to service_role;
revoke execute on function "app_private"."outbox_fail"(text, text, bigint, text, integer, interval) from public, anon, authenticated;
grant execute on function "app_private"."outbox_fail"(text, text, bigint, text, integer, interval) to service_role;
revoke execute on function "app_private"."outbox_dead_letters"(text, integer, timestamptz, bigint) from public, anon, authenticated;
grant execute on function "app_private"."outbox_dead_letters"(text, integer, timestamptz, bigint) to service_role;
revoke execute on function "app_private"."outbox_replay_dead_letter"(text, bigint) from public, anon, authenticated;
grant execute on function "app_private"."outbox_replay_dead_letter"(text, bigint) to service_role;
revoke execute on function "app_private"."outbox_history"(text, text, bigint, integer) from public, anon, authenticated;
grant execute on function "app_private"."outbox_history"(text, text, bigint, integer) to service_role;
revoke execute on function "app_private"."purge_outbox"(interval, integer, interval) from public, anon, authenticated;
grant execute on function "app_private"."purge_outbox"(interval, integer, interval) to service_role;
revoke execute on function "app_private"."outbox_has_work"() from public, anon, authenticated;
grant execute on function "app_private"."outbox_has_work"() to service_role;

-- A row trigger that emits <prefix>.created, .updated and .deleted with the
-- row as payload. prefix defaults to the table name.
create or replace function "app_private"."outbox_row_event"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  row_data jsonb := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  prefix text := coalesce(nullif(tg_argv[0], ''), tg_table_name);
  tenant_column text := nullif(tg_argv[1], '');
begin
  perform "app_private"."emit_event"(
    prefix || '.' || case tg_op when 'INSERT' then 'created' when 'UPDATE' then 'updated' else 'deleted' end,
    jsonb_build_object('table', tg_table_schema || '.' || tg_table_name, 'row', row_data),
    tg_table_name || '/' || coalesce(row_data ->> 'id', ''),
    case when tenant_column is null then null else row_data ->> tenant_column end,
    null,
    'better-supabase/track_events'
  );
  return null;
end;
$$;
revoke execute on function "app_private"."outbox_row_event"() from public, anon, authenticated;

create or replace function "app_private"."track_events"(target regclass, type_prefix text default null, tenant_column text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  execute format('drop trigger if exists "bsb_outbox_events" on %s', target);
  execute format('drop trigger if exists "bsb_outbox_events_update" on %s', target);
  execute format(
    'create trigger "bsb_outbox_events" after insert or delete on %s for each row execute function "app_private"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
  -- jsonb, not the row: a row comparison fails on columns without equality (json).
  execute format(
    'create trigger "bsb_outbox_events_update" after update on %s for each row when (to_jsonb(old) is distinct from to_jsonb(new)) execute function "app_private"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
end;
$$;
revoke execute on function "app_private"."track_events"(regclass, text, text) from public, anon, authenticated;
-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function "app_private"."outbox_notify"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', '{"kind":"outbox"}');
  end if;
  return null;
end;
$$;
revoke all on function "app_private"."outbox_notify"() from public;
create or replace trigger bsb_notify_work
  after insert on "app_private"."outbox_events"
  referencing new table as new_rows
  for each statement execute function "app_private"."outbox_notify"();

-- ==== schema app_private: data supabase/better-supabase-data/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block-data outbox
-- @bsb-hash sha256:48483668b4b2e5dee5403e6e5f9284ce6c062d512935d241cefd877d78a0f91d
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('outbox', 8, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== api schema: schema supabase/schemas/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block outbox@8 managed
-- @bsb-hash sha256:178cb15e20868a3211a591171d34d4c42d6d600f213847ee433da557f903012f
-- Events written in the same transaction as the change, read by named consumers with their own cursor and lease, kept for history and relayed as CloudEvents.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."outbox_events" (
  "id" uuid primary key default gen_random_uuid(),
  "position" bigint generated always as identity unique,
  "type" text not null,
  "source" text,
  "subject" text,
  "tenant_id" uuid,
  "key" text,
  "payload" jsonb not null default '{}',
  "actor_id" uuid,
  "traceparent" text,
  "tracestate" text,
  "schema_version" integer,
  "causation_id" text,
  "correlation_id" text,
  "created_at" timestamptz not null default now(),
  "xid" xid8 not null default pg_current_xact_id()
);
create unique index outbox_events_key_idx on "better_supabase"."outbox_events" ("key", "tenant_id") nulls not distinct where "key" is not null;
create index outbox_events_subject_idx on "better_supabase"."outbox_events" ("subject", "position");
create index outbox_events_type_idx on "better_supabase"."outbox_events" ("type", "position");
create index outbox_events_created_idx on "better_supabase"."outbox_events" ("created_at");
create index outbox_events_xid_idx on "better_supabase"."outbox_events" ("xid", "position");
create or replace function "better_supabase"."outbox_stamp_xid"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new."xid" := pg_current_xact_id();
  else
    new."xid" := old."xid";
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."outbox_stamp_xid"() from public, anon, authenticated;
create trigger "bsb_outbox_stamp_xid" before insert or update of "xid" on "better_supabase"."outbox_events"
for each row execute function "better_supabase"."outbox_stamp_xid"();
alter table "better_supabase"."outbox_events" enable row level security;
revoke all on "better_supabase"."outbox_events" from public, anon, authenticated;
grant all on "better_supabase"."outbox_events" to service_role;

create table "better_supabase"."outbox_consumers" (
  "name" text primary key,
  -- The last event passed, ordered by (transaction id, position). Without
  -- the xid column, cursor_xid stays 0 and the position alone orders.
  "cursor_xid" xid8 not null default '0',
  "cursor_position" bigint not null default 0,
  -- Type patterns ('organization.*', 'invoice.paid'); null takes every event.
  "types" text[],
  "lease_owner" text,
  "lease_expires_at" timestamptz,
  -- Failed claims in a row since the cursor last moved, and when to try again.
  "attempts" integer not null default 0,
  "last_error" text,
  "retry_at" timestamptz,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."outbox_consumers" enable row level security;
revoke all on "better_supabase"."outbox_consumers" from public, anon, authenticated;
grant all on "better_supabase"."outbox_consumers" to service_role;

-- Events a consumer skipped after max_attempts failures, with a copy of the
-- event, so one bad event can't stop the consumer.
create table "better_supabase"."outbox_dead_letters" (
  "consumer" text not null references "better_supabase"."outbox_consumers" ("name") on delete cascade,
  "position" bigint not null,
  "event_id" text not null,
  "type" text not null,
  "event" jsonb not null,
  "attempts" integer not null,
  "error" text,
  "dead_at" timestamptz not null default now(),
  primary key ("consumer", "position")
);
create index outbox_dead_letters_dead_at_idx on "better_supabase"."outbox_dead_letters" ("dead_at");
alter table "better_supabase"."outbox_dead_letters" enable row level security;
revoke all on "better_supabase"."outbox_dead_letters" from public, anon, authenticated;
grant all on "better_supabase"."outbox_dead_letters" to service_role;
create table "better_supabase"."outbox_consumer_tenants" (
  consumer text not null,
  "tenant_id" text not null,
  attempts integer not null default 0,
  retry_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (consumer, "tenant_id")
);
create index outbox_consumer_tenants_tenant_idx on "better_supabase"."outbox_consumer_tenants" ("tenant_id");
alter table "better_supabase"."outbox_consumer_tenants" enable row level security;
revoke all on "better_supabase"."outbox_consumer_tenants" from public, anon, authenticated;
grant all on "better_supabase"."outbox_consumer_tenants" to service_role;
create table "better_supabase"."outbox_keys" (
  event_key text primary key,
  created_at timestamptz not null default now()
);
create index outbox_keys_created_at_idx on "better_supabase"."outbox_keys" (created_at);
alter table "better_supabase"."outbox_keys" enable row level security;
revoke all on "better_supabase"."outbox_keys" from public, anon, authenticated;
grant all on "better_supabase"."outbox_keys" to service_role;


-- create or replace can't change the return type or the arguments of an
-- earlier install.

-- Appends an event in the caller's transaction, so it exists only if the
-- transaction commits, and returns its id. A repeated key (per tenant)
-- returns the first event's id. The payload is at most 65536 bytes as JSON.
-- traceparent and tracestate (W3C Trace Context) default to the request
-- headers PostgREST exposes; a malformed traceparent is dropped, not refused.
-- causation_id is the id of the event that caused this one and correlation_id
-- the id of the chain both belong to. They default to the transaction settings
-- better_supabase.causation_id and better_supabase.correlation_id, then, for the
-- service role only, to the request headers x-bsb-causation-id and
-- x-bsb-correlation-id. Without a correlation_id an event joins its
-- cause's chain. schema_version is null for version 1 of the event's schema.
create or replace function "better_supabase"."emit_event"(
  event_type text,
  payload jsonb default '{}',
  subject text default null,
  tenant text default null,
  key text default null,
  source text default null,
  traceparent text default null,
  tracestate text default null,
  schema_version integer default null,
  causation_id text default null,
  correlation_id text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  found_id text;
  v_run uuid := better_supabase.import_run();
  v_mode text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_traceparent text := left(coalesce(traceparent, v_headers ->> 'traceparent'), 55);
  v_tracestate text := coalesce(tracestate, case when traceparent is null then v_headers ->> 'tracestate' end);
  v_service boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin');
  v_causation text := left(coalesce(
    nullif(btrim(causation_id), ''),
    nullif(current_setting('better_supabase.causation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-causation-id'), '') end
  ), 200);
  v_correlation text := left(coalesce(
    nullif(btrim(correlation_id), ''),
    nullif(current_setting('better_supabase.correlation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-correlation-id'), '') end
  ), 200);
begin
  if event_type is null or btrim(event_type) = '' then
    raise exception 'An event needs a type' using errcode = '22023', hint = 'OUTBOX_TYPE_REQUIRED';
  end if;
  if octet_length(coalesce(payload, '{}')::text) > 65536 then
    raise exception 'An event payload is at most 65536 bytes; store the data and send its id' using errcode = '22023', hint = 'OUTBOX_PAYLOAD_TOO_LARGE';
  end if;
  -- Version 00 has four fields; a later version's extra fields are cut off.
  if v_traceparent is null
    or v_traceparent !~ '^[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}$'
    or left(v_traceparent, 2) = 'ff'
    or substr(v_traceparent, 4, 32) = repeat('0', 32)
    or substr(v_traceparent, 37, 16) = repeat('0', 16) then
    v_traceparent := null;
    v_tracestate := null;
  end if;
  if octet_length(v_tracestate) > 512 then
    v_tracestate := null;
  end if;
  -- In import mode (ADR 0141) the run's imports.events policy decides: the
  -- event type's own entry, then the default, then skip.
  if v_run is not null then
    v_mode := coalesce(
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> event_type,
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> 'default',
      'skip'
    );
    if v_mode = 'skip' then
      return null;
    elsif v_mode = 'tag' then
      payload := coalesce(payload, '{}'::jsonb) || jsonb_build_object('importRunId', v_run);
    end if;
  end if;
  if key is not null then
    select e."id"::text into found_id from "better_supabase"."outbox_events" e
    where e."key" = key and (e."tenant_id" = tenant::uuid or (e."tenant_id" is null and tenant::uuid is null));
    if found_id is not null then
      return found_id;
    end if;
  end if;
  if v_correlation is null and v_causation is not null then
    select coalesce(e."correlation_id", e."id"::text) into v_correlation from "better_supabase"."outbox_events" e
    where e."id" = better_supabase.try_column_type(v_causation, (null::"better_supabase"."outbox_events")."id");
  end if;
  insert into "better_supabase"."outbox_events" ("type", "payload", "source", "subject", "tenant_id", "key", "actor_id", "traceparent", "tracestate", "schema_version", "causation_id", "correlation_id")
  values (event_type, coalesce(payload, '{}'), source, coalesce(subject, payload ->> 'subject'), tenant::uuid, key, auth.uid(), v_traceparent, v_tracestate, schema_version, v_causation, v_correlation)
  on conflict do nothing
  returning "id"::text into found_id;
  if found_id is null then
    -- Another transaction emitted the same key first.
    select e."id"::text into found_id from "better_supabase"."outbox_events" e
    where e."key" = key and (e."tenant_id" = tenant::uuid or (e."tenant_id" is null and tenant::uuid is null));
  end if;
  return found_id;
end;
$$;
revoke execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) to service_role;

-- Registers a consumer. A new one starts after the latest event, or at the
-- first with from_start. Registering again changes only its types. The start
-- never passes the snapshot's xmax: an event stamped with a transaction id the
-- database has not reached (rows restored from another database) would
-- otherwise hide every new event until the counter caught up. It never starts
-- before the caller's own events either: their id passes xmax while an older
-- transaction is open.
create or replace function "better_supabase"."outbox_register"(consumer text, types text[] default null, from_start boolean default false)
returns bigint
language sql
security definer
set search_path = ''
as $$
  insert into "better_supabase"."outbox_consumers" ("name", "cursor_xid", "cursor_position", "types")
  select consumer, start.xid, start.position, types
  from (select 1) one
  left join lateral (
    select e."xid" as xid, e."position" as position from "better_supabase"."outbox_events" e
    where not from_start
    order by e."xid" desc, e."position" desc
    limit 1
  ) latest on true
  left join lateral (
    select e."xid" as xid, e."position" as position from "better_supabase"."outbox_events" e
    where not from_start and e."xid" = pg_current_xact_id_if_assigned()
    order by e."position" desc
    limit 1
  ) mine on true
  cross join lateral (
    select v.xid, v.position from (values (least(coalesce(latest.xid, '0'), pg_snapshot_xmax(pg_current_snapshot())), coalesce(latest.position, 0)), (mine.xid, mine.position)) v (xid, position)
    where v.xid is not null
    order by v.xid desc, v.position desc
    limit 1
  ) start
  on conflict ("name") do update set "types" = excluded."types", "updated_at" = now()
  returning "cursor_position"
$$;

create or replace function "better_supabase"."outbox_has_work"()
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."outbox_consumers" c
    where (c."retry_at" is null or c."retry_at" <= now())
      and exists (select 1 from "better_supabase"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position"))
  )
$$;

-- Deletes a consumer and its cursor, so purge_outbox no longer waits for it.
create or replace function "better_supabase"."outbox_unregister"(consumer text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  delete from "better_supabase"."outbox_consumers" k where k."name" = consumer;
  return found;
end;
$$;

-- Leases the consumer to owner and returns its next events after the
-- cursor. Events of transactions still running are held back, and
-- events sort by (xid, position), so a transaction that commits late sorts
-- after the cursor and is never skipped. When no event matches the consumer's types,
-- the cursor moves past the settled events it scanned. After a failure
-- (outbox_fail) the consumer waits until retry_at, then claims one event at
-- a time, so the next failure belongs to that event.
create or replace function "better_supabase"."outbox_claim"(consumer text, owner text, max_events integer default 100, lease interval default '1 minute')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "better_supabase"."outbox_consumers";
  events jsonb;
  v_xmin xid8 := pg_snapshot_xmin(pg_current_snapshot());
begin
  update "better_supabase"."outbox_consumers" k
  set "lease_owner" = owner, "lease_expires_at" = now() + lease, "updated_at" = now()
  where k."name" = consumer
    and (k."lease_expires_at" is null or k."lease_expires_at" < now() or k."lease_owner" = owner)
    and (k."retry_at" is null or k."retry_at" <= now())
  returning k.* into c;
  if not found then
    if not exists (select 1 from "better_supabase"."outbox_consumers" k where k."name" = consumer) then
      raise exception 'Unknown outbox consumer %', consumer using errcode = 'P0002', hint = 'OUTBOX_UNKNOWN_CONSUMER';
    end if;
    return '[]';
  end if;
  select jsonb_agg(x.event order by x.n) into events
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, row_number() over (order by e."xid", e."position") as n
    from "better_supabase"."outbox_events" e
    where (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
      and e."xid" < v_xmin
      and (c."types" is null or exists (
        select 1 from unnest(c."types") p
        where p = '*' or p = e."type"
          or (right(p, 2) = '.*' and starts_with(e."type", left(p, -1)))
          or (left(p, 2) = '*.' and right(e."type", length(p) - 1) = substr(p, 2))
      ))
    order by e."xid", e."position"
    limit case when c."attempts" > 0 then 1 else max_events end
  ) x;
  if events is null then
    update "better_supabase"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "better_supabase"."outbox_events" e
      where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin
      order by e."xid" desc, e."position" desc
      limit 1
    )
    where k."name" = consumer
      and exists (select 1 from "better_supabase"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin);
  end if;
  return coalesce(events, '[]');
end;
$$;

-- Moves the cursor to the event at position upto (when given), clears the
-- failure count and releases the lease. False when owner no longer holds it.
create or replace function "better_supabase"."outbox_ack"(consumer text, owner text, upto bigint default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  update "better_supabase"."outbox_consumers" k
  set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "better_supabase"."outbox_events" e where e."position" = upto
    ),
    "attempts" = 0, "last_error" = null, "retry_at" = null,
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
    and upto is not null
    and exists (select 1 from "better_supabase"."outbox_events" e where e."position" = upto and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
  if found then
    return true;
  end if;
  update "better_supabase"."outbox_consumers" k
  set "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner;
  return found;
end;
$$;

-- Records a failed claim and releases the lease. The consumer waits
-- 2^attempts seconds (at most max_backoff) before its next claim. When the
-- claim held the one event at position failed and the consumer has failed
-- max_attempts times, the event goes to the dead letters and the cursor
-- moves past it. Returns 'retrying', 'dead', or null when owner no longer
-- holds the lease.
create or replace function "better_supabase"."outbox_fail"(
  consumer text,
  owner text,
  failed bigint default null,
  error text default null,
  max_attempts integer default 10,
  max_backoff interval default '10 minutes'
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "better_supabase"."outbox_consumers";
begin
  update "better_supabase"."outbox_consumers" k
  set "attempts" = k."attempts" + 1, "last_error" = left(error, 4000),
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
  returning k.* into c;
  if not found then
    return null;
  end if;
  if failed is not null and c."attempts" >= greatest(coalesce(max_attempts, 10), 1) then
    insert into "better_supabase"."outbox_dead_letters" ("consumer", "position", "event_id", "type", "event", "attempts", "error")
    select consumer, e."position", e."id"::text, e."type", jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ), c."attempts", c."last_error"
    from "better_supabase"."outbox_events" e
    where e."position" = failed and (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
    on conflict do nothing;
    update "better_supabase"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
        select e."xid", e."position" from "better_supabase"."outbox_events" e where e."position" = failed
      ),
      "attempts" = 0, "retry_at" = null
    where k."name" = consumer
      and exists (select 1 from "better_supabase"."outbox_events" e where e."position" = failed and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
    if found then
      return 'dead';
    end if;
  end if;
  update "better_supabase"."outbox_consumers" k
  set "retry_at" = now() + least(
    coalesce(max_backoff, '10 minutes'),
    interval '1 second' * power(2, least(c."attempts", 20))
  )
  where k."name" = consumer;
  return 'retrying';
end;
$$;

-- A consumer's dead letters, newest first, with keyset paging (B5).

create or replace function "better_supabase"."outbox_dead_letters"(
  consumer text,
  max_rows integer default 100,
  before timestamptz default null,
  before_position bigint default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'consumer', x."consumer",
    'position', x."position",
    'event', x."event",
    'attempts', x."attempts",
    'error', x."error",
    'dead_at', x."dead_at"
  ) order by x."dead_at" desc, x."position" desc), '[]')
  from (
    select * from "better_supabase"."outbox_dead_letters" d
    where d."consumer" = outbox_dead_letters.consumer
      and (
        outbox_dead_letters.before is null
        or (d."dead_at", d."position") < (outbox_dead_letters.before, coalesce(outbox_dead_letters.before_position, 9223372036854775807))
      )
    order by d."dead_at" desc, d."position" desc
    limit least(greatest(coalesce(max_rows, 100), 1), 1000)
  ) x
$$;


-- Replays a dead-lettered event once by re-emitting its payload and deleting the dead letter (B5).
create or replace function "better_supabase"."outbox_replay_dead_letter"(consumer text, dead_position bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."outbox_dead_letters"%rowtype;
  v_ev jsonb;
begin
  delete from "better_supabase"."outbox_dead_letters" d
    where d."consumer" = outbox_replay_dead_letter.consumer
      and d."position" = outbox_replay_dead_letter.dead_position
    returning * into v_row;
  if not found then
    return false;
  end if;
  v_ev := v_row."event";
  insert into "better_supabase"."outbox_events" ("type", "payload", "subject")
  values (
    coalesce(v_ev ->> 'type', 'replayed.event'),
    coalesce(v_ev -> 'data', v_ev -> 'payload', '{}'::jsonb), v_ev ->> 'subject'
  );
  return true;
end;
$$;

-- Kept events, by subject and type, oldest first.
create or replace function "better_supabase"."outbox_history"(subject text default null, event_type text default null, after bigint default 0, max_events integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.event order by x.position), '[]')
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, e."position" as position
    from "better_supabase"."outbox_events" e
    where e."position" > "outbox_history".after
      and ("outbox_history".subject is null or e."subject" = "outbox_history".subject)
      and ("outbox_history".event_type is null or e."type" = "outbox_history".event_type)
    order by e."position"
    limit "outbox_history".max_events
  ) x
$$;

-- Deletes up to batch events older than older_than that every consumer has
-- passed, and returns how many, along with dead letters older than
-- older_than. With ignore_idle, a consumer that hasn't claimed for that long
-- no longer holds events back. Run it until it returns less than batch.
-- A null older_than or batch takes its default.
create or replace function "better_supabase"."purge_outbox"(older_than interval default '30 days', batch integer default 10000, ignore_idle interval default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_purged integer;
begin
  with active as (
    select k."cursor_xid", k."cursor_position" from "better_supabase"."outbox_consumers" k
    where ignore_idle is null or k."updated_at" >= now() - ignore_idle
  ),
  letters as (
    delete from "better_supabase"."outbox_dead_letters" x
    where x."dead_at" < now() - coalesce(older_than, '30 days'::interval)
  ),
  gone as (
    delete from "better_supabase"."outbox_events" e
    where e."id" in (
      select d."id" from "better_supabase"."outbox_events" d
      where d."created_at" < now() - coalesce(older_than, '30 days'::interval)
        and (
          not exists (select 1 from active)
          or (d."xid", d."position") <= (
            select a."cursor_xid", a."cursor_position" from active a
            order by a."cursor_xid", a."cursor_position"
            limit 1
          )
        )
      order by d."created_at"
      limit coalesce(batch, 10000)
    )
    returning 1
  )
  select count(*)::integer into v_purged from gone;
  return v_purged;
end;
$$;
revoke execute on function "better_supabase"."outbox_register"(text, text[], boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_register"(text, text[], boolean) to service_role;
revoke execute on function "better_supabase"."outbox_unregister"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_unregister"(text) to service_role;
revoke execute on function "better_supabase"."outbox_claim"(text, text, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_claim"(text, text, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_ack"(text, text, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_ack"(text, text, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_fail"(text, text, bigint, text, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_fail"(text, text, bigint, text, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_dead_letters"(text, integer, timestamptz, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_dead_letters"(text, integer, timestamptz, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_replay_dead_letter"(text, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_replay_dead_letter"(text, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_history"(text, text, bigint, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_history"(text, text, bigint, integer) to service_role;
revoke execute on function "better_supabase"."purge_outbox"(interval, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."purge_outbox"(interval, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_has_work"() from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_has_work"() to service_role;

-- A row trigger that emits <prefix>.created, .updated and .deleted with the
-- row as payload. prefix defaults to the table name.
create or replace function "better_supabase"."outbox_row_event"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  row_data jsonb := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  prefix text := coalesce(nullif(tg_argv[0], ''), tg_table_name);
  tenant_column text := nullif(tg_argv[1], '');
begin
  perform "better_supabase"."emit_event"(
    prefix || '.' || case tg_op when 'INSERT' then 'created' when 'UPDATE' then 'updated' else 'deleted' end,
    jsonb_build_object('table', tg_table_schema || '.' || tg_table_name, 'row', row_data),
    tg_table_name || '/' || coalesce(row_data ->> 'id', ''),
    case when tenant_column is null then null else row_data ->> tenant_column end,
    null,
    'better-supabase/track_events'
  );
  return null;
end;
$$;
revoke execute on function "better_supabase"."outbox_row_event"() from public, anon, authenticated;

create or replace function "better_supabase"."track_events"(target regclass, type_prefix text default null, tenant_column text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  execute format('drop trigger if exists "bsb_outbox_events" on %s', target);
  execute format('drop trigger if exists "bsb_outbox_events_update" on %s', target);
  execute format(
    'create trigger "bsb_outbox_events" after insert or delete on %s for each row execute function "better_supabase"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
  -- jsonb, not the row: a row comparison fails on columns without equality (json).
  execute format(
    'create trigger "bsb_outbox_events_update" after update on %s for each row when (to_jsonb(old) is distinct from to_jsonb(new)) execute function "better_supabase"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
end;
$$;
revoke execute on function "better_supabase"."track_events"(regclass, text, text) from public, anon, authenticated;
-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function "better_supabase"."outbox_notify"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', '{"kind":"outbox"}');
  end if;
  return null;
end;
$$;
revoke all on function "better_supabase"."outbox_notify"() from public;
create or replace trigger bsb_notify_work
  after insert on "better_supabase"."outbox_events"
  referencing new table as new_rows
  for each statement execute function "better_supabase"."outbox_notify"();

-- blocks.outbox.api: entry points for the Data API.
create schema if not exists "api";
grant usage on schema "api" to anon, authenticated, service_role;

create or replace function "api"."emit_event"(event_type text, payload jsonb default '{}', subject text default null, tenant text default null, key text default null, source text default null, traceparent text default null, tracestate text default null, schema_version integer default null, causation_id text default null, correlation_id text default null)
returns text
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."emit_event"($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11) $$;
revoke execute on function "api"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) from public, anon, authenticated;
grant execute on function "api"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) to service_role;

create or replace function "api"."outbox_register"(consumer text, types text[] default null, from_start boolean default false)
returns bigint
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."outbox_register"($1, $2, $3) $$;
revoke execute on function "api"."outbox_register"(text, text[], boolean) from public, anon, authenticated;
grant execute on function "api"."outbox_register"(text, text[], boolean) to service_role;

create or replace function "api"."outbox_unregister"(consumer text)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."outbox_unregister"($1) $$;
revoke execute on function "api"."outbox_unregister"(text) from public, anon, authenticated;
grant execute on function "api"."outbox_unregister"(text) to service_role;

create or replace function "api"."outbox_claim"(consumer text, owner text, max_events integer default 100, lease interval default '1 minute')
returns jsonb
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."outbox_claim"($1, $2, $3, $4) $$;
revoke execute on function "api"."outbox_claim"(text, text, integer, interval) from public, anon, authenticated;
grant execute on function "api"."outbox_claim"(text, text, integer, interval) to service_role;

create or replace function "api"."outbox_ack"(consumer text, owner text, upto bigint default null)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."outbox_ack"($1, $2, $3) $$;
revoke execute on function "api"."outbox_ack"(text, text, bigint) from public, anon, authenticated;
grant execute on function "api"."outbox_ack"(text, text, bigint) to service_role;

create or replace function "api"."outbox_fail"(consumer text, owner text, failed bigint default null, error text default null, max_attempts integer default 10, max_backoff interval default '10 minutes')
returns text
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."outbox_fail"($1, $2, $3, $4, $5, $6) $$;
revoke execute on function "api"."outbox_fail"(text, text, bigint, text, integer, interval) from public, anon, authenticated;
grant execute on function "api"."outbox_fail"(text, text, bigint, text, integer, interval) to service_role;

create or replace function "api"."outbox_dead_letters"(consumer text, max_rows integer default 100, before timestamptz default null, before_position bigint default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."outbox_dead_letters"($1, $2, $3, $4) $$;
revoke execute on function "api"."outbox_dead_letters"(text, integer, timestamptz, bigint) from public, anon, authenticated;
grant execute on function "api"."outbox_dead_letters"(text, integer, timestamptz, bigint) to service_role;

create or replace function "api"."outbox_replay_dead_letter"(consumer text, dead_position bigint)
returns boolean
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."outbox_replay_dead_letter"($1, $2) $$;
revoke execute on function "api"."outbox_replay_dead_letter"(text, bigint) from public, anon, authenticated;
grant execute on function "api"."outbox_replay_dead_letter"(text, bigint) to service_role;

create or replace function "api"."outbox_history"(subject text default null, event_type text default null, after bigint default 0, max_events integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."outbox_history"($1, $2, $3, $4) $$;
revoke execute on function "api"."outbox_history"(text, text, bigint, integer) from public, anon, authenticated;
grant execute on function "api"."outbox_history"(text, text, bigint, integer) to service_role;

create or replace function "api"."purge_outbox"(older_than interval default '30 days', batch integer default 10000, ignore_idle interval default null)
returns integer
language sql
security invoker
set search_path = ''
as $$ select "better_supabase"."purge_outbox"($1, $2, $3) $$;
revoke execute on function "api"."purge_outbox"(interval, integer, interval) from public, anon, authenticated;
grant execute on function "api"."purge_outbox"(interval, integer, interval) to service_role;

create or replace function "api"."outbox_has_work"()
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$ select "better_supabase"."outbox_has_work"() $$;
revoke execute on function "api"."outbox_has_work"() from public, anon, authenticated;
grant execute on function "api"."outbox_has_work"() to service_role;

-- ==== api schema: data supabase/better-supabase-data/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block-data outbox
-- @bsb-hash sha256:48483668b4b2e5dee5403e6e5f9284ce6c062d512935d241cefd877d78a0f91d
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('outbox', 8, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== over the app's tables: schema supabase/schemas/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block outbox@8 managed
-- @bsb-hash sha256:49e021c1cca377b415c25b5576c8c250bd251f7896fcb437aa82c26c8185ce19
-- Events written in the same transaction as the change, read by named consumers with their own cursor and lease, kept for history and relayed as CloudEvents.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

alter table "better_supabase"."outbox_events" add column if not exists "xid" xid8 not null default pg_current_xact_id();
create index if not exists outbox_events_xid_idx on "better_supabase"."outbox_events" ("xid", "position");
create index if not exists outbox_events_position_idx on "better_supabase"."outbox_events" ("position");
create or replace function "better_supabase"."outbox_stamp_xid"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new."xid" := pg_current_xact_id();
  else
    new."xid" := old."xid";
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."outbox_stamp_xid"() from public, anon, authenticated;
create trigger "bsb_outbox_stamp_xid" before insert or update of "xid" on "better_supabase"."outbox_events"
for each row execute function "better_supabase"."outbox_stamp_xid"();
-- better_supabase.outbox_consumers is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."outbox_consumers" add column if not exists "name" text;
alter table "better_supabase"."outbox_consumers" add column if not exists "cursor_xid" xid8 not null default '0';
alter table "better_supabase"."outbox_consumers" add column if not exists "cursor_position" bigint not null default 0;
alter table "better_supabase"."outbox_consumers" add column if not exists "types" text[];
alter table "better_supabase"."outbox_consumers" add column if not exists "lease_owner" text;
alter table "better_supabase"."outbox_consumers" add column if not exists "lease_expires_at" timestamptz;
alter table "better_supabase"."outbox_consumers" add column if not exists "attempts" integer not null default 0;
alter table "better_supabase"."outbox_consumers" add column if not exists "last_error" text;
alter table "better_supabase"."outbox_consumers" add column if not exists "retry_at" timestamptz;
alter table "better_supabase"."outbox_consumers" add column if not exists "updated_at" timestamptz not null default now();
create index if not exists "outbox_consumers_name_idx" on "better_supabase"."outbox_consumers" ("name");
alter table "better_supabase"."outbox_consumers" add column if not exists "attempts" integer not null default 0;
alter table "better_supabase"."outbox_consumers" add column if not exists "last_error" text;
alter table "better_supabase"."outbox_consumers" add column if not exists "retry_at" timestamptz;
alter table "better_supabase"."outbox_consumers" enable row level security;
grant all on "better_supabase"."outbox_consumers" to service_role;

-- Events a consumer skipped after max_attempts failures, with a copy of the
-- event, so one bad event can't stop the consumer.
-- better_supabase.outbox_dead_letters is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."outbox_dead_letters" add column if not exists "consumer" text references "better_supabase"."outbox_consumers" ("name") on delete cascade;
alter table "better_supabase"."outbox_dead_letters" add column if not exists "position" bigint;
alter table "better_supabase"."outbox_dead_letters" add column if not exists "event_id" text;
alter table "better_supabase"."outbox_dead_letters" add column if not exists "type" text;
alter table "better_supabase"."outbox_dead_letters" add column if not exists "event" jsonb;
alter table "better_supabase"."outbox_dead_letters" add column if not exists "attempts" integer;
alter table "better_supabase"."outbox_dead_letters" add column if not exists "error" text;
alter table "better_supabase"."outbox_dead_letters" add column if not exists "dead_at" timestamptz not null default now();
create index if not exists "outbox_dead_letters_consumer_idx" on "better_supabase"."outbox_dead_letters" ("consumer");
create index if not exists outbox_dead_letters_dead_at_idx on "better_supabase"."outbox_dead_letters" ("dead_at");
alter table "better_supabase"."outbox_dead_letters" enable row level security;
grant all on "better_supabase"."outbox_dead_letters" to service_role;
-- better_supabase.outbox_consumer_tenants is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."outbox_consumer_tenants" add column if not exists consumer text;
alter table "better_supabase"."outbox_consumer_tenants" add column if not exists "tenant_id" text;
alter table "better_supabase"."outbox_consumer_tenants" add column if not exists attempts integer not null default 0;
alter table "better_supabase"."outbox_consumer_tenants" add column if not exists retry_at timestamptz;
alter table "better_supabase"."outbox_consumer_tenants" add column if not exists last_error text;
alter table "better_supabase"."outbox_consumer_tenants" add column if not exists created_at timestamptz not null default now();
alter table "better_supabase"."outbox_consumer_tenants" add column if not exists updated_at timestamptz not null default now();
create index if not exists outbox_consumer_tenants_tenant_idx on "better_supabase"."outbox_consumer_tenants" ("tenant_id");
alter table "better_supabase"."outbox_consumer_tenants" enable row level security;
grant all on "better_supabase"."outbox_consumer_tenants" to service_role;
-- better_supabase.outbox_keys is the app's table: this block adds only the columns it needs.
alter table "better_supabase"."outbox_keys" add column if not exists event_key text;
alter table "better_supabase"."outbox_keys" add column if not exists created_at timestamptz not null default now();
create index if not exists "outbox_keys_event_key_idx" on "better_supabase"."outbox_keys" (event_key);
create index if not exists outbox_keys_created_at_idx on "better_supabase"."outbox_keys" (created_at);
alter table "better_supabase"."outbox_keys" enable row level security;
grant all on "better_supabase"."outbox_keys" to service_role;


-- create or replace can't change the return type or the arguments of an
-- earlier install.

-- Appends an event in the caller's transaction, so it exists only if the
-- transaction commits, and returns its id. A repeated key (per tenant)
-- returns the first event's id. The payload is at most 65536 bytes as JSON.
-- traceparent and tracestate (W3C Trace Context) default to the request
-- headers PostgREST exposes; a malformed traceparent is dropped, not refused.
-- causation_id is the id of the event that caused this one and correlation_id
-- the id of the chain both belong to. They default to the transaction settings
-- better_supabase.causation_id and better_supabase.correlation_id, then, for the
-- service role only, to the request headers x-bsb-causation-id and
-- x-bsb-correlation-id. Without a correlation_id an event joins its
-- cause's chain. schema_version is null for version 1 of the event's schema.
create or replace function "better_supabase"."emit_event"(
  event_type text,
  payload jsonb default '{}',
  subject text default null,
  tenant text default null,
  key text default null,
  source text default null,
  traceparent text default null,
  tracestate text default null,
  schema_version integer default null,
  causation_id text default null,
  correlation_id text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  found_id text;
  v_run uuid := better_supabase.import_run();
  v_mode text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_traceparent text := left(coalesce(traceparent, v_headers ->> 'traceparent'), 55);
  v_tracestate text := coalesce(tracestate, case when traceparent is null then v_headers ->> 'tracestate' end);
  v_service boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin');
  v_causation text := left(coalesce(
    nullif(btrim(causation_id), ''),
    nullif(current_setting('better_supabase.causation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-causation-id'), '') end
  ), 200);
  v_correlation text := left(coalesce(
    nullif(btrim(correlation_id), ''),
    nullif(current_setting('better_supabase.correlation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-correlation-id'), '') end
  ), 200);
begin
  if event_type is null or btrim(event_type) = '' then
    raise exception 'An event needs a type' using errcode = '22023', hint = 'OUTBOX_TYPE_REQUIRED';
  end if;
  if octet_length(coalesce(payload, '{}')::text) > 65536 then
    raise exception 'An event payload is at most 65536 bytes; store the data and send its id' using errcode = '22023', hint = 'OUTBOX_PAYLOAD_TOO_LARGE';
  end if;
  -- Version 00 has four fields; a later version's extra fields are cut off.
  if v_traceparent is null
    or v_traceparent !~ '^[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}$'
    or left(v_traceparent, 2) = 'ff'
    or substr(v_traceparent, 4, 32) = repeat('0', 32)
    or substr(v_traceparent, 37, 16) = repeat('0', 16) then
    v_traceparent := null;
    v_tracestate := null;
  end if;
  if octet_length(v_tracestate) > 512 then
    v_tracestate := null;
  end if;
  -- In import mode (ADR 0141) the run's imports.events policy decides: the
  -- event type's own entry, then the default, then skip.
  if v_run is not null then
    v_mode := coalesce(
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> event_type,
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> 'default',
      'skip'
    );
    if v_mode = 'skip' then
      return null;
    elsif v_mode = 'tag' then
      payload := coalesce(payload, '{}'::jsonb) || jsonb_build_object('importRunId', v_run);
    end if;
  end if;
  if key is not null then
    select e."id"::text into found_id from "better_supabase"."outbox_events" e
    where e."key" = key and (e."tenant_id" = tenant::uuid or (e."tenant_id" is null and tenant::uuid is null));
    if found_id is not null then
      return found_id;
    end if;
  end if;
  if v_correlation is null and v_causation is not null then
    select coalesce(e."correlation_id", e."id"::text) into v_correlation from "better_supabase"."outbox_events" e
    where e."id" = better_supabase.try_column_type(v_causation, (null::"better_supabase"."outbox_events")."id");
  end if;
  insert into "better_supabase"."outbox_events" ("type", "payload", "source", "subject", "tenant_id", "key", "actor_id", "traceparent", "tracestate", "schema_version", "causation_id", "correlation_id")
  values (event_type, coalesce(payload, '{}'), source, coalesce(subject, payload ->> 'subject'), tenant::uuid, key, auth.uid(), v_traceparent, v_tracestate, schema_version, v_causation, v_correlation)
  on conflict do nothing
  returning "id"::text into found_id;
  if found_id is null then
    -- Another transaction emitted the same key first.
    select e."id"::text into found_id from "better_supabase"."outbox_events" e
    where e."key" = key and (e."tenant_id" = tenant::uuid or (e."tenant_id" is null and tenant::uuid is null));
  end if;
  return found_id;
end;
$$;
revoke execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) to service_role;

-- Registers a consumer. A new one starts after the latest event, or at the
-- first with from_start. Registering again changes only its types. The start
-- never passes the snapshot's xmax: an event stamped with a transaction id the
-- database has not reached (rows restored from another database) would
-- otherwise hide every new event until the counter caught up. It never starts
-- before the caller's own events either: their id passes xmax while an older
-- transaction is open.
create or replace function "better_supabase"."outbox_register"(consumer text, types text[] default null, from_start boolean default false)
returns bigint
language sql
security definer
set search_path = ''
as $$
  insert into "better_supabase"."outbox_consumers" ("name", "cursor_xid", "cursor_position", "types")
  select consumer, start.xid, start.position, types
  from (select 1) one
  left join lateral (
    select e."xid" as xid, e."position" as position from "better_supabase"."outbox_events" e
    where not from_start
    order by e."xid" desc, e."position" desc
    limit 1
  ) latest on true
  left join lateral (
    select e."xid" as xid, e."position" as position from "better_supabase"."outbox_events" e
    where not from_start and e."xid" = pg_current_xact_id_if_assigned()
    order by e."position" desc
    limit 1
  ) mine on true
  cross join lateral (
    select v.xid, v.position from (values (least(coalesce(latest.xid, '0'), pg_snapshot_xmax(pg_current_snapshot())), coalesce(latest.position, 0)), (mine.xid, mine.position)) v (xid, position)
    where v.xid is not null
    order by v.xid desc, v.position desc
    limit 1
  ) start
  on conflict ("name") do update set "types" = excluded."types", "updated_at" = now()
  returning "cursor_position"
$$;

create or replace function "better_supabase"."outbox_has_work"()
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."outbox_consumers" c
    where (c."retry_at" is null or c."retry_at" <= now())
      and exists (select 1 from "better_supabase"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position"))
  )
$$;

-- Deletes a consumer and its cursor, so purge_outbox no longer waits for it.
create or replace function "better_supabase"."outbox_unregister"(consumer text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  delete from "better_supabase"."outbox_consumers" k where k."name" = consumer;
  return found;
end;
$$;

-- Leases the consumer to owner and returns its next events after the
-- cursor. Events of transactions still running are held back, and
-- events sort by (xid, position), so a transaction that commits late sorts
-- after the cursor and is never skipped. When no event matches the consumer's types,
-- the cursor moves past the settled events it scanned. After a failure
-- (outbox_fail) the consumer waits until retry_at, then claims one event at
-- a time, so the next failure belongs to that event.
create or replace function "better_supabase"."outbox_claim"(consumer text, owner text, max_events integer default 100, lease interval default '1 minute')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "better_supabase"."outbox_consumers";
  events jsonb;
  v_xmin xid8 := pg_snapshot_xmin(pg_current_snapshot());
begin
  update "better_supabase"."outbox_consumers" k
  set "lease_owner" = owner, "lease_expires_at" = now() + lease, "updated_at" = now()
  where k."name" = consumer
    and (k."lease_expires_at" is null or k."lease_expires_at" < now() or k."lease_owner" = owner)
    and (k."retry_at" is null or k."retry_at" <= now())
  returning k.* into c;
  if not found then
    if not exists (select 1 from "better_supabase"."outbox_consumers" k where k."name" = consumer) then
      raise exception 'Unknown outbox consumer %', consumer using errcode = 'P0002', hint = 'OUTBOX_UNKNOWN_CONSUMER';
    end if;
    return '[]';
  end if;
  select jsonb_agg(x.event order by x.n) into events
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, row_number() over (order by e."xid", e."position") as n
    from "better_supabase"."outbox_events" e
    where (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
      and e."xid" < v_xmin
      and (c."types" is null or exists (
        select 1 from unnest(c."types") p
        where p = '*' or p = e."type"
          or (right(p, 2) = '.*' and starts_with(e."type", left(p, -1)))
          or (left(p, 2) = '*.' and right(e."type", length(p) - 1) = substr(p, 2))
      ))
    order by e."xid", e."position"
    limit case when c."attempts" > 0 then 1 else max_events end
  ) x;
  if events is null then
    update "better_supabase"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "better_supabase"."outbox_events" e
      where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin
      order by e."xid" desc, e."position" desc
      limit 1
    )
    where k."name" = consumer
      and exists (select 1 from "better_supabase"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin);
  end if;
  return coalesce(events, '[]');
end;
$$;

-- Moves the cursor to the event at position upto (when given), clears the
-- failure count and releases the lease. False when owner no longer holds it.
create or replace function "better_supabase"."outbox_ack"(consumer text, owner text, upto bigint default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  update "better_supabase"."outbox_consumers" k
  set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "better_supabase"."outbox_events" e where e."position" = upto
    ),
    "attempts" = 0, "last_error" = null, "retry_at" = null,
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
    and upto is not null
    and exists (select 1 from "better_supabase"."outbox_events" e where e."position" = upto and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
  if found then
    return true;
  end if;
  update "better_supabase"."outbox_consumers" k
  set "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner;
  return found;
end;
$$;

-- Records a failed claim and releases the lease. The consumer waits
-- 2^attempts seconds (at most max_backoff) before its next claim. When the
-- claim held the one event at position failed and the consumer has failed
-- max_attempts times, the event goes to the dead letters and the cursor
-- moves past it. Returns 'retrying', 'dead', or null when owner no longer
-- holds the lease.
create or replace function "better_supabase"."outbox_fail"(
  consumer text,
  owner text,
  failed bigint default null,
  error text default null,
  max_attempts integer default 10,
  max_backoff interval default '10 minutes'
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "better_supabase"."outbox_consumers";
begin
  update "better_supabase"."outbox_consumers" k
  set "attempts" = k."attempts" + 1, "last_error" = left(error, 4000),
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
  returning k.* into c;
  if not found then
    return null;
  end if;
  if failed is not null and c."attempts" >= greatest(coalesce(max_attempts, 10), 1) then
    insert into "better_supabase"."outbox_dead_letters" ("consumer", "position", "event_id", "type", "event", "attempts", "error")
    select consumer, e."position", e."id"::text, e."type", jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ), c."attempts", c."last_error"
    from "better_supabase"."outbox_events" e
    where e."position" = failed and (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
    on conflict do nothing;
    update "better_supabase"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
        select e."xid", e."position" from "better_supabase"."outbox_events" e where e."position" = failed
      ),
      "attempts" = 0, "retry_at" = null
    where k."name" = consumer
      and exists (select 1 from "better_supabase"."outbox_events" e where e."position" = failed and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
    if found then
      return 'dead';
    end if;
  end if;
  update "better_supabase"."outbox_consumers" k
  set "retry_at" = now() + least(
    coalesce(max_backoff, '10 minutes'),
    interval '1 second' * power(2, least(c."attempts", 20))
  )
  where k."name" = consumer;
  return 'retrying';
end;
$$;

-- A consumer's dead letters, newest first, with keyset paging (B5).

create or replace function "better_supabase"."outbox_dead_letters"(
  consumer text,
  max_rows integer default 100,
  before timestamptz default null,
  before_position bigint default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'consumer', x."consumer",
    'position', x."position",
    'event', x."event",
    'attempts', x."attempts",
    'error', x."error",
    'dead_at', x."dead_at"
  ) order by x."dead_at" desc, x."position" desc), '[]')
  from (
    select * from "better_supabase"."outbox_dead_letters" d
    where d."consumer" = outbox_dead_letters.consumer
      and (
        outbox_dead_letters.before is null
        or (d."dead_at", d."position") < (outbox_dead_letters.before, coalesce(outbox_dead_letters.before_position, 9223372036854775807))
      )
    order by d."dead_at" desc, d."position" desc
    limit least(greatest(coalesce(max_rows, 100), 1), 1000)
  ) x
$$;


-- Replays a dead-lettered event once by re-emitting its payload and deleting the dead letter (B5).
create or replace function "better_supabase"."outbox_replay_dead_letter"(consumer text, dead_position bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."outbox_dead_letters"%rowtype;
  v_ev jsonb;
begin
  delete from "better_supabase"."outbox_dead_letters" d
    where d."consumer" = outbox_replay_dead_letter.consumer
      and d."position" = outbox_replay_dead_letter.dead_position
    returning * into v_row;
  if not found then
    return false;
  end if;
  v_ev := v_row."event";
  insert into "better_supabase"."outbox_events" ("type", "payload", "subject")
  values (
    coalesce(v_ev ->> 'type', 'replayed.event'),
    coalesce(v_ev -> 'data', v_ev -> 'payload', '{}'::jsonb), v_ev ->> 'subject'
  );
  return true;
end;
$$;

-- Kept events, by subject and type, oldest first.
create or replace function "better_supabase"."outbox_history"(subject text default null, event_type text default null, after bigint default 0, max_events integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.event order by x.position), '[]')
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."tenant_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, e."position" as position
    from "better_supabase"."outbox_events" e
    where e."position" > "outbox_history".after
      and ("outbox_history".subject is null or e."subject" = "outbox_history".subject)
      and ("outbox_history".event_type is null or e."type" = "outbox_history".event_type)
    order by e."position"
    limit "outbox_history".max_events
  ) x
$$;

-- Deletes up to batch events older than older_than that every consumer has
-- passed, and returns how many, along with dead letters older than
-- older_than. With ignore_idle, a consumer that hasn't claimed for that long
-- no longer holds events back. Run it until it returns less than batch.
-- A null older_than or batch takes its default.
create or replace function "better_supabase"."purge_outbox"(older_than interval default '30 days', batch integer default 10000, ignore_idle interval default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_purged integer;
begin
  with active as (
    select k."cursor_xid", k."cursor_position" from "better_supabase"."outbox_consumers" k
    where ignore_idle is null or k."updated_at" >= now() - ignore_idle
  ),
  letters as (
    delete from "better_supabase"."outbox_dead_letters" x
    where x."dead_at" < now() - coalesce(older_than, '30 days'::interval)
  ),
  gone as (
    delete from "better_supabase"."outbox_events" e
    where e."id" in (
      select d."id" from "better_supabase"."outbox_events" d
      where d."created_at" < now() - coalesce(older_than, '30 days'::interval)
        and (
          not exists (select 1 from active)
          or (d."xid", d."position") <= (
            select a."cursor_xid", a."cursor_position" from active a
            order by a."cursor_xid", a."cursor_position"
            limit 1
          )
        )
      order by d."created_at"
      limit coalesce(batch, 10000)
    )
    returning 1
  )
  select count(*)::integer into v_purged from gone;
  return v_purged;
end;
$$;
revoke execute on function "better_supabase"."outbox_register"(text, text[], boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_register"(text, text[], boolean) to service_role;
revoke execute on function "better_supabase"."outbox_unregister"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_unregister"(text) to service_role;
revoke execute on function "better_supabase"."outbox_claim"(text, text, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_claim"(text, text, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_ack"(text, text, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_ack"(text, text, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_fail"(text, text, bigint, text, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_fail"(text, text, bigint, text, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_dead_letters"(text, integer, timestamptz, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_dead_letters"(text, integer, timestamptz, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_replay_dead_letter"(text, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_replay_dead_letter"(text, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_history"(text, text, bigint, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_history"(text, text, bigint, integer) to service_role;
revoke execute on function "better_supabase"."purge_outbox"(interval, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."purge_outbox"(interval, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_has_work"() from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_has_work"() to service_role;

-- A row trigger that emits <prefix>.created, .updated and .deleted with the
-- row as payload. prefix defaults to the table name.
create or replace function "better_supabase"."outbox_row_event"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  row_data jsonb := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  prefix text := coalesce(nullif(tg_argv[0], ''), tg_table_name);
  tenant_column text := nullif(tg_argv[1], '');
begin
  perform "better_supabase"."emit_event"(
    prefix || '.' || case tg_op when 'INSERT' then 'created' when 'UPDATE' then 'updated' else 'deleted' end,
    jsonb_build_object('table', tg_table_schema || '.' || tg_table_name, 'row', row_data),
    tg_table_name || '/' || coalesce(row_data ->> 'id', ''),
    case when tenant_column is null then null else row_data ->> tenant_column end,
    null,
    'better-supabase/track_events'
  );
  return null;
end;
$$;
revoke execute on function "better_supabase"."outbox_row_event"() from public, anon, authenticated;

create or replace function "better_supabase"."track_events"(target regclass, type_prefix text default null, tenant_column text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  execute format('drop trigger if exists "bsb_outbox_events" on %s', target);
  execute format('drop trigger if exists "bsb_outbox_events_update" on %s', target);
  execute format(
    'create trigger "bsb_outbox_events" after insert or delete on %s for each row execute function "better_supabase"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
  -- jsonb, not the row: a row comparison fails on columns without equality (json).
  execute format(
    'create trigger "bsb_outbox_events_update" after update on %s for each row when (to_jsonb(old) is distinct from to_jsonb(new)) execute function "better_supabase"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
end;
$$;
revoke execute on function "better_supabase"."track_events"(regclass, text, text) from public, anon, authenticated;
-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function "better_supabase"."outbox_notify"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', '{"kind":"outbox"}');
  end if;
  return null;
end;
$$;
revoke all on function "better_supabase"."outbox_notify"() from public;
create or replace trigger bsb_notify_work
  after insert on "better_supabase"."outbox_events"
  referencing new table as new_rows
  for each statement execute function "better_supabase"."outbox_notify"();

-- ==== over the app's tables: data supabase/better-supabase-data/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block-data outbox
-- @bsb-hash sha256:48483668b4b2e5dee5403e6e5f9284ce6c062d512935d241cefd877d78a0f91d
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('outbox', 8, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();

-- ==== tenant column renamed: schema supabase/schemas/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block outbox@8 managed
-- @bsb-hash sha256:cb0e21803aab3dd1fef4c84593c56d3d7a197eb16c920e76c2a05afad9db47cd
-- Events written in the same transaction as the change, read by named consumers with their own cursor and lease, kept for history and relayed as CloudEvents.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

create table "better_supabase"."outbox_events" (
  "id" uuid primary key default gen_random_uuid(),
  "position" bigint generated always as identity unique,
  "type" text not null,
  "source" text,
  "subject" text,
  "org_id" uuid,
  "key" text,
  "payload" jsonb not null default '{}',
  "actor_id" uuid,
  "traceparent" text,
  "tracestate" text,
  "schema_version" integer,
  "causation_id" text,
  "correlation_id" text,
  "created_at" timestamptz not null default now(),
  "xid" xid8 not null default pg_current_xact_id()
);
create unique index outbox_events_key_idx on "better_supabase"."outbox_events" ("key", "org_id") nulls not distinct where "key" is not null;
create index outbox_events_subject_idx on "better_supabase"."outbox_events" ("subject", "position");
create index outbox_events_type_idx on "better_supabase"."outbox_events" ("type", "position");
create index outbox_events_created_idx on "better_supabase"."outbox_events" ("created_at");
create index outbox_events_xid_idx on "better_supabase"."outbox_events" ("xid", "position");
create or replace function "better_supabase"."outbox_stamp_xid"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new."xid" := pg_current_xact_id();
  else
    new."xid" := old."xid";
  end if;
  return new;
end;
$$;
revoke execute on function "better_supabase"."outbox_stamp_xid"() from public, anon, authenticated;
create trigger "bsb_outbox_stamp_xid" before insert or update of "xid" on "better_supabase"."outbox_events"
for each row execute function "better_supabase"."outbox_stamp_xid"();
alter table "better_supabase"."outbox_events" enable row level security;
revoke all on "better_supabase"."outbox_events" from public, anon, authenticated;
grant all on "better_supabase"."outbox_events" to service_role;

create table "better_supabase"."outbox_consumers" (
  "name" text primary key,
  -- The last event passed, ordered by (transaction id, position). Without
  -- the xid column, cursor_xid stays 0 and the position alone orders.
  "cursor_xid" xid8 not null default '0',
  "cursor_position" bigint not null default 0,
  -- Type patterns ('organization.*', 'invoice.paid'); null takes every event.
  "types" text[],
  "lease_owner" text,
  "lease_expires_at" timestamptz,
  -- Failed claims in a row since the cursor last moved, and when to try again.
  "attempts" integer not null default 0,
  "last_error" text,
  "retry_at" timestamptz,
  "updated_at" timestamptz not null default now()
);
alter table "better_supabase"."outbox_consumers" enable row level security;
revoke all on "better_supabase"."outbox_consumers" from public, anon, authenticated;
grant all on "better_supabase"."outbox_consumers" to service_role;

-- Events a consumer skipped after max_attempts failures, with a copy of the
-- event, so one bad event can't stop the consumer.
create table "better_supabase"."outbox_dead_letters" (
  "consumer" text not null references "better_supabase"."outbox_consumers" ("name") on delete cascade,
  "position" bigint not null,
  "event_id" text not null,
  "type" text not null,
  "event" jsonb not null,
  "attempts" integer not null,
  "error" text,
  "dead_at" timestamptz not null default now(),
  primary key ("consumer", "position")
);
create index outbox_dead_letters_dead_at_idx on "better_supabase"."outbox_dead_letters" ("dead_at");
alter table "better_supabase"."outbox_dead_letters" enable row level security;
revoke all on "better_supabase"."outbox_dead_letters" from public, anon, authenticated;
grant all on "better_supabase"."outbox_dead_letters" to service_role;
create table "better_supabase"."outbox_consumer_tenants" (
  consumer text not null,
  "org_id" text not null,
  attempts integer not null default 0,
  retry_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (consumer, "org_id")
);
create index outbox_consumer_tenants_tenant_idx on "better_supabase"."outbox_consumer_tenants" ("org_id");
alter table "better_supabase"."outbox_consumer_tenants" enable row level security;
revoke all on "better_supabase"."outbox_consumer_tenants" from public, anon, authenticated;
grant all on "better_supabase"."outbox_consumer_tenants" to service_role;
create table "better_supabase"."outbox_keys" (
  event_key text primary key,
  created_at timestamptz not null default now()
);
create index outbox_keys_created_at_idx on "better_supabase"."outbox_keys" (created_at);
alter table "better_supabase"."outbox_keys" enable row level security;
revoke all on "better_supabase"."outbox_keys" from public, anon, authenticated;
grant all on "better_supabase"."outbox_keys" to service_role;


-- create or replace can't change the return type or the arguments of an
-- earlier install.

-- Appends an event in the caller's transaction, so it exists only if the
-- transaction commits, and returns its id. A repeated key (per tenant)
-- returns the first event's id. The payload is at most 65536 bytes as JSON.
-- traceparent and tracestate (W3C Trace Context) default to the request
-- headers PostgREST exposes; a malformed traceparent is dropped, not refused.
-- causation_id is the id of the event that caused this one and correlation_id
-- the id of the chain both belong to. They default to the transaction settings
-- better_supabase.causation_id and better_supabase.correlation_id, then, for the
-- service role only, to the request headers x-bsb-causation-id and
-- x-bsb-correlation-id. Without a correlation_id an event joins its
-- cause's chain. schema_version is null for version 1 of the event's schema.
create or replace function "better_supabase"."emit_event"(
  event_type text,
  payload jsonb default '{}',
  subject text default null,
  tenant text default null,
  key text default null,
  source text default null,
  traceparent text default null,
  tracestate text default null,
  schema_version integer default null,
  causation_id text default null,
  correlation_id text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  found_id text;
  v_run uuid := better_supabase.import_run();
  v_mode text;
  v_headers jsonb := nullif(current_setting('request.headers', true), '')::jsonb;
  v_traceparent text := left(coalesce(traceparent, v_headers ->> 'traceparent'), 55);
  v_tracestate text := coalesce(tracestate, case when traceparent is null then v_headers ->> 'tracestate' end);
  v_service boolean := coalesce(nullif((select auth.jwt()) ->> 'role', ''), session_user::text) in ('service_role', 'postgres', 'supabase_admin');
  v_causation text := left(coalesce(
    nullif(btrim(causation_id), ''),
    nullif(current_setting('better_supabase.causation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-causation-id'), '') end
  ), 200);
  v_correlation text := left(coalesce(
    nullif(btrim(correlation_id), ''),
    nullif(current_setting('better_supabase.correlation_id', true), ''),
    case when v_service then nullif(btrim(v_headers ->> 'x-bsb-correlation-id'), '') end
  ), 200);
begin
  if event_type is null or btrim(event_type) = '' then
    raise exception 'An event needs a type' using errcode = '22023', hint = 'OUTBOX_TYPE_REQUIRED';
  end if;
  if octet_length(coalesce(payload, '{}')::text) > 65536 then
    raise exception 'An event payload is at most 65536 bytes; store the data and send its id' using errcode = '22023', hint = 'OUTBOX_PAYLOAD_TOO_LARGE';
  end if;
  -- Version 00 has four fields; a later version's extra fields are cut off.
  if v_traceparent is null
    or v_traceparent !~ '^[0-9a-f]{2}-[0-9a-f]{32}-[0-9a-f]{16}-[0-9a-f]{2}$'
    or left(v_traceparent, 2) = 'ff'
    or substr(v_traceparent, 4, 32) = repeat('0', 32)
    or substr(v_traceparent, 37, 16) = repeat('0', 16) then
    v_traceparent := null;
    v_tracestate := null;
  end if;
  if octet_length(v_tracestate) > 512 then
    v_tracestate := null;
  end if;
  -- In import mode (ADR 0141) the run's imports.events policy decides: the
  -- event type's own entry, then the default, then skip.
  if v_run is not null then
    v_mode := coalesce(
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> event_type,
      nullif(current_setting('better_supabase.import_events', true), '')::jsonb ->> 'default',
      'skip'
    );
    if v_mode = 'skip' then
      return null;
    elsif v_mode = 'tag' then
      payload := coalesce(payload, '{}'::jsonb) || jsonb_build_object('importRunId', v_run);
    end if;
  end if;
  if key is not null then
    select e."id"::text into found_id from "better_supabase"."outbox_events" e
    where e."key" = key and (e."org_id" = tenant::uuid or (e."org_id" is null and tenant::uuid is null));
    if found_id is not null then
      return found_id;
    end if;
  end if;
  if v_correlation is null and v_causation is not null then
    select coalesce(e."correlation_id", e."id"::text) into v_correlation from "better_supabase"."outbox_events" e
    where e."id" = better_supabase.try_column_type(v_causation, (null::"better_supabase"."outbox_events")."id");
  end if;
  insert into "better_supabase"."outbox_events" ("type", "payload", "source", "subject", "org_id", "key", "actor_id", "traceparent", "tracestate", "schema_version", "causation_id", "correlation_id")
  values (event_type, coalesce(payload, '{}'), source, coalesce(subject, payload ->> 'subject'), tenant::uuid, key, auth.uid(), v_traceparent, v_tracestate, schema_version, v_causation, v_correlation)
  on conflict do nothing
  returning "id"::text into found_id;
  if found_id is null then
    -- Another transaction emitted the same key first.
    select e."id"::text into found_id from "better_supabase"."outbox_events" e
    where e."key" = key and (e."org_id" = tenant::uuid or (e."org_id" is null and tenant::uuid is null));
  end if;
  return found_id;
end;
$$;
revoke execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) from public, anon, authenticated;
grant execute on function "better_supabase"."emit_event"(text, jsonb, text, text, text, text, text, text, integer, text, text) to service_role;

-- Registers a consumer. A new one starts after the latest event, or at the
-- first with from_start. Registering again changes only its types. The start
-- never passes the snapshot's xmax: an event stamped with a transaction id the
-- database has not reached (rows restored from another database) would
-- otherwise hide every new event until the counter caught up. It never starts
-- before the caller's own events either: their id passes xmax while an older
-- transaction is open.
create or replace function "better_supabase"."outbox_register"(consumer text, types text[] default null, from_start boolean default false)
returns bigint
language sql
security definer
set search_path = ''
as $$
  insert into "better_supabase"."outbox_consumers" ("name", "cursor_xid", "cursor_position", "types")
  select consumer, start.xid, start.position, types
  from (select 1) one
  left join lateral (
    select e."xid" as xid, e."position" as position from "better_supabase"."outbox_events" e
    where not from_start
    order by e."xid" desc, e."position" desc
    limit 1
  ) latest on true
  left join lateral (
    select e."xid" as xid, e."position" as position from "better_supabase"."outbox_events" e
    where not from_start and e."xid" = pg_current_xact_id_if_assigned()
    order by e."position" desc
    limit 1
  ) mine on true
  cross join lateral (
    select v.xid, v.position from (values (least(coalesce(latest.xid, '0'), pg_snapshot_xmax(pg_current_snapshot())), coalesce(latest.position, 0)), (mine.xid, mine.position)) v (xid, position)
    where v.xid is not null
    order by v.xid desc, v.position desc
    limit 1
  ) start
  on conflict ("name") do update set "types" = excluded."types", "updated_at" = now()
  returning "cursor_position"
$$;

create or replace function "better_supabase"."outbox_has_work"()
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from "better_supabase"."outbox_consumers" c
    where (c."retry_at" is null or c."retry_at" <= now())
      and exists (select 1 from "better_supabase"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position"))
  )
$$;

-- Deletes a consumer and its cursor, so purge_outbox no longer waits for it.
create or replace function "better_supabase"."outbox_unregister"(consumer text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  delete from "better_supabase"."outbox_consumers" k where k."name" = consumer;
  return found;
end;
$$;

-- Leases the consumer to owner and returns its next events after the
-- cursor. Events of transactions still running are held back, and
-- events sort by (xid, position), so a transaction that commits late sorts
-- after the cursor and is never skipped. When no event matches the consumer's types,
-- the cursor moves past the settled events it scanned. After a failure
-- (outbox_fail) the consumer waits until retry_at, then claims one event at
-- a time, so the next failure belongs to that event.
create or replace function "better_supabase"."outbox_claim"(consumer text, owner text, max_events integer default 100, lease interval default '1 minute')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "better_supabase"."outbox_consumers";
  events jsonb;
  v_xmin xid8 := pg_snapshot_xmin(pg_current_snapshot());
begin
  update "better_supabase"."outbox_consumers" k
  set "lease_owner" = owner, "lease_expires_at" = now() + lease, "updated_at" = now()
  where k."name" = consumer
    and (k."lease_expires_at" is null or k."lease_expires_at" < now() or k."lease_owner" = owner)
    and (k."retry_at" is null or k."retry_at" <= now())
  returning k.* into c;
  if not found then
    if not exists (select 1 from "better_supabase"."outbox_consumers" k where k."name" = consumer) then
      raise exception 'Unknown outbox consumer %', consumer using errcode = 'P0002', hint = 'OUTBOX_UNKNOWN_CONSUMER';
    end if;
    return '[]';
  end if;
  select jsonb_agg(x.event order by x.n) into events
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."org_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, row_number() over (order by e."xid", e."position") as n
    from "better_supabase"."outbox_events" e
    where (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
      and e."xid" < v_xmin
      and (c."types" is null or exists (
        select 1 from unnest(c."types") p
        where p = '*' or p = e."type"
          or (right(p, 2) = '.*' and starts_with(e."type", left(p, -1)))
          or (left(p, 2) = '*.' and right(e."type", length(p) - 1) = substr(p, 2))
      ))
    order by e."xid", e."position"
    limit case when c."attempts" > 0 then 1 else max_events end
  ) x;
  if events is null then
    update "better_supabase"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "better_supabase"."outbox_events" e
      where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin
      order by e."xid" desc, e."position" desc
      limit 1
    )
    where k."name" = consumer
      and exists (select 1 from "better_supabase"."outbox_events" e where (e."xid", e."position") > (c."cursor_xid", c."cursor_position") and e."xid" < v_xmin);
  end if;
  return coalesce(events, '[]');
end;
$$;

-- Moves the cursor to the event at position upto (when given), clears the
-- failure count and releases the lease. False when owner no longer holds it.
create or replace function "better_supabase"."outbox_ack"(consumer text, owner text, upto bigint default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  update "better_supabase"."outbox_consumers" k
  set ("cursor_xid", "cursor_position") = (
      select e."xid", e."position" from "better_supabase"."outbox_events" e where e."position" = upto
    ),
    "attempts" = 0, "last_error" = null, "retry_at" = null,
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
    and upto is not null
    and exists (select 1 from "better_supabase"."outbox_events" e where e."position" = upto and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
  if found then
    return true;
  end if;
  update "better_supabase"."outbox_consumers" k
  set "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner;
  return found;
end;
$$;

-- Records a failed claim and releases the lease. The consumer waits
-- 2^attempts seconds (at most max_backoff) before its next claim. When the
-- claim held the one event at position failed and the consumer has failed
-- max_attempts times, the event goes to the dead letters and the cursor
-- moves past it. Returns 'retrying', 'dead', or null when owner no longer
-- holds the lease.
create or replace function "better_supabase"."outbox_fail"(
  consumer text,
  owner text,
  failed bigint default null,
  error text default null,
  max_attempts integer default 10,
  max_backoff interval default '10 minutes'
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c "better_supabase"."outbox_consumers";
begin
  update "better_supabase"."outbox_consumers" k
  set "attempts" = k."attempts" + 1, "last_error" = left(error, 4000),
    "lease_owner" = null, "lease_expires_at" = null, "updated_at" = now()
  where k."name" = consumer and k."lease_owner" = owner
  returning k.* into c;
  if not found then
    return null;
  end if;
  if failed is not null and c."attempts" >= greatest(coalesce(max_attempts, 10), 1) then
    insert into "better_supabase"."outbox_dead_letters" ("consumer", "position", "event_id", "type", "event", "attempts", "error")
    select consumer, e."position", e."id"::text, e."type", jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."org_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ), c."attempts", c."last_error"
    from "better_supabase"."outbox_events" e
    where e."position" = failed and (e."xid", e."position") > (c."cursor_xid", c."cursor_position")
    on conflict do nothing;
    update "better_supabase"."outbox_consumers" k
    set ("cursor_xid", "cursor_position") = (
        select e."xid", e."position" from "better_supabase"."outbox_events" e where e."position" = failed
      ),
      "attempts" = 0, "retry_at" = null
    where k."name" = consumer
      and exists (select 1 from "better_supabase"."outbox_events" e where e."position" = failed and (e."xid", e."position") > (k."cursor_xid", k."cursor_position"));
    if found then
      return 'dead';
    end if;
  end if;
  update "better_supabase"."outbox_consumers" k
  set "retry_at" = now() + least(
    coalesce(max_backoff, '10 minutes'),
    interval '1 second' * power(2, least(c."attempts", 20))
  )
  where k."name" = consumer;
  return 'retrying';
end;
$$;

-- A consumer's dead letters, newest first, with keyset paging (B5).

create or replace function "better_supabase"."outbox_dead_letters"(
  consumer text,
  max_rows integer default 100,
  before timestamptz default null,
  before_position bigint default null
)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'consumer', x."consumer",
    'position', x."position",
    'event', x."event",
    'attempts', x."attempts",
    'error', x."error",
    'dead_at', x."dead_at"
  ) order by x."dead_at" desc, x."position" desc), '[]')
  from (
    select * from "better_supabase"."outbox_dead_letters" d
    where d."consumer" = outbox_dead_letters.consumer
      and (
        outbox_dead_letters.before is null
        or (d."dead_at", d."position") < (outbox_dead_letters.before, coalesce(outbox_dead_letters.before_position, 9223372036854775807))
      )
    order by d."dead_at" desc, d."position" desc
    limit least(greatest(coalesce(max_rows, 100), 1), 1000)
  ) x
$$;


-- Replays a dead-lettered event once by re-emitting its payload and deleting the dead letter (B5).
create or replace function "better_supabase"."outbox_replay_dead_letter"(consumer text, dead_position bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row "better_supabase"."outbox_dead_letters"%rowtype;
  v_ev jsonb;
begin
  delete from "better_supabase"."outbox_dead_letters" d
    where d."consumer" = outbox_replay_dead_letter.consumer
      and d."position" = outbox_replay_dead_letter.dead_position
    returning * into v_row;
  if not found then
    return false;
  end if;
  v_ev := v_row."event";
  insert into "better_supabase"."outbox_events" ("type", "payload", "subject")
  values (
    coalesce(v_ev ->> 'type', 'replayed.event'),
    coalesce(v_ev -> 'data', v_ev -> 'payload', '{}'::jsonb), v_ev ->> 'subject'
  );
  return true;
end;
$$;

-- Kept events, by subject and type, oldest first.
create or replace function "better_supabase"."outbox_history"(subject text default null, event_type text default null, after bigint default 0, max_events integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.event order by x.position), '[]')
  from (
    select jsonb_build_object(
    'position', e."position",
    'id', e."id",
    'type', e."type",
    'payload', e."payload",
    'created_at', e."created_at",
    'source', e."source",
    'subject', e."subject",
    'tenant', e."org_id",
    'key', e."key",
    'actor_id', e."actor_id",
    'traceparent', e."traceparent",
    'tracestate', e."tracestate",
    'schema_version', e."schema_version",
    'causation_id', e."causation_id",
    'correlation_id', e."correlation_id"
  ) as event, e."position" as position
    from "better_supabase"."outbox_events" e
    where e."position" > "outbox_history".after
      and ("outbox_history".subject is null or e."subject" = "outbox_history".subject)
      and ("outbox_history".event_type is null or e."type" = "outbox_history".event_type)
    order by e."position"
    limit "outbox_history".max_events
  ) x
$$;

-- Deletes up to batch events older than older_than that every consumer has
-- passed, and returns how many, along with dead letters older than
-- older_than. With ignore_idle, a consumer that hasn't claimed for that long
-- no longer holds events back. Run it until it returns less than batch.
-- A null older_than or batch takes its default.
create or replace function "better_supabase"."purge_outbox"(older_than interval default '30 days', batch integer default 10000, ignore_idle interval default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_purged integer;
begin
  with active as (
    select k."cursor_xid", k."cursor_position" from "better_supabase"."outbox_consumers" k
    where ignore_idle is null or k."updated_at" >= now() - ignore_idle
  ),
  letters as (
    delete from "better_supabase"."outbox_dead_letters" x
    where x."dead_at" < now() - coalesce(older_than, '30 days'::interval)
  ),
  gone as (
    delete from "better_supabase"."outbox_events" e
    where e."id" in (
      select d."id" from "better_supabase"."outbox_events" d
      where d."created_at" < now() - coalesce(older_than, '30 days'::interval)
        and (
          not exists (select 1 from active)
          or (d."xid", d."position") <= (
            select a."cursor_xid", a."cursor_position" from active a
            order by a."cursor_xid", a."cursor_position"
            limit 1
          )
        )
      order by d."created_at"
      limit coalesce(batch, 10000)
    )
    returning 1
  )
  select count(*)::integer into v_purged from gone;
  return v_purged;
end;
$$;
revoke execute on function "better_supabase"."outbox_register"(text, text[], boolean) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_register"(text, text[], boolean) to service_role;
revoke execute on function "better_supabase"."outbox_unregister"(text) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_unregister"(text) to service_role;
revoke execute on function "better_supabase"."outbox_claim"(text, text, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_claim"(text, text, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_ack"(text, text, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_ack"(text, text, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_fail"(text, text, bigint, text, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_fail"(text, text, bigint, text, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_dead_letters"(text, integer, timestamptz, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_dead_letters"(text, integer, timestamptz, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_replay_dead_letter"(text, bigint) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_replay_dead_letter"(text, bigint) to service_role;
revoke execute on function "better_supabase"."outbox_history"(text, text, bigint, integer) from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_history"(text, text, bigint, integer) to service_role;
revoke execute on function "better_supabase"."purge_outbox"(interval, integer, interval) from public, anon, authenticated;
grant execute on function "better_supabase"."purge_outbox"(interval, integer, interval) to service_role;
revoke execute on function "better_supabase"."outbox_has_work"() from public, anon, authenticated;
grant execute on function "better_supabase"."outbox_has_work"() to service_role;

-- A row trigger that emits <prefix>.created, .updated and .deleted with the
-- row as payload. prefix defaults to the table name.
create or replace function "better_supabase"."outbox_row_event"()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  row_data jsonb := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  prefix text := coalesce(nullif(tg_argv[0], ''), tg_table_name);
  tenant_column text := nullif(tg_argv[1], '');
begin
  perform "better_supabase"."emit_event"(
    prefix || '.' || case tg_op when 'INSERT' then 'created' when 'UPDATE' then 'updated' else 'deleted' end,
    jsonb_build_object('table', tg_table_schema || '.' || tg_table_name, 'row', row_data),
    tg_table_name || '/' || coalesce(row_data ->> 'id', ''),
    case when tenant_column is null then null else row_data ->> tenant_column end,
    null,
    'better-supabase/track_events'
  );
  return null;
end;
$$;
revoke execute on function "better_supabase"."outbox_row_event"() from public, anon, authenticated;

create or replace function "better_supabase"."track_events"(target regclass, type_prefix text default null, tenant_column text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  execute format('drop trigger if exists "bsb_outbox_events" on %s', target);
  execute format('drop trigger if exists "bsb_outbox_events_update" on %s', target);
  execute format(
    'create trigger "bsb_outbox_events" after insert or delete on %s for each row execute function "better_supabase"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
  -- jsonb, not the row: a row comparison fails on columns without equality (json).
  execute format(
    'create trigger "bsb_outbox_events_update" after update on %s for each row when (to_jsonb(old) is distinct from to_jsonb(new)) execute function "better_supabase"."outbox_row_event"(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
end;
$$;
revoke execute on function "better_supabase"."track_events"(regclass, text, text) from public, anon, authenticated;
-- Wakes listenForWork (better-supabase/postgres) on channel better_supabase_work.
create or replace function "better_supabase"."outbox_notify"()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from new_rows) then
    perform pg_catalog.pg_notify('better_supabase_work', '{"kind":"outbox"}');
  end if;
  return null;
end;
$$;
revoke all on function "better_supabase"."outbox_notify"() from public;
create or replace trigger bsb_notify_work
  after insert on "better_supabase"."outbox_events"
  referencing new table as new_rows
  for each statement execute function "better_supabase"."outbox_notify"();

-- ==== tenant column renamed: data supabase/better-supabase-data/900_better_supabase_023_outbox.sql
-- better-supabase module: outbox
-- @bsb-block-data outbox
-- @bsb-hash sha256:48483668b4b2e5dee5403e6e5f9284ce6c062d512935d241cefd877d78a0f91d
-- Rows and settings a schema diff doesn't capture. Run `better-supabase add --adopt`
-- after the schema migration to put them in a migration.
-- Managed by `better-supabase add`; re-running it rewrites this file unless it was edited by hand.
-- Change it through `blocks` in better-supabase.config.ts and the module's SQL hooks.

insert into better_supabase.blocks (name, version, mode)
values ('outbox', 8, 'managed')
on conflict (name) do update
  set version = excluded.version, mode = excluded.mode, updated_at = now();
