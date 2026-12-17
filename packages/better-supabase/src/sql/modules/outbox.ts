import type { BlockSqlContext, BlockSqlNames } from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { CAUSE_SETTINGS } from "../../core/event-cause-sql.ts";
import { CAUSE_HEADERS } from "../../core/event-cause.ts";
import { sqlString } from "../../core/template.ts";
import { requireTouched } from "../record-guard.ts";
import {
  defaultPartition,
  defaultPartitionName,
  dropExpiredPartitions,
  fail,
  lockTable,
  MONTHLY_PARTITIONS,
  notDistinct,
  pageSize,
  PARTITION_VARIABLES,
  raise,
  registerPartitions,
  schemaPreamble,
  SERVICE_CALLER,
  triggerGrant,
} from "../shared.ts";
import {
  ENVELOPE_UPGRADE,
  envelopeColumns,
  envelopeJson,
  envelopeSql,
} from "./outbox-envelope.ts";
import { workNotifyFunction, workNotifyTrigger } from "./work-notify.ts";

/** The largest event payload, in bytes of its JSON text. */
const OUTBOX_PAYLOAD_LIMIT = 65_536;

const NAMES: BlockSqlNames = {
  options: [
    "defaultSource",
    "emitRoles",
    "blockSource",
    "partitioned",
    "retention",
    "settle",
    "isolateTenants",
    "keyRetention",
  ],
  tables: {
    events: {
      name: "outbox_events",
      app: { unused: () => ["xid"] },
      // No user export: an actor's events describe other members too.
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        position: "position",
        type: "type",
        source: "source",
        subject: "subject",
        tenant: "tenant_id",
        key: "key",
        payload: "payload",
        actor: "actor_id",
        createdAt: "created_at",
        xid: "xid",
        traceparent: "traceparent",
        tracestate: "tracestate",
        schemaVersion: "schema_version",
        causation: "causation_id",
        correlation: "correlation_id",
      },
      optional: [
        "source",
        "subject",
        "tenant",
        "key",
        "actor",
        "xid",
        "traceparent",
        "tracestate",
        "schemaVersion",
        "causation",
        "correlation",
      ],
    },
    consumers: {
      name: "outbox_consumers",
      app: {},
      columns: {
        name: "name",
        cursorXid: "cursor_xid",
        cursor: "cursor_position",
        types: "types",
        leaseOwner: "lease_owner",
        leaseUntil: "lease_expires_at",
        attempts: "attempts",
        lastError: "last_error",
        retryAt: "retry_at",
        updatedAt: "updated_at",
      },
    },
    deadLetters: {
      name: "outbox_dead_letters",
      app: {},
      columns: {
        consumer: "consumer",
        position: "position",
        eventId: "event_id",
        type: "type",
        event: "event",
        attempts: "attempts",
        error: "error",
        deadAt: "dead_at",
      },
    },
  },
  hooks: [],
};

interface Names {
  readonly t: string;
  readonly c: string;
  readonly d: string;
  readonly e: (logical: string) => string;
  readonly k: (logical: string) => string;
  readonly x: (logical: string) => string;
  readonly has: (logical: string) => boolean;
  /** The managed events table is partitioned by month on `created_at`. */
  readonly partitioned: boolean;
}

function names(ctx: BlockSqlContext): Names {
  return {
    t: ctx.table("events"),
    c: ctx.table("consumers"),
    d: ctx.table("deadLetters"),
    e: (logical) => ctx.col("events", logical),
    k: (logical) => ctx.col("consumers", logical),
    x: (logical) => ctx.col("deadLetters", logical),
    has: (logical) => ctx.has("events", logical),
    partitioned: ctx.owns("events") && ctx.flag("partitioned", false),
  };
}

// Cursors and dead letters are module state no app has yet, so the block
// creates them over the app's events table too.
function consumersTable(n: Names): string {
  return `
create table if not exists ${n.c} (
  ${n.k("name")} text primary key,
  -- The last event passed, ordered by (transaction id, position). Without
  -- the xid column, cursor_xid stays 0 and the position alone orders.
  ${n.k("cursorXid")} xid8 not null default '0',
  ${n.k("cursor")} bigint not null default 0,
  -- Type patterns ('organization.*', 'invoice.paid'); null takes every event.
  ${n.k("types")} text[],
  ${n.k("leaseOwner")} text,
  ${n.k("leaseUntil")} timestamptz,
  -- Failed claims in a row since the cursor last moved, and when to try again.
  ${n.k("attempts")} integer not null default 0,
  ${n.k("lastError")} text,
  ${n.k("retryAt")} timestamptz,
  ${n.k("updatedAt")} timestamptz not null default now()
);
alter table ${n.c} add column if not exists ${n.k("attempts")} integer not null default 0;
alter table ${n.c} add column if not exists ${n.k("lastError")} text;
alter table ${n.c} add column if not exists ${n.k("retryAt")} timestamptz;
${lockTable(n.c)}

-- Events a consumer skipped after max_attempts failures, with a copy of the
-- event, so one bad event can't stop the consumer.
create table if not exists ${n.d} (
  ${n.x("consumer")} text not null references ${n.c} (${n.k("name")}) on delete cascade,
  ${n.x("position")} bigint not null,
  ${n.x("eventId")} text not null,
  ${n.x("type")} text not null,
  ${n.x("event")} jsonb not null,
  ${n.x("attempts")} integer not null,
  ${n.x("error")} text,
  ${n.x("deadAt")} timestamptz not null default now(),
  primary key (${n.x("consumer")}, ${n.x("position")})
);
create index if not exists outbox_dead_letters_dead_at_idx on ${n.d} (${n.x("deadAt")});
${lockTable(n.d)}
create table if not exists ${n.d.split(".")[0]}.outbox_consumer_tenants (
  consumer text not null,
  tenant_id text not null,
  attempts integer not null default 0,
  retry_at timestamptz,
  last_error text,
  updated_at timestamptz not null default now(),
  primary key (consumer, tenant_id)
);
${lockTable(`${n.d.split(".")[0]}.outbox_consumer_tenants`)}
create table if not exists ${n.d.split(".")[0]}.outbox_keys (
  event_key text primary key,
  created_at timestamptz not null default now()
);
create index if not exists outbox_keys_created_at_idx on ${n.d.split(".")[0]}.outbox_keys (created_at);
${lockTable(`${n.d.split(".")[0]}.outbox_keys`)}
`;
}

/**
 * Over the app's events table the block adds the xid column; existing rows get
 * the migration's transaction id.
 */
function adoptXid(n: Names): string {
  if (!n.has("xid")) {
    return "";
  }

  return `
alter table ${n.t} add column if not exists ${n.e("xid")} xid8 not null default pg_current_xact_id();
create index if not exists outbox_events_xid_idx on ${n.t} (${n.e("xid")}, ${n.e("position")});`;
}

/**
 * The xid orders the outbox and decides when an event is settled, so a row
 * always carries its writing transaction's id, whatever an insert names.
 */
function stampXid(ctx: BlockSqlContext, n: Names): string {
  if (!n.has("xid")) {
    return "";
  }

  const fn = ctx.fn("outbox_stamp_xid");
  const trigger = ctx.trigger("outbox_stamp_xid");

  return `
create or replace function ${fn}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    new.${n.e("xid")} := pg_current_xact_id();
  else
    new.${n.e("xid")} := old.${n.e("xid")};
  end if;
  return new;
end;
$$;
${triggerGrant(`${fn}()`)}
drop trigger if exists ${trigger} on ${n.t};
create trigger ${trigger} before insert or update of ${n.e("xid")} on ${n.t}
for each row execute function ${fn}();`;
}

function tables(ctx: BlockSqlContext, n: Names): string {
  if (!ctx.owns("events")) {
    // outbox_ack, outbox_fail and outbox_history find an event by position.
    return `${adoptXid(n)}
create index if not exists outbox_events_position_idx on ${n.t} (${n.e("position")});${stampXid(ctx, n)}${consumersTable(n)}`;
  }

  const samePosition = n.e("position") === n.e("id");
  const sequence = `${ctx.schema}.${ctx.naming.rename("outbox_events_position_seq")}`;
  const next = `bigint not null default nextval('${sequence}')`;

  const keyColumns = n.partitioned
    ? samePosition
      ? [`${n.e("id")} ${next}`]
      : [
          `${n.e("id")} uuid not null default gen_random_uuid()`,
          `${n.e("position")} ${next}`,
        ]
    : samePosition
      ? [`${n.e("id")} bigint generated always as identity primary key`]
      : [
          `${n.e("id")} uuid primary key default gen_random_uuid()`,
          `${n.e("position")} bigint generated always as identity unique`,
        ];

  const columns = [
    ...keyColumns,
    `${n.e("type")} text not null`,
    n.has("source") ? `${n.e("source")} text` : undefined,
    n.has("subject") ? `${n.e("subject")} text` : undefined,
    n.has("tenant") ? `${n.e("tenant")} ${ctx.idType}` : undefined,
    n.has("key") ? `${n.e("key")} text` : undefined,
    `${n.e("payload")} jsonb not null default '{}'`,
    n.has("actor") ? `${n.e("actor")} uuid` : undefined,
    // W3C Trace Context of the request that emitted the event.
    n.has("traceparent") ? `${n.e("traceparent")} text` : undefined,
    n.has("tracestate") ? `${n.e("tracestate")} text` : undefined,
    ...envelopeColumns(ctx),
    `${n.e("createdAt")} timestamptz not null default now()`,
    n.has("xid")
      ? `${n.e("xid")} xid8 not null default pg_current_xact_id()`
      : undefined,
    n.partitioned
      ? `primary key (${n.e("id")}, ${n.e("createdAt")})`
      : undefined,
  ].filter((line) => line !== undefined);

  const unique = n.partitioned ? "" : "unique ";

  const keyIndex = n.has("key")
    ? n.has("tenant")
      ? `\ncreate ${unique}index if not exists outbox_events_key_idx on ${n.t} (${n.e("key")}, ${n.e("tenant")}) nulls not distinct where ${n.e("key")} is not null;`
      : `\ncreate ${unique}index if not exists outbox_events_key_idx on ${n.t} (${n.e("key")}) where ${n.e("key")} is not null;`
    : "";

  const subjectIndex = n.has("subject")
    ? `\ncreate index if not exists outbox_events_subject_idx on ${n.t} (${n.e("subject")}, ${n.e("position")});`
    : "";

  const fallback = defaultPartitionName(ctx.tableName("events"));

  const head = n.partitioned
    ? `
create sequence if not exists ${sequence};
create table if not exists ${n.t} (
  ${columns.join(",\n  ")}
) partition by range (${n.e("createdAt")});
${defaultPartition(n.t, fallback)}${
        samePosition
          ? ""
          : `\ncreate index if not exists outbox_events_position_idx on ${n.t} (${n.e("position")});`
      }`
    : `
create table if not exists ${n.t} (
  ${columns.join(",\n  ")}
);`;

  return `${head}${keyIndex}${subjectIndex}
create index if not exists outbox_events_type_idx on ${n.t} (${n.e("type")}, ${n.e("position")});
create index if not exists outbox_events_created_idx on ${n.t} (${n.e("createdAt")});${
    n.has("xid")
      ? `\ncreate index if not exists outbox_events_xid_idx on ${n.t} (${n.e("xid")}, ${n.e("position")});`
      : ""
  }${stampXid(ctx, n)}
${lockTable(n.t)}${
    n.partitioned
      ? `
revoke all on sequence ${sequence} from public, anon, authenticated;

${MONTHLY_PARTITIONS}
${registerPartitions(n.t)}`
      : ""
  }
${consumersTable(n)}`;
}

function eventJson(ctx: BlockSqlContext, n: Names, row: string): string {
  const optional = (logical: string, key: string) =>
    n.has(logical) ? `,\n    '${key}', ${row}.${n.e(logical)}` : "";

  return `jsonb_build_object(
    'position', ${row}.${n.e("position")},
    'id', ${row}.${n.e("id")},
    'type', ${row}.${n.e("type")},
    'payload', ${row}.${n.e("payload")},
    'created_at', ${row}.${n.e("createdAt")}${optional("source", "source")}${optional("subject", "subject")}${optional("tenant", "tenant")}${optional("key", "key")}${optional("actor", "actor_id")}${optional("traceparent", "traceparent")}${optional("tracestate", "tracestate")}${envelopeJson(ctx, row)}
  )`;
}

function emit(ctx: BlockSqlContext, n: Names): string {
  const insert: (readonly [string, string])[] = [
    [n.e("type"), "event_type"],
    [n.e("payload"), "coalesce(payload, '{}')"],
  ];

  if (n.has("source")) {
    const fallback = ctx.text("defaultSource", "");
    insert.push([
      n.e("source"),
      fallback ? `coalesce(source, ${sqlString(fallback)})` : "source",
    ]);
  }

  if (n.has("subject")) {
    insert.push([n.e("subject"), "coalesce(subject, payload ->> 'subject')"]);
  }

  if (n.has("tenant")) {
    insert.push([n.e("tenant"), `tenant::${ctx.idType}`]);
  }

  if (n.has("key")) {
    insert.push([n.e("key"), "key"]);
  }

  if (n.has("actor")) {
    insert.push([n.e("actor"), "auth.uid()"]);
  }

  if (n.has("traceparent")) {
    insert.push([n.e("traceparent"), "v_traceparent"]);
  }

  if (n.has("tracestate")) {
    insert.push([n.e("tracestate"), "v_tracestate"]);
  }

  const envelope = envelopeSql(ctx);

  insert.push(...envelope.insert);

  const sameTenant = n.has("tenant")
    ? ` and ${notDistinct(`e.${n.e("tenant")}`, `tenant::${ctx.idType}`)}`
    : "";

  // A partitioned table has no unique key index, so the same key waits here.
  const lock = n.partitioned
    ? `
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext(${sqlString(n.t)}), pg_catalog.hashtext(coalesce(tenant, '') || ':' || key));`
    : "";

  const existing = n.has("key")
    ? `
  if key is not null then${lock}
    select e.${n.e("id")}::text into found_id from ${n.t} e
    where e.${n.e("key")} = key${sameTenant};
    if found_id is not null then
      return found_id;
    end if;
  end if;`
    : "";

  const retry = n.has("key")
    ? `
  if found_id is null then
    -- Another transaction emitted the same key first.
    select e.${n.e("id")}::text into found_id from ${n.t} e
    where e.${n.e("key")} = key${sameTenant};
  end if;`
    : "";

  const roles = ctx.list("emitRoles", ["service_role"]);

  for (const role of roles) {
    if (!/^[a-z_][a-z0-9_]*$/.test(role)) {
      throw new TypeError(
        `blocks.outbox.options.emitRoles: "${role}" is not a role name`,
      );
    }
  }

  const before = `${ctx.fn("emit_event")}(text, jsonb, text, text, text, text, text, text)`;
  const signature = `${ctx.fn("emit_event")}(text, jsonb, text, text, text, text, text, text, integer, text, text)`;

  return `
-- create or replace can't change the return type or the arguments of an
-- earlier install.
drop function if exists ${ctx.fn("emit_event")}(text, jsonb, text, text, text, text);
drop function if exists ${before};
drop function if exists ${signature};
-- Appends an event in the caller's transaction, so it exists only if the
-- transaction commits, and returns its id. A repeated key (per tenant)
-- returns the first event's id. The payload is at most ${OUTBOX_PAYLOAD_LIMIT} bytes as JSON.
-- traceparent and tracestate (W3C Trace Context) default to the request
-- headers PostgREST exposes; a malformed traceparent is dropped, not refused.
-- causation_id is the id of the event that caused this one and correlation_id
-- the id of the chain both belong to. They default to the transaction settings
-- ${CAUSE_SETTINGS.causation} and ${CAUSE_SETTINGS.correlation}, then, for the
-- service role only, to the request headers ${CAUSE_HEADERS.causation} and
-- ${CAUSE_HEADERS.correlation}. Without a correlation_id an event joins its
-- cause's chain. schema_version is null for version 1 of the event's schema.
create or replace function ${ctx.fn("emit_event")}(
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
  v_service boolean := ${SERVICE_CALLER};${envelope.declare}
begin
  if event_type is null or btrim(event_type) = '' then
    ${fail("OUTBOX_TYPE_REQUIRED", "An event needs a type", "22023")}
  end if;
  if octet_length(coalesce(payload, '{}')::text) > ${OUTBOX_PAYLOAD_LIMIT} then
    ${fail("OUTBOX_PAYLOAD_TOO_LARGE", `An event payload is at most ${OUTBOX_PAYLOAD_LIMIT} bytes; store the data and send its id`, "22023")}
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
  end if;${existing}${envelope.resolve}
  insert into ${n.t} (${insert.map(([column]) => column).join(", ")})
  values (${insert.map(([, value]) => value).join(", ")})
  on conflict do nothing
  returning ${n.e("id")}::text into found_id;${retry}
  return found_id;
end;
$$;
revoke execute on function ${signature} from public, anon, authenticated;
grant execute on function ${signature} to ${[...new Set(["service_role", ...roles])].join(", ")};`;
}

function consumers(ctx: BlockSqlContext, n: Names): string {
  const byXid = n.has("xid");
  const settle = ctx.text("settle", "5 seconds");

  if (!byXid && /^\s*0+(\.0+)?\s*[a-z]*\s*$/i.test(settle)) {
    throw new TypeError(
      "blocks.outbox.options.settle must be longer than zero: without the xid column it is how long a slow commit has to show up",
    );
  }

  const pos = (row: string) => `${row}.${n.e("position")}`;

  // (xid, position) when the xid column exists, else the position alone.
  const key = (row: string) =>
    byXid ? `(${row}.${n.e("xid")}, ${pos(row)})` : pos(row);

  const cursor = (row: string) =>
    byXid
      ? `(${row}.${n.k("cursorXid")}, ${row}.${n.k("cursor")})`
      : `${row}.${n.k("cursor")}`;

  const order = (row: string, direction = "") =>
    byXid
      ? `${row}.${n.e("xid")}${direction}, ${pos(row)}${direction}`
      : `${pos(row)}${direction}`;

  // One xmin for the whole claim: each statement takes its own snapshot, and
  // an event that commits between them must not be passed over.
  const settled = byXid
    ? `e.${n.e("xid")} < v_xmin`
    : `e.${n.e("createdAt")} < now() - ${sqlString(settle)}::interval`;

  const xidOf = (row: string) => (byXid ? `${row}.${n.e("xid")}` : `'0'::xid8`);

  const matches = `(c.${n.k("types")} is null or exists (
        select 1 from unnest(c.${n.k("types")}) p
        where p = '*' or p = e.${n.e("type")}
          or (right(p, 2) = '.*' and starts_with(e.${n.e("type")}, left(p, -1)))
          or (left(p, 2) = '*.' and right(e.${n.e("type")}, length(p) - 1) = substr(p, 2))
      ))`;

  const history = ctx.fn("outbox_history").split(".").at(-1);

  const subjectFilter = n.has("subject")
    ? `(${history}.subject is null or e.${n.e("subject")} = ${history}.subject)`
    : `${history}.subject is null`;

  const service = (fn: string, args: string) =>
    `revoke execute on function ${ctx.fn(fn)}(${args}) from public, anon, authenticated;
grant execute on function ${ctx.fn(fn)}(${args}) to service_role;`;

  const retention = sqlString(ctx.text("retention", "30 days"));

  return `
drop function if exists ${ctx.fn("purge_outbox")}(interval);

-- Registers a consumer. A new one starts after the latest event, or at the
-- first with from_start. Registering again changes only its types. The start
-- never passes the snapshot's xmax: an event stamped with a transaction id the
-- database has not reached (rows restored from another database) would
-- otherwise hide every new event until the counter caught up. It never starts
-- before the caller's own events either: their id passes xmax while an older
-- transaction is open.
create or replace function ${ctx.fn("outbox_register")}(consumer text, types text[] default null, from_start boolean default false)
returns bigint
language sql
security definer
set search_path = ''
as $$
  insert into ${n.c} (${n.k("name")}, ${n.k("cursorXid")}, ${n.k("cursor")}, ${n.k("types")})
  select consumer, start.xid, start.position, types
  from (select 1) one
  left join lateral (
    select ${xidOf("e")} as xid, ${pos("e")} as position from ${n.t} e
    where not from_start
    order by ${order("e", " desc")}
    limit 1
  ) latest on true${
    byXid
      ? `
  left join lateral (
    select e.${n.e("xid")} as xid, ${pos("e")} as position from ${n.t} e
    where not from_start and e.${n.e("xid")} = pg_current_xact_id_if_assigned()
    order by ${pos("e")} desc
    limit 1
  ) mine on true`
      : ""
  }
  cross join lateral (
    select v.xid, v.position from (values (least(coalesce(latest.xid, '0'), pg_snapshot_xmax(pg_current_snapshot())), coalesce(latest.position, 0))${byXid ? ", (mine.xid, mine.position)" : ""}) v (xid, position)
    where v.xid is not null
    order by v.xid desc, v.position desc
    limit 1
  ) start
  on conflict (${n.k("name")}) do update set ${n.k("types")} = excluded.${n.k("types")}, ${n.k("updatedAt")} = now()
  returning ${n.k("cursor")}
$$;

create or replace function ${ctx.fn("outbox_has_work")}()
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (
    select 1 from ${n.c} c
    where (c.${n.k("retryAt")} is null or c.${n.k("retryAt")} <= now())
      and exists (select 1 from ${n.t} e where ${key("e")} > ${cursor("c")})
  )
$$;

-- Deletes a consumer and its cursor, so purge_outbox no longer waits for it.
create or replace function ${ctx.fn("outbox_unregister")}(consumer text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  delete from ${n.c} k where k.${n.k("name")} = consumer;
  return found;
end;
$$;

-- Leases the consumer to owner and returns its next events after the
-- cursor. ${
    byXid
      ? `Events of transactions still running are held back, and
-- events sort by (xid, position), so a transaction that commits late sorts
-- after the cursor and is never skipped.`
      : `Events newer than the settle interval are held back for
-- slow commits.`
  } When no event matches the consumer's types,
-- the cursor moves past the settled events it scanned. After a failure
-- (outbox_fail) the consumer waits until retry_at, then claims one event at
-- a time, so the next failure belongs to that event.
create or replace function ${ctx.fn("outbox_claim")}(consumer text, owner text, max_events integer default 100, lease interval default '1 minute')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  c ${n.c};
  events jsonb;${byXid ? "\n  v_xmin xid8 := pg_snapshot_xmin(pg_current_snapshot());" : ""}
begin
  ${requireTouched(
    `update ${n.c} k
  set ${n.k("leaseOwner")} = owner, ${n.k("leaseUntil")} = now() + lease, ${n.k("updatedAt")} = now()
  where k.${n.k("name")} = consumer
    and (k.${n.k("leaseUntil")} is null or k.${n.k("leaseUntil")} < now() or k.${n.k("leaseOwner")} = owner)
    and (k.${n.k("retryAt")} is null or k.${n.k("retryAt")} <= now())
  returning k.* into c;`,
    `if not exists (select 1 from ${n.c} k where k.${n.k("name")} = consumer) then
      ${raise("Unknown outbox consumer %", "P0002", "OUTBOX_UNKNOWN_CONSUMER", "consumer")}
    end if;
    return '[]';`,
  )}
  select jsonb_agg(x.event order by x.n) into events
  from (
    select ${eventJson(ctx, n, "e")} as event, row_number() over (order by ${order("e")}) as n
    from ${n.t} e
    where ${key("e")} > ${cursor("c")}
      and ${settled}
      and ${matches}
    order by ${order("e")}
    limit case when c.${n.k("attempts")} > 0 then 1 else max_events end
  ) x;
  if events is null then
    update ${n.c} k
    set (${n.k("cursorXid")}, ${n.k("cursor")}) = (
      select ${xidOf("e")}, ${pos("e")} from ${n.t} e
      where ${key("e")} > ${cursor("c")} and ${settled}
      order by ${order("e", " desc")}
      limit 1
    )
    where k.${n.k("name")} = consumer
      and exists (select 1 from ${n.t} e where ${key("e")} > ${cursor("c")} and ${settled});
  end if;
  return coalesce(events, '[]');
end;
$$;

-- Moves the cursor to the event at position upto (when given), clears the
-- failure count and releases the lease. False when owner no longer holds it.
create or replace function ${ctx.fn("outbox_ack")}(consumer text, owner text, upto bigint default null)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_variable
begin
  update ${n.c} k
  set (${n.k("cursorXid")}, ${n.k("cursor")}) = (
      select ${xidOf("e")}, ${pos("e")} from ${n.t} e where ${pos("e")} = upto
    ),
    ${n.k("attempts")} = 0, ${n.k("lastError")} = null, ${n.k("retryAt")} = null,
    ${n.k("leaseOwner")} = null, ${n.k("leaseUntil")} = null, ${n.k("updatedAt")} = now()
  where k.${n.k("name")} = consumer and k.${n.k("leaseOwner")} = owner
    and upto is not null
    and exists (select 1 from ${n.t} e where ${pos("e")} = upto and ${key("e")} > ${cursor("k")});
  if found then
    return true;
  end if;
  update ${n.c} k
  set ${n.k("leaseOwner")} = null, ${n.k("leaseUntil")} = null, ${n.k("updatedAt")} = now()
  where k.${n.k("name")} = consumer and k.${n.k("leaseOwner")} = owner;
  return found;
end;
$$;

-- Records a failed claim and releases the lease. The consumer waits
-- 2^attempts seconds (at most max_backoff) before its next claim. When the
-- claim held the one event at position failed and the consumer has failed
-- max_attempts times, the event goes to the dead letters and the cursor
-- moves past it. Returns 'retrying', 'dead', or null when owner no longer
-- holds the lease.
create or replace function ${ctx.fn("outbox_fail")}(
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
  c ${n.c};
begin
  ${requireTouched(
    `update ${n.c} k
  set ${n.k("attempts")} = k.${n.k("attempts")} + 1, ${n.k("lastError")} = left(error, 4000),
    ${n.k("leaseOwner")} = null, ${n.k("leaseUntil")} = null, ${n.k("updatedAt")} = now()
  where k.${n.k("name")} = consumer and k.${n.k("leaseOwner")} = owner
  returning k.* into c;`,
    "return null;",
  )}
  if failed is not null and c.${n.k("attempts")} >= greatest(coalesce(max_attempts, 10), 1) then
    insert into ${n.d} (${n.x("consumer")}, ${n.x("position")}, ${n.x("eventId")}, ${n.x("type")}, ${n.x("event")}, ${n.x("attempts")}, ${n.x("error")})
    select consumer, ${pos("e")}, e.${n.e("id")}::text, e.${n.e("type")}, ${eventJson(ctx, n, "e")}, c.${n.k("attempts")}, c.${n.k("lastError")}
    from ${n.t} e
    where ${pos("e")} = failed and ${key("e")} > ${cursor("c")}
    on conflict do nothing;
    update ${n.c} k
    set (${n.k("cursorXid")}, ${n.k("cursor")}) = (
        select ${xidOf("e")}, ${pos("e")} from ${n.t} e where ${pos("e")} = failed
      ),
      ${n.k("attempts")} = 0, ${n.k("retryAt")} = null
    where k.${n.k("name")} = consumer
      and exists (select 1 from ${n.t} e where ${pos("e")} = failed and ${key("e")} > ${cursor("k")});
    if found then
      return 'dead';
    end if;
  end if;
  update ${n.c} k
  set ${n.k("retryAt")} = now() + least(
    coalesce(max_backoff, '10 minutes'),
    interval '1 second' * power(2, least(c.${n.k("attempts")}, 20))
  )
  where k.${n.k("name")} = consumer;
  return 'retrying';
end;
$$;

-- A consumer's dead letters, newest first, with keyset paging (B5).
drop function if exists ${ctx.fn("outbox_dead_letters")}(text, integer);
create or replace function ${ctx.fn("outbox_dead_letters")}(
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
    'consumer', x.${n.x("consumer")},
    'position', x.${n.x("position")},
    'event', x.${n.x("event")},
    'attempts', x.${n.x("attempts")},
    'error', x.${n.x("error")},
    'dead_at', x.${n.x("deadAt")}
  ) order by x.${n.x("deadAt")} desc, x.${n.x("position")} desc), '[]')
  from (
    select * from ${n.d} d
    where d.${n.x("consumer")} = outbox_dead_letters.consumer
      and (
        outbox_dead_letters.before is null
        or (d.${n.x("deadAt")}, d.${n.x("position")}) < (outbox_dead_letters.before, coalesce(outbox_dead_letters.before_position, 9223372036854775807))
      )
    order by d.${n.x("deadAt")} desc, d.${n.x("position")} desc
    limit ${pageSize("max_rows", 100, 1000)}
  ) x
$$;

-- Replays a dead-lettered event once by re-emitting its payload and deleting the dead letter (B5).
create or replace function ${ctx.fn("outbox_replay_dead_letter")}(consumer text, dead_position bigint)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${n.d}%rowtype;
  v_ev jsonb;
begin
  delete from ${n.d} d
    where d.${n.x("consumer")} = outbox_replay_dead_letter.consumer
      and d.${n.x("position")} = outbox_replay_dead_letter.dead_position
    returning * into v_row;
  if not found then
    return false;
  end if;
  v_ev := v_row.${n.x("event")};
  insert into ${n.t} (${n.e("type")}, ${n.e("payload")}${n.has("subject") ? `, ${n.e("subject")}` : ""})
  values (
    coalesce(v_ev ->> 'type', 'replayed.event'),
    coalesce(v_ev -> 'data', v_ev -> 'payload', '{}'::jsonb)${n.has("subject") ? `, v_ev ->> 'subject'` : ""}
  );
  return true;
end;
$$;

-- Kept events, by subject and type, oldest first.
create or replace function ${ctx.fn("outbox_history")}(subject text default null, event_type text default null, after bigint default 0, max_events integer default 100)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(x.event order by x.position), '[]')
  from (
    select ${eventJson(ctx, n, "e")} as event, e.${n.e("position")} as position
    from ${n.t} e
    where e.${n.e("position")} > ${history}.after
      and ${subjectFilter}
      and (${history}.event_type is null or e.${n.e("type")} = ${history}.event_type)
    order by e.${n.e("position")}
    limit ${history}.max_events
  ) x
$$;

-- Deletes up to batch events older than older_than that every consumer has
-- passed, and returns how many, along with dead letters older than
-- older_than. With ignore_idle, a consumer that hasn't claimed for that long
-- no longer holds events back. Run it until it returns less than batch.
-- A null older_than or batch takes its default.
create or replace function ${ctx.fn("purge_outbox")}(older_than interval default ${retention}, batch integer default 10000, ignore_idle interval default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_purged integer;${
    n.partitioned
      ? `
  v_dropped integer := 0;
  v_waiting boolean;${byXid ? "\n  v_min_xid xid8;" : ""}
  v_min_cursor bigint;${PARTITION_VARIABLES}`
      : ""
  }
begin${
    n.partitioned
      ? `
  -- Whole months past retention go at once, unless an active consumer has
  -- yet to pass one of their events.
  select ${byXid ? `k.${n.k("cursorXid")}, ` : ""}k.${n.k("cursor")}
  into ${byXid ? "v_min_xid, " : ""}v_min_cursor
  from ${n.c} k
  where ignore_idle is null or k.${n.k("updatedAt")} >= now() - ignore_idle
  order by ${byXid ? `k.${n.k("cursorXid")}, ` : ""}k.${n.k("cursor")}
  limit 1;
  v_waiting := found;
  ${dropExpiredPartitions({
    table: n.t,
    cutoff: ctx.cutoff(
      "outbox",
      `coalesce(older_than, ${retention}::interval)`,
    ),
    purged: "v_dropped",
    busy: byXid
      ? `$1 and (p.${n.e("xid")}, p.${n.e("position")}) > ($2, $3)`
      : `$1 and p.${n.e("position")} > $2`,
    using: byXid
      ? ["v_waiting", "v_min_xid", "v_min_cursor"]
      : ["v_waiting", "v_min_cursor"],
  })}`
      : ""
  }
  with active as (
    select ${byXid ? `k.${n.k("cursorXid")}, ` : ""}k.${n.k("cursor")} from ${n.c} k
    where ignore_idle is null or k.${n.k("updatedAt")} >= now() - ignore_idle
  ),
  letters as (
    delete from ${n.d} x
    where ${ctx.expired("outbox", { at: `x.${n.x("deadAt")}`, tenant: "null", fallback: `coalesce(older_than, ${retention}::interval)` })}
  ),
  gone as (
    delete from ${n.t} e
    where e.${n.e("id")} in (
      select d.${n.e("id")} from ${n.t} d
      where ${ctx.expired("outbox", { at: `d.${n.e("createdAt")}`, tenant: n.has("tenant") ? `d.${n.e("tenant")}` : "null", fallback: `coalesce(older_than, ${retention}::interval)` })}
        and (
          not exists (select 1 from active)
          or ${key("d")} <= (
            select ${byXid ? `a.${n.k("cursorXid")}, ` : ""}a.${n.k("cursor")} from active a
            order by ${byXid ? `a.${n.k("cursorXid")}, ` : ""}a.${n.k("cursor")}
            limit 1
          )
        )
      order by d.${n.e("createdAt")}
      limit coalesce(batch, 10000)
    )
    returning 1
  )
  select count(*)::integer into v_purged from gone;
  return v_purged${n.partitioned ? " + v_dropped" : ""};
end;
$$;
${service("outbox_register", "text, text[], boolean")}
${service("outbox_unregister", "text")}
${service("outbox_claim", "text, text, integer, interval")}
${service("outbox_ack", "text, text, bigint")}
${service("outbox_fail", "text, text, bigint, text, integer, interval")}
${service("outbox_dead_letters", "text, integer, timestamptz, bigint")}
${service("outbox_replay_dead_letter", "text, bigint")}
${service("outbox_history", "text, text, bigint, integer")}
${service("purge_outbox", "interval, integer, interval")}
${service("outbox_has_work", "")}`;
}

function tracking(ctx: BlockSqlContext): string {
  const trigger = ctx.trigger("outbox_events");
  const updateTrigger = ctx.trigger("outbox_events_update");
  const run = ctx.fn("outbox_row_event").replaceAll("%", "%%");

  return `
-- A row trigger that emits <prefix>.created, .updated and .deleted with the
-- row as payload. prefix defaults to the table name.
create or replace function ${ctx.fn("outbox_row_event")}()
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
  perform ${ctx.fn("emit_event")}(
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
${triggerGrant(`${ctx.fn("outbox_row_event")}()`)}

create or replace function ${ctx.fn("track_events")}(target regclass, type_prefix text default null, tenant_column text default null)
returns void
language plpgsql
set search_path = ''
as $$
begin
  execute format('drop trigger if exists ${trigger.replaceAll("%", "%%")} on %s', target);
  execute format('drop trigger if exists ${updateTrigger.replaceAll("%", "%%")} on %s', target);
  execute format(
    'create trigger ${trigger.replaceAll("%", "%%")} after insert or delete on %s for each row execute function ${run}(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
  -- jsonb, not the row: a row comparison fails on columns without equality (json).
  execute format(
    'create trigger ${updateTrigger.replaceAll("%", "%%")} after update on %s for each row when (to_jsonb(old) is distinct from to_jsonb(new)) execute function ${run}(%L, %L)',
    target, coalesce(type_prefix, ''), coalesce(tenant_column, '')
  );
end;
$$;
revoke execute on function ${ctx.fn("track_events")}(regclass, text, text) from public, anon, authenticated;`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const n = names(ctx);

  return [
    `${schemaPreamble(ctx)}${tables(ctx, n)}`,
    emit(ctx, n),
    consumers(ctx, n),
    tracking(ctx),
    workNotifyFunction(ctx.fn("outbox_notify"), "outbox"),
    workNotifyTrigger(n.t, ctx.fn("outbox_notify")),
  ].join("\n");
}

export const OUTBOX: BlockSqlDefinition = {
  name: "outbox",
  title: "Outbox",
  description:
    "Events written in the same transaction as the change, read by named consumers with their own cursor and lease, kept for history and relayed as CloudEvents.",
  requires: [],
  target: "schema",
  modes: ["managed", "custom"],
  version: 8,
  upgrades: [ENVELOPE_UPGRADE],
  integrates: ["data-lifecycle"],
  names: NAMES,
  contract: () => [
    {
      name: "emit_event",
      args: [
        "text",
        "jsonb",
        "text",
        "text",
        "text",
        "text",
        "text",
        "text",
        "integer",
        "text",
        "text",
      ],
      returns: "text",
    },
    {
      name: "outbox_register",
      args: ["text", "text[]", "boolean"],
      returns: "bigint",
    },
    {
      name: "outbox_claim",
      args: ["text", "text", "integer", "interval"],
      returns: "jsonb",
    },
    {
      name: "outbox_ack",
      args: ["text", "text", "bigint"],
      returns: "boolean",
    },
    {
      name: "outbox_fail",
      args: ["text", "text", "bigint", "text", "integer", "interval"],
      returns: "text",
    },
    {
      name: "outbox_dead_letters",
      args: ["text", "integer", "timestamptz", "bigint"],
      returns: "jsonb",
    },
    {
      name: "outbox_replay_dead_letter",
      args: ["text", "bigint"],
      returns: "boolean",
    },
    {
      name: "outbox_history",
      args: ["text", "text", "bigint", "integer"],
      returns: "jsonb",
    },
    { name: "outbox_unregister", args: ["text"], returns: "boolean" },
    {
      name: "purge_outbox",
      args: ["interval", "integer", "interval"],
      returns: "integer",
    },
  ],
  build,
};
