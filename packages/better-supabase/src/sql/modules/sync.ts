import type { SyncEvents } from "../../blocks/sync/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import { createdOrUpdated } from "../event-verbs.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded, recordGuard } from "../record-guard.ts";
import {
  extraFieldsArg,
  extraFieldsJson,
  fail,
  insertExtraColumns,
  lockTable,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
  writeExtraColumns,
} from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";
import { syncWorkFunctions } from "./sync-work.ts";

const STATUSES = [
  "pending",
  "syncing",
  "synced",
  "failed",
  "conflict",
  "skipped",
] as const;

const CONNECTION_STATUSES = [
  "active",
  "paused",
  "needs_auth",
  "disabled",
] as const;

const POLICIES = ["local_wins", "remote_wins", "last_write_wins"] as const;

const textList = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

const SLUG = "^[a-z][a-z0-9_-]{0,62}$";

const CONNECTION_PAYLOAD = [
  "organizationId",
  "id",
  "provider",
  "name",
  "status",
] as const;

const STATE_PAYLOAD = [
  "organizationId",
  "id",
  "connectionId",
  "entity",
  "localId",
] as const;

const EVENTS: BlockSqlEvents<SyncEvents> = {
  "sync_connection.created": {
    subject: "sync-connections",
    payload: CONNECTION_PAYLOAD,
  },
  "sync_connection.updated": {
    subject: "sync-connections",
    payload: CONNECTION_PAYLOAD,
  },
  "sync_connection.deleted": {
    subject: "sync-connections",
    payload: ["organizationId", "id", "provider"],
  },
  "sync_state.synced": {
    subject: "sync-states",
    payload: [...STATE_PAYLOAD, "remoteId"],
  },
  "sync_state.failed": {
    subject: "sync-states",
    payload: [...STATE_PAYLOAD, "code", "error"],
  },
  "sync_state.conflicted": {
    subject: "sync-states",
    payload: [...STATE_PAYLOAD, "code", "error"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    sync_connection: {
      table: "connections",
      singular: "sync_connection",
      primary: true,
    },
    sync_id_map: { table: "idMaps", singular: "sync_id_map" },
    sync_state: { table: "states", singular: "sync_state" },
  },
  events: EVENTS,
  options: [
    "maxAttempts",
    "retryBaseSeconds",
    "retryMaxSeconds",
    "leaseSeconds",
  ],
  tables: {
    connections: {
      name: "sync_connections",
      app: {},
      lifecycle: { tenant: "tenant", credentials: ["credentialRef"] },
      columns: {
        id: "id",
        tenant: "tenant_id",
        provider: "provider",
        name: "name",
        status: "status",
        credentialRef: "credential_ref",
        scopes: "scopes",
        settings: "settings",
        conflictPolicy: "conflict_policy",
        termsAcceptedAt: "terms_accepted_at",
        termsAcceptedBy: "terms_accepted_by",
        blockedUntil: "blocked_until",
        lastSyncedAt: "last_synced_at",
        lastError: "last_error",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    idMaps: {
      name: "sync_id_maps",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        connection: "connection_id",
        entity: "entity",
        localId: "local_id",
        remoteId: "remote_id",
        remoteVersion: "remote_version",
        contentHash: "content_hash",
        syncedAt: "synced_at",
      },
    },
    states: {
      name: "sync_states",
      app: {},
      // The claim is a lease token, not the tenant's data.
      lifecycle: { tenant: "tenant", export: true, omit: ["claim"] },
      columns: {
        id: "id",
        tenant: "tenant_id",
        connection: "connection_id",
        entity: "entity",
        localId: "local_id",
        direction: "direction",
        status: "status",
        payloadHash: "payload_hash",
        attempts: "attempts",
        maxAttempts: "max_attempts",
        nextAttemptAt: "next_attempt_at",
        claim: "claim",
        leaseUntil: "lease_expires_at",
        remoteId: "remote_id",
        lastError: "last_error",
        lastErrorCode: "last_error_code",
        syncedAt: "synced_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    cursors: {
      name: "sync_connection_cursors",
      app: {},
      lifecycle: { tenant: "tenant" },
      columns: {
        tenant: "tenant_id",
        connection: "connection_id",
        stream: "stream",
        cursor: "cursor",
        updatedAt: "updated_at",
      },
    },
    webhookKeys: {
      name: "sync_connection_webhook_keys",
      app: {},
      lifecycle: { tenant: "tenant" },
      columns: {
        tenant: "tenant_id",
        connection: "connection_id",
        key: "dedupe_key",
        receivedAt: "received_at",
      },
    },
  },
};

function intOption(
  ctx: BlockSqlContext,
  name: string,
  fallback: number,
  min: number,
  max: number,
): number {
  const value = ctx.number(name, fallback);

  if (!Number.isInteger(value) || value < min || value > max) {
    throw new TypeError(
      `blocks.sync.options.${name} must be a whole number from ${String(min)} to ${String(max)}`,
    );
  }

  return value;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const ops = moduleOperations("sync");
  const read = ctx.permission("read", ops.read);
  const request = ctx.permission("request", ops.request);
  const manage = ctx.permission("manage", ops.manage);
  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;
  const maxAttempts = intOption(ctx, "maxAttempts", 8, 1, 100);
  const retryBase = intOption(ctx, "retryBaseSeconds", 30, 1, 86_400);
  const retryMax = intOption(ctx, "retryMaxSeconds", 3600, 1, 604_800);
  const lease = intOption(ctx, "leaseSeconds", 300, 10, 86_400);

  if (retryBase > retryMax) {
    throw new TypeError(
      "blocks.sync.options.retryBaseSeconds must not exceed retryMaxSeconds",
    );
  }

  const connections = ctx.table("connections");
  const idMaps = ctx.table("idMaps");
  const states = ctx.table("states");
  const cursors = ctx.table("cursors");
  const hooks = ctx.table("webhookKeys");
  const c = (column: string): string => ctx.col("connections", column);
  const m = (column: string): string => ctx.col("idMaps", column);
  const s = (column: string): string => ctx.col("states", column);
  const u = (column: string): string => ctx.col("cursors", column);
  const w = (column: string): string => ctx.col("webhookKeys", column);
  const extras = ctx.extraColumns("connections", ["fields"]);
  const extra = extraFieldsArg(extras);

  const required = insertExtraColumns(
    connections,
    extras,
    "connect_sync.fields",
  );

  const index = (logical: string, suffix: string): string =>
    `${ctx.tableName(logical).name}_${suffix}`;

  const check = (tenant: string, key: string, message: string): string =>
    `if not (${SERVICE_CALLER} or ${ctx.scope.can(tenant, key)}) then
    ${fail("SYNC_FORBIDDEN", message)}
  end if;`;

  // After a lookup by id: a caller who can't read the record (connections are
  // read with sync.manage) gets the not-found error of a missing id, and a
  // reader without `key` gets SYNC_FORBIDDEN.
  const guard = (
    tenant: string,
    readKey: string,
    key: string,
    notFound: string,
    message: string,
  ): string =>
    recordGuard({
      scope: ctx.scope,
      tenant,
      read: readKey,
      write: key,
      missing: missing(notFound),
      forbidden: fail("SYNC_FORBIDDEN", message),
      service: SERVICE_CALLER,
    });

  const serviceOnly = (message: string): string =>
    `if not ${SERVICE_CALLER} then
    ${fail("SYNC_FORBIDDEN", message)}
  end if;`;

  const invalid = (message: string): string =>
    fail("SYNC_INVALID", message, "22023");

  const missing = (message: string): string =>
    fail("SYNC_NOT_FOUND", message, "P0002");

  const readPolicy = (
    logical: string,
    table: string,
    tenant: string,
    permission: string,
  ): string =>
    renderPolicy(
      makePolicy({
        table,
        name: index(logical, "read"),
        command: "select",
        roles: ["authenticated"],
        using: ctx.scope.check(tenant, permission),
      }),
      { target: table },
    );

  const countsJson = (row: string): string =>
    `coalesce((select jsonb_object_agg(q.status, q.n) from (select y.${s("status")} as status, count(*) as n from ${states} y where y.${s("connection")} = ${row}.${c("id")} group by y.${s("status")}) q), '{}'::jsonb)`;

  // The credential never leaves through a read; hasCredential says if one is set.
  const connectionJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'provider', ${row}.${c("provider")}, 'name', ${row}.${c("name")}, 'status', ${row}.${c("status")}, 'hasCredential', ${row}.${c("credentialRef")} is not null, 'scopes', to_jsonb(${row}.${c("scopes")}), 'settings', ${row}.${c("settings")}, 'conflictPolicy', ${row}.${c("conflictPolicy")}, 'termsAcceptedAt', ${row}.${c("termsAcceptedAt")}, 'termsAcceptedBy', ${row}.${c("termsAcceptedBy")}, 'blockedUntil', ${row}.${c("blockedUntil")}, 'lastSyncedAt', ${row}.${c("lastSyncedAt")}, 'lastError', ${row}.${c("lastError")}, 'createdAt', ${row}.${c("createdAt")}, 'updatedAt', ${row}.${c("updatedAt")}, 'counts', ${countsJson(row)}${extraFieldsJson(row, extras)})`;

  const stateJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${s("id")}, 'organizationId', ${row}.${s("tenant")}, 'connectionId', ${row}.${s("connection")}, 'entity', ${row}.${s("entity")}, 'localId', ${row}.${s("localId")}, 'direction', ${row}.${s("direction")}, 'status', ${row}.${s("status")}, 'payloadHash', ${row}.${s("payloadHash")}, 'attempts', ${row}.${s("attempts")}, 'maxAttempts', ${row}.${s("maxAttempts")}, 'nextAttemptAt', ${row}.${s("nextAttemptAt")}, 'remoteId', ${row}.${s("remoteId")}, 'lastError', ${row}.${s("lastError")}, 'lastErrorCode', ${row}.${s("lastErrorCode")}, 'syncedAt', ${row}.${s("syncedAt")}, 'createdAt', ${row}.${s("createdAt")}, 'updatedAt', ${row}.${s("updatedAt")})`;

  const mapJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${m("id")}, 'organizationId', ${row}.${m("tenant")}, 'connectionId', ${row}.${m("connection")}, 'entity', ${row}.${m("entity")}, 'localId', ${row}.${m("localId")}, 'remoteId', ${row}.${m("remoteId")}, 'remoteVersion', ${row}.${m("remoteVersion")}, 'contentHash', ${row}.${m("contentHash")}, 'syncedAt', ${row}.${m("syncedAt")})`;

  const connectionEvent = (type: string, row: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${c("tenant")}, 'id', ${row}.${c("id")}, 'provider', ${row}.${c("provider")}, 'name', ${row}.${c("name")}, 'status', ${row}.${c("status")})`,
      subject: `'sync-connections/' || ${row}.${c("id")}::text`,
      tenant: `${row}.${c("tenant")}`,
      audit: {
        category: "integration",
        targetType: "sync_connection",
        recordId: `${row}.${c("id")}::text`,
        targetLabel: `${row}.${c("name")}`,
      },
    });

  const stateEvent = (type: string, row: string, extra: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${s("tenant")}, 'id', ${row}.${s("id")}, 'connectionId', ${row}.${s("connection")}, 'entity', ${row}.${s("entity")}, 'localId', ${row}.${s("localId")}${extra})`,
      subject: `'sync-states/' || ${row}.${s("id")}::text`,
      tenant: `${row}.${s("tenant")}`,
      audit: false,
    });

  // A connection of a tenant, locked, or the call fails like a missing one.
  const loadConnection = (name: string, lock = "for update"): string =>
    loadRecordUnguarded(
      `select * into v_conn from ${connections} where ${c("id")} = ${name} ${lock};`,
      missing("no such sync connection"),
      "guard in function",
    );

  const tables = `
-- A connection to an outside system, such as an accounting package. The
-- credential_ref names the secret in a CredentialProvider, such as Vault; the
-- secret itself is never stored here. settings holds the provider's other
-- options and must not hold secrets. conflict_policy maps an entity to
-- local_wins, remote_wins or last_write_wins. blocked_until holds back every
-- record of the connection after a rate limit that covers the whole account.
create table if not exists ${connections} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${id} not null,
  ${c("provider")} text not null check (${c("provider")} ~ '${SLUG}'),
  ${c("name")} text not null default 'default' check (length(${c("name")}) between 1 and 100),
  ${c("status")} text not null default 'needs_auth' check (${c("status")} in (${textList(CONNECTION_STATUSES)})),
  ${c("credentialRef")} jsonb check (${c("credentialRef")} is null or jsonb_typeof(${c("credentialRef")}) = 'object'),
  ${c("scopes")} text[] not null default '{}',
  ${c("settings")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${c("settings")}) = 'object' and pg_column_size(${c("settings")}) <= 16384),
  ${c("conflictPolicy")} jsonb not null default '{}'::jsonb check (jsonb_typeof(${c("conflictPolicy")}) = 'object'),
  ${c("termsAcceptedAt")} timestamptz,
  ${c("termsAcceptedBy")} uuid references auth.users (id) on delete set null,
  ${c("blockedUntil")} timestamptz,
  ${c("lastSyncedAt")} timestamptz,
  ${c("lastError")} text check (${c("lastError")} is null or length(${c("lastError")}) <= 2000),
  ${c("createdBy")} uuid references auth.users (id) on delete set null,
  ${c("createdAt")} timestamptz not null default now(),
  ${c("updatedAt")} timestamptz not null default now(),
  unique (${c("tenant")}, ${c("provider")}, ${c("name")})
);
create index if not exists ${index("connections", "created_by_idx")} on ${connections} (${c("createdBy")}) where ${c("createdBy")} is not null;
create index if not exists ${index("connections", "terms_by_idx")} on ${connections} (${c("termsAcceptedBy")}) where ${c("termsAcceptedBy")} is not null;
${lockTable(connections, { read: true })}
${readPolicy("connections", connections, c("tenant"), manage)}

-- Which remote record a local record is. One row per connection, entity and
-- local id, and one per connection, entity and remote id, so pushing a record
-- twice updates one remote record.
create table if not exists ${idMaps} (
  ${m("id")} uuid primary key default gen_random_uuid(),
  ${m("tenant")} ${id} not null,
  ${m("connection")} uuid not null references ${connections} (${c("id")}) on delete cascade,
  ${m("entity")} text not null check (${m("entity")} ~ '${SLUG}'),
  ${m("localId")} text not null check (length(${m("localId")}) between 1 and 200),
  ${m("remoteId")} text not null check (length(${m("remoteId")}) between 1 and 200),
  ${m("remoteVersion")} text check (${m("remoteVersion")} is null or length(${m("remoteVersion")}) <= 200),
  ${m("contentHash")} text check (${m("contentHash")} is null or length(${m("contentHash")}) <= 200),
  ${m("syncedAt")} timestamptz not null default now(),
  unique (${m("connection")}, ${m("entity")}, ${m("localId")}),
  unique (${m("connection")}, ${m("entity")}, ${m("remoteId")})
);
create index if not exists ${index("idMaps", "tenant_idx")} on ${idMaps} (${m("tenant")}, ${m("connection")});
${lockTable(idMaps, { read: true })}
${readPolicy("idMaps", idMaps, m("tenant"), read)}

-- The sync status of one record on one connection and direction. A worker
-- claims pending rows with a lease, then completes or fails them. attempts
-- counts tries since the last change to the record's content; next_attempt_at
-- is when a retry is due.
create table if not exists ${states} (
  ${s("id")} uuid primary key default gen_random_uuid(),
  ${s("tenant")} ${id} not null,
  ${s("connection")} uuid not null references ${connections} (${c("id")}) on delete cascade,
  ${s("entity")} text not null check (${s("entity")} ~ '${SLUG}'),
  ${s("localId")} text not null check (length(${s("localId")}) between 1 and 200),
  ${s("direction")} text not null default 'push' check (${s("direction")} in ('push', 'pull')),
  ${s("status")} text not null default 'pending' check (${s("status")} in (${textList(STATUSES)})),
  ${s("payloadHash")} text not null check (length(${s("payloadHash")}) between 1 and 200),
  ${s("attempts")} integer not null default 0 check (${s("attempts")} >= 0),
  ${s("maxAttempts")} integer not null default ${String(maxAttempts)} check (${s("maxAttempts")} >= 1),
  ${s("nextAttemptAt")} timestamptz not null default now(),
  ${s("claim")} uuid,
  ${s("leaseUntil")} timestamptz,
  ${s("remoteId")} text,
  ${s("lastError")} text check (${s("lastError")} is null or length(${s("lastError")}) <= 2000),
  ${s("lastErrorCode")} text check (${s("lastErrorCode")} is null or length(${s("lastErrorCode")}) <= 100),
  ${s("syncedAt")} timestamptz,
  ${s("createdAt")} timestamptz not null default now(),
  ${s("updatedAt")} timestamptz not null default now(),
  unique (${s("connection")}, ${s("entity")}, ${s("localId")}, ${s("direction")})
);
create index if not exists ${index("states", "due_idx")} on ${states} (${s("connection")}, ${s("nextAttemptAt")}) where ${s("status")} in ('pending', 'syncing');
create index if not exists ${index("states", "tenant_idx")} on ${states} (${s("tenant")}, ${s("status")}, ${s("updatedAt")} desc);
${lockTable(states, { read: true })}
${readPolicy("states", states, s("tenant"), read)}

-- Where a pull stopped, per connection and stream. Service role only.
create table if not exists ${cursors} (
  ${u("tenant")} ${id} not null,
  ${u("connection")} uuid not null references ${connections} (${c("id")}) on delete cascade,
  ${u("stream")} text not null check (${u("stream")} ~ '${SLUG}'),
  ${u("cursor")} jsonb not null,
  ${u("updatedAt")} timestamptz not null default now(),
  primary key (${u("connection")}, ${u("stream")})
);
create index if not exists ${index("cursors", "tenant_idx")} on ${cursors} (${u("tenant")});
${lockTable(cursors)}

-- Webhook deliveries already handled, so a provider that sends one twice
-- changes nothing the second time. Service role only.
create table if not exists ${hooks} (
  ${w("tenant")} ${id} not null,
  ${w("connection")} uuid not null references ${connections} (${c("id")}) on delete cascade,
  ${w("key")} text not null check (length(${w("key")}) between 1 and 300),
  ${w("receivedAt")} timestamptz not null default now(),
  primary key (${w("connection")}, ${w("key")})
);
create index if not exists ${index("webhookKeys", "tenant_idx")} on ${hooks} (${w("tenant")});
create index if not exists ${index("webhookKeys", "received_idx")} on ${hooks} (${w("receivedAt")});
${lockTable(hooks)}
`;

  const nudge = (connection: string, delay?: string): string =>
    ctx.enqueue(
      "sync",
      `jsonb_build_object('connectionId', ${connection})`,
      `'sync:' || ${connection}::text`,
      delay === undefined ? {} : { delay },
    );

  const functions = `
${extra.drop(fn("connect_sync"), `${id}, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz`)}
create or replace function ${fn("connect_sync")}(tenant ${id}, provider text, name text default 'default', credential_ref jsonb default null, scopes text[] default '{}', settings jsonb default '{}', conflict_policy jsonb default '{}', accept_terms boolean default false, expected_version timestamptz default null${extra.param})
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${connections};
  v_id uuid;
  v_inserted boolean;
  v_status text;
begin
  ${check("connect_sync.tenant", manage, "connecting a system needs the sync.manage permission")}
  if connect_sync.provider is null or connect_sync.provider !~ '${SLUG}' then
    ${invalid("a provider is a lowercase name")}
  end if;
  if connect_sync.name is null or length(connect_sync.name) not between 1 and 100 then
    ${invalid("a connection needs a name of 1 to 100 characters")}
  end if;
  if connect_sync.credential_ref is not null and jsonb_typeof(connect_sync.credential_ref) <> 'object' then
    ${invalid("credential_ref names a secret in a credential provider")}
  end if;
  if jsonb_typeof(connect_sync.settings) is distinct from 'object' or exists (
    select 1 from jsonb_object_keys(connect_sync.settings) k where k ~* '(secret|token|password|api[_-]?key|credential)'
  ) then
    ${invalid("settings is an object that holds no secret")}
  end if;
  if connect_sync.scopes is null then
    ${invalid("scopes is a list")}
  end if;
  if jsonb_typeof(connect_sync.conflict_policy) is distinct from 'object' or exists (
    select 1 from jsonb_each_text(connect_sync.conflict_policy) p where p.value not in (${textList(POLICIES)})
  ) then
    ${invalid(`conflict_policy maps an entity to ${POLICIES.join(", ")}`)}
  end if;
  select * into v_row from ${connections}
    where ${c("tenant")} = connect_sync.tenant and ${c("provider")} = connect_sync.provider and ${c("name")} = connect_sync.name for update;
  v_inserted := not found;
  -- expected_version is the updatedAt the caller read.
  if connect_sync.expected_version is not null and (v_inserted or v_row.${c("updatedAt")} is distinct from connect_sync.expected_version) then
    ${fail(STALE_WRITE, "the connection changed since it was read", STALE_WRITE_SQLSTATE)}
  end if;
  if v_inserted then
    insert into ${connections} (${c("tenant")}, ${c("provider")}, ${c("name")}, ${c("status")}, ${c("credentialRef")}, ${c("scopes")}, ${c("settings")}, ${c("conflictPolicy")}, ${c("termsAcceptedAt")}, ${c("termsAcceptedBy")}, ${c("createdBy")}${required.columns})
    values (connect_sync.tenant, connect_sync.provider, connect_sync.name,
      case when connect_sync.credential_ref is null then 'needs_auth' else 'active' end,
      connect_sync.credential_ref, connect_sync.scopes, connect_sync.settings, connect_sync.conflict_policy,
      case when connect_sync.accept_terms then now() end, case when connect_sync.accept_terms then auth.uid() end, auth.uid()${required.values})
    returning ${c("id")} into v_id;
  else
    v_id := v_row.${c("id")};
    v_status := v_row.${c("status")};
    if connect_sync.credential_ref is not null and v_status = 'needs_auth' then
      v_status := 'active';
    end if;
    update ${connections} set
      ${c("status")} = v_status,
      ${c("credentialRef")} = coalesce(connect_sync.credential_ref, ${c("credentialRef")}),
      ${c("scopes")} = connect_sync.scopes,
      ${c("settings")} = connect_sync.settings,
      ${c("conflictPolicy")} = connect_sync.conflict_policy,
      ${c("termsAcceptedAt")} = case when connect_sync.accept_terms then coalesce(${c("termsAcceptedAt")}, now()) else ${c("termsAcceptedAt")} end,
      ${c("termsAcceptedBy")} = case when connect_sync.accept_terms then coalesce(${c("termsAcceptedBy")}, auth.uid()) else ${c("termsAcceptedBy")} end,
      ${c("blockedUntil")} = case when v_status = 'active' then null else ${c("blockedUntil")} end,
      ${c("lastError")} = case when v_status = 'active' then null else ${c("lastError")} end,
      ${c("updatedAt")} = now()
    where ${c("id")} = v_id;
  end if;${writeExtraColumns(connections, extras, "connect_sync.fields", `x.${c("id")} = v_id`)}
  select * into v_row from ${connections} where ${c("id")} = v_id;
  ${createdOrUpdated("v_inserted", (verb) => connectionEvent(`sync_connection.${verb}`, "v_row"))}
  return ${connectionJson("v_row")};
end;
$$;
${userGrant(`${fn("connect_sync")}(${id}, text, text, jsonb, text[], jsonb, jsonb, boolean, timestamptz${extra.type})`)}

-- Pauses, resumes or disables a connection. Resuming clears a rate limit
-- hold and the last error, and needs a credential.
create or replace function ${fn("set_sync_connection_status")}(connection_id uuid, status text, expected_version timestamptz default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn ${connections};
begin
  ${loadConnection("set_sync_connection_status.connection_id")}
  ${guard(`v_conn.${c("tenant")}`, manage, manage, "no such sync connection", "changing a sync connection needs the sync.manage permission")}
  if set_sync_connection_status.expected_version is not null and v_conn.${c("updatedAt")} is distinct from set_sync_connection_status.expected_version then
    ${fail(STALE_WRITE, "the connection changed since it was read", STALE_WRITE_SQLSTATE)}
  end if;
  if set_sync_connection_status.status is null or set_sync_connection_status.status not in ('active', 'paused', 'disabled') then
    ${invalid("status is active, paused or disabled")}
  end if;
  if set_sync_connection_status.status = 'active' and v_conn.${c("credentialRef")} is null then
    ${invalid("connect a credential before resuming")}
  end if;
  update ${connections} set ${c("status")} = set_sync_connection_status.status,
    ${c("blockedUntil")} = case when set_sync_connection_status.status = 'active' then null else ${c("blockedUntil")} end,
    ${c("lastError")} = case when set_sync_connection_status.status = 'active' then null else ${c("lastError")} end,
    ${c("updatedAt")} = now()
  where ${c("id")} = v_conn.${c("id")}
  returning * into v_conn;
  ${connectionEvent("sync_connection.updated", "v_conn")}
  return ${connectionJson("v_conn")};
end;
$$;
${userGrant(`${fn("set_sync_connection_status")}(uuid, text, timestamptz)`)}

-- Deletes a connection with its id maps and states. Answers the credential_ref
-- it held, so the caller can revoke the secret in the credential provider.
create or replace function ${fn("delete_sync_connection")}(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn ${connections};
begin
  ${loadConnection("delete_sync_connection.connection_id")}
  ${guard(`v_conn.${c("tenant")}`, manage, manage, "no such sync connection", "deleting a sync connection needs the sync.manage permission")}
  delete from ${connections} where ${c("id")} = v_conn.${c("id")};
  ${ctx.record({
    type: "sync_connection.deleted",
    payload: `jsonb_build_object('organizationId', v_conn.${c("tenant")}, 'id', v_conn.${c("id")}, 'provider', v_conn.${c("provider")})`,
    subject: `'sync-connections/' || v_conn.${c("id")}::text`,
    tenant: `v_conn.${c("tenant")}`,
    audit: {
      category: "integration",
      targetType: "sync_connection",
      recordId: `v_conn.${c("id")}::text`,
      targetLabel: `v_conn.${c("name")}`,
    },
  })}
  return jsonb_build_object('deleted', true, 'credentialRef', v_conn.${c("credentialRef")});
end;
$$;
${userGrant(`${fn("delete_sync_connection")}(uuid)`)}

create or replace function ${fn("get_sync_connection")}(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${connectionJson("x")} from ${connections} x where x.${c("id")} = get_sync_connection.connection_id
$$;
${userGrant(`${fn("get_sync_connection")}(uuid)`)}

create or replace function ${fn("list_sync_connections")}(tenant ${id})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${connectionJson("x")} order by x.${c("provider")}, x.${c("name")}), '[]'::jsonb)
  from ${connections} x where x.${c("tenant")} = list_sync_connections.tenant
$$;
${userGrant(`${fn("list_sync_connections")}(${id})`)}

-- Service role: the credential_ref of a connection, for the worker that calls
-- the provider.
create or replace function ${fn("get_sync_credential")}(connection_id uuid)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn ${connections};
begin
  ${serviceOnly("only the service role reads a sync credential")}
  ${loadConnection("get_sync_credential.connection_id", "")}
  return jsonb_build_object('id', v_conn.${c("id")}, 'organizationId', v_conn.${c("tenant")}, 'termsAcceptedAt', v_conn.${c("termsAcceptedAt")}, 'provider', v_conn.${c("provider")}, 'status', v_conn.${c("status")}, 'credentialRef', v_conn.${c("credentialRef")}, 'scopes', to_jsonb(v_conn.${c("scopes")}), 'settings', v_conn.${c("settings")}, 'conflictPolicy', v_conn.${c("conflictPolicy")});
end;
$$;
${serviceGrant(`${fn("get_sync_credential")}(uuid)`)}

`;

  const work = syncWorkFunctions({
    fn,
    id,
    lease,
    retryBase,
    retryMax,
    manage,
    request,
    connections,
    idMaps,
    states,
    cursors,
    hooks,
    c,
    m,
    s,
    u,
    w,
    read,
    check,
    guard,
    serviceOnly,
    invalid,
    missing,
    loadConnection,
    connectionJson,
    connectionEvent,
    stateJson,
    mapJson,
    stateEvent,
    nudge,
  });

  return `${schemaPreamble(ctx)}
${tables}${functions}${work}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(
    ctx.extraColumns("connections", ["fields"]),
  ).contract;

  return [
    {
      name: "connect_sync",
      args: [
        "{id}",
        "text",
        "text",
        "jsonb",
        "text[]",
        "jsonb",
        "jsonb",
        "boolean",
        "timestamptz",
        ...extra,
      ],
      returns: "jsonb",
    },
    {
      name: "set_sync_connection_status",
      args: ["uuid", "text", "timestamptz"],
      returns: "jsonb",
    },
    { name: "delete_sync_connection", args: ["uuid"], returns: "jsonb" },
    { name: "get_sync_connection", args: ["uuid"], returns: "jsonb" },
    { name: "list_sync_connections", args: ["{id}"], returns: "jsonb" },
    { name: "get_sync_credential", args: ["uuid"], returns: "jsonb" },
    {
      name: "request_sync",
      args: ["{id}", "uuid", "text", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "claim_sync_states",
      args: ["uuid", "integer", "integer"],
      returns: "jsonb",
    },
    {
      name: "complete_sync_state",
      args: ["uuid", "uuid", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "fail_sync_state",
      args: ["uuid", "uuid", "text", "text", "text", "integer", "text"],
      returns: "jsonb",
    },
    {
      name: "report_sync_connection_error",
      args: ["uuid", "text", "text", "integer"],
      returns: "jsonb",
    },
    { name: "resolve_sync_state", args: ["uuid", "text"], returns: "jsonb" },
    {
      name: "get_sync_state",
      args: ["uuid", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "list_sync_states",
      args: ["{id}", "uuid", "text", "text", "integer"],
      returns: "jsonb",
    },
    {
      name: "lookup_sync_id",
      args: ["uuid", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "link_sync_id",
      args: ["uuid", "text", "text", "text", "text", "text"],
      returns: "jsonb",
    },
    { name: "get_sync_cursor", args: ["uuid", "text"], returns: "jsonb" },
    {
      name: "advance_sync_cursor",
      args: ["uuid", "text", "jsonb"],
      returns: "boolean",
    },
    { name: "record_sync_webhook", args: ["uuid", "text"], returns: "boolean" },
    { name: "due_sync_connections", args: ["integer"], returns: "jsonb" },
  ];
}

export const SYNC: BlockSqlDefinition = {
  name: "sync",
  scopes: ["tenant"],
  title: "Sync",
  description:
    "Outbound sync to outside systems such as accounting packages: connections with credentials held by reference, id maps between local and remote records, a status per record with leases, retries with backoff and rate limit holds, pull cursors and webhook de-duplication, behind a provider port.",
  requires: ["memberships", "permissions"],
  integrates: ["queue", "outbox", "audit", "credentials"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
