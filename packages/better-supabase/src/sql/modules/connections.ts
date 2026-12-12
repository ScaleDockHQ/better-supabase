import type { ConnectionsEvents } from "../../blocks/connections/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { lockTable, schemaPreamble } from "../shared.ts";
import { connectionsFunctions } from "./connections-functions.ts";
import { moduleOperations } from "./permissions-model.ts";

const CONNECTION_PAYLOAD = [
  "organizationId",
  "connectionId",
  "provider",
  "accountId",
  "userId",
  "status",
] as const;

const EVENTS: BlockSqlEvents<ConnectionsEvents> = {
  "connection.created": { subject: "connections", payload: CONNECTION_PAYLOAD },
  "connection.updated": { subject: "connections", payload: CONNECTION_PAYLOAD },
  "connection.deleted": { subject: "connections", payload: CONNECTION_PAYLOAD },
};

const NAMES: BlockSqlNames = {
  entities: {
    connection: { table: "connections", singular: "connection", primary: true },
  },
  events: EVENTS,
  tables: {
    connections: {
      name: "connections",
      app: {},
      lifecycle: {
        tenant: "tenant",
        user: "user",
        credentials: ["credentialRef"],
        omit: ["refreshClaim"],
      },
      columns: {
        id: "id",
        tenant: "tenant_id",
        user: "user_id",
        provider: "provider",
        accountId: "account_id",
        label: "label",
        scopes: "scopes",
        status: "status",
        credentialRef: "credential_ref",
        tokenExpiresAt: "expires_at",
        refreshClaim: "refresh_claim",
        refreshLeaseUntil: "refresh_lease_until",
        lastRefreshedAt: "last_refreshed_at",
        lastError: "last_error",
        lastErrorAt: "last_error_at",
        metadata: "metadata",
        createdBy: "created_by",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    syncs: {
      name: "connection_syncs",
      app: {},
      // The claim is a lease token, not the tenant's data.
      lifecycle: { tenant: "tenant", export: true, omit: ["claim"] },
      columns: {
        id: "id",
        tenant: "tenant_id",
        connection: "connection_id",
        resource: "resource",
        targetType: "target_type",
        targetId: "target_id",
        cursor: "cursor",
        fullResync: "full_resync",
        status: "status",
        claim: "claim",
        leaseUntil: "lease_until",
        lastRunAt: "last_run_at",
        lastSuccessAt: "last_success_at",
        lastError: "last_error",
        lastErrorAt: "last_error_at",
        failures: "failures",
        nextAttemptAt: "next_attempt_at",
        disabledAt: "disabled_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
    mappings: {
      name: "connection_mappings",
      app: {},
      lifecycle: { tenant: "tenant", export: true },
      columns: {
        id: "id",
        tenant: "tenant_id",
        connection: "connection_id",
        resource: "resource",
        externalId: "external_id",
        subjectType: "subject_type",
        subjectId: "subject_id",
        etag: "etag",
        lastSeenAt: "last_seen_at",
        removedAt: "removed_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
    },
  },
};

function tables(ctx: BlockSqlContext): string {
  const connections = ctx.table("connections");
  const syncs = ctx.table("syncs");
  const mappings = ctx.table("mappings");
  const c = (column: string): string => ctx.col("connections", column);
  const s = (column: string): string => ctx.col("syncs", column);
  const m = (column: string): string => ctx.col("mappings", column);
  const ops = moduleOperations("connections");
  const read = ctx.permission("read", ops.read);

  const name = (logical: string, suffix: string): string =>
    sqlIdent(`${ctx.tableName(logical).name}_${suffix}`);

  const readPolicy = (logical: string, table: string, using: string): string =>
    `drop policy if exists ${name(logical, "read")} on ${table};
${renderPolicy(makePolicy({ table, name: name(logical, "read"), command: "select", roles: ["authenticated"], using }), { target: table })}`;

  // A member reads the tenant's connections with the read permission, and
  // always the ones they connected for themselves.
  const ownConnection = (alias: string): string =>
    `exists (select 1 from ${connections} own where own.${c("id")} = ${alias} and own.${c("user")} = (select auth.uid()))`;

  return `
-- An account at an external provider that a tenant, or one of its members,
-- connected: Google, Microsoft, an accounting package. The token never sits
-- here: credential_ref names it in the credentials block (or any
-- CredentialProvider), and the row keeps only when it expires and the lease
-- of the worker that refreshes it, so one worker refreshes at a time.
create table if not exists ${connections} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${ctx.idType} not null,
  -- The member who connected their own account; null for a tenant-wide one.
  ${c("user")} uuid,
  ${c("provider")} text not null check (${c("provider")} ~ '^[a-z][a-z0-9_-]{0,39}$'),
  -- The provider's id of the connected account, such as an email address.
  ${c("accountId")} text not null check (length(${c("accountId")}) between 1 and 320),
  ${c("label")} text check (${c("label")} is null or length(${c("label")}) <= 200),
  ${c("scopes")} text[] not null default '{}',
  -- reauthorize: the provider refused the refresh, and a person has to
  -- connect the account again. disabled: switched off by an admin.
  ${c("status")} text not null default 'active' check (${c("status")} in ('active', 'reauthorize', 'disabled')),
  ${c("credentialRef")} jsonb,
  -- When the access token expires.
  ${c("tokenExpiresAt")} timestamptz,
  ${c("refreshClaim")} uuid,
  ${c("refreshLeaseUntil")} timestamptz,
  ${c("lastRefreshedAt")} timestamptz,
  ${c("lastError")} text check (${c("lastError")} is null or length(${c("lastError")}) <= 2000),
  ${c("lastErrorAt")} timestamptz,
  ${c("metadata")} jsonb not null default '{}'::jsonb,
  ${c("createdBy")} uuid,
  ${c("createdAt")} timestamptz not null default now(),
  ${c("updatedAt")} timestamptz not null default now(),
  unique nulls not distinct (${c("tenant")}, ${c("provider")}, ${c("accountId")}, ${c("user")})
);
create index if not exists ${name("connections", "user_idx")} on ${connections} (${c("user")}) where ${c("user")} is not null;
create index if not exists ${name("connections", "expiry_idx")} on ${connections} (${c("tokenExpiresAt")}) where ${c("status")} = 'active';
${lockTable(connections, { read: true })}
${readPolicy("connections", connections, `${ctx.scope.check(c("tenant"), read)} or ${c("user")} = (select auth.uid())`)}

-- The sync state of one resource of a connection, such as one Google
-- calendar: the provider's cursor or sync token, whether the next run lists
-- everything again (the provider dropped the token), the lease of the worker
-- that syncs, the health and when to try again.
create table if not exists ${syncs} (
  ${s("id")} uuid primary key default gen_random_uuid(),
  ${s("tenant")} ${ctx.idType} not null,
  ${s("connection")} uuid not null references ${connections} (${c("id")}) on delete cascade,
  ${s("resource")} text not null check (length(${s("resource")}) between 1 and 500),
  -- The local record the resource syncs into, such as a calendar.
  ${s("targetType")} text,
  ${s("targetId")} text,
  ${s("cursor")} text check (${s("cursor")} is null or length(${s("cursor")}) <= 4000),
  ${s("fullResync")} boolean not null default true,
  -- failing: the last run failed and the next waits out a backoff. disabled:
  -- too many failures in a row; only reset_connection_sync starts it again.
  ${s("status")} text not null default 'idle' check (${s("status")} in ('idle', 'failing', 'disabled')),
  ${s("claim")} uuid,
  ${s("leaseUntil")} timestamptz,
  ${s("lastRunAt")} timestamptz,
  ${s("lastSuccessAt")} timestamptz,
  ${s("lastError")} text check (${s("lastError")} is null or length(${s("lastError")}) <= 2000),
  ${s("lastErrorAt")} timestamptz,
  ${s("failures")} integer not null default 0 check (${s("failures")} >= 0),
  ${s("nextAttemptAt")} timestamptz not null default now(),
  ${s("disabledAt")} timestamptz,
  ${s("createdAt")} timestamptz not null default now(),
  ${s("updatedAt")} timestamptz not null default now(),
  unique (${s("connection")}, ${s("resource")})
);
create index if not exists ${name("syncs", "due_idx")} on ${syncs} (${s("nextAttemptAt")}) where ${s("status")} <> 'disabled';
create index if not exists ${name("syncs", "tenant_idx")} on ${syncs} (${s("tenant")});
${lockTable(syncs, { read: true })}
${readPolicy("syncs", syncs, `${ctx.scope.check(s("tenant"), read)} or ${ownConnection(s("connection"))}`)}

-- Which local record an external item became: one row per connection,
-- resource and external id, with the provider's etag (or a content hash) the
-- record was last written from, so a sync applies only what changed.
create table if not exists ${mappings} (
  ${m("id")} uuid primary key default gen_random_uuid(),
  ${m("tenant")} ${ctx.idType} not null,
  ${m("connection")} uuid not null references ${connections} (${c("id")}) on delete cascade,
  ${m("resource")} text not null default '',
  ${m("externalId")} text not null check (length(${m("externalId")}) between 1 and 1024),
  ${m("subjectType")} text,
  ${m("subjectId")} text,
  ${m("etag")} text check (${m("etag")} is null or length(${m("etag")}) <= 1024),
  ${m("lastSeenAt")} timestamptz not null default now(),
  -- When the provider deleted the item; the row stays so a late update of
  -- the same id is recognized.
  ${m("removedAt")} timestamptz,
  ${m("createdAt")} timestamptz not null default now(),
  ${m("updatedAt")} timestamptz not null default now(),
  unique (${m("connection")}, ${m("resource")}, ${m("externalId")}),
  check ((${m("subjectType")} is null) = (${m("subjectId")} is null))
);
create index if not exists ${name("mappings", "subject_idx")} on ${mappings} (${m("tenant")}, ${m("subjectType")}, ${m("subjectId")}) where ${m("subjectId")} is not null;
${lockTable(mappings, { read: true })}
${readPolicy("mappings", mappings, `${ctx.scope.check(m("tenant"), read)} or ${ownConnection(m("connection"))}`)}
`;
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  return `${schemaPreamble(ctx)}
-- Connections: accounts at external providers, the refresh lease of their
-- tokens, the sync state of each resource with backoff, and the map from
-- external ids to local records.
${tables(ctx)}${connectionsFunctions(ctx)}`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "upsert_connection",
      args: ["{id}", "text", "text", "jsonb"],
      returns: "jsonb",
    },
    { name: "get_connection", args: ["uuid"], returns: "jsonb" },
    { name: "list_connections", args: ["{id}"], returns: "jsonb" },
    { name: "delete_connection", args: ["uuid"], returns: "jsonb" },
    {
      name: "claim_connection_refresh",
      args: ["uuid", "integer"],
      returns: "jsonb",
    },
    {
      name: "complete_connection_refresh",
      args: ["uuid", "uuid", "timestamptz", "jsonb"],
      returns: "boolean",
    },
    {
      name: "fail_connection_refresh",
      args: ["uuid", "uuid", "text", "boolean"],
      returns: "boolean",
    },
    {
      name: "due_connection_refreshes",
      args: ["integer", "integer"],
      returns: "jsonb",
    },
    {
      name: "claim_connection_sync",
      args: ["uuid", "text", "text", "text", "integer", "boolean"],
      returns: "jsonb",
    },
    {
      name: "complete_connection_sync",
      args: ["uuid", "uuid", "text", "timestamptz"],
      returns: "boolean",
    },
    {
      name: "fail_connection_sync",
      args: [
        "uuid",
        "uuid",
        "text",
        "boolean",
        "integer",
        "integer",
        "integer",
      ],
      returns: "jsonb",
    },
    {
      name: "reset_connection_sync",
      args: ["uuid", "boolean"],
      returns: "boolean",
    },
    { name: "list_connection_syncs", args: ["uuid"], returns: "jsonb" },
    { name: "due_connection_syncs", args: ["integer"], returns: "jsonb" },
    {
      name: "changed_connection_mappings",
      args: ["uuid", "text", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "upsert_connection_mappings",
      args: ["uuid", "text", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "find_connection_mappings",
      args: ["uuid", "text", "text[]"],
      returns: "jsonb",
    },
    {
      name: "stale_connection_mappings",
      args: ["uuid", "text", "timestamptz"],
      returns: "jsonb",
    },
  ];
}

export const CONNECTIONS: BlockSqlDefinition = {
  name: "connections",
  scopes: ["tenant"],
  title: "Connections",
  description:
    "Accounts at external providers per tenant or member, with the token held through a credential_ref and a lease so one worker refreshes it; the sync state of each resource with its cursor or sync token, a full resync flag, health, backoff and a disable after repeated failures; and a map from external ids to local records with the etag each was written from, so a sync applies only what changed.",
  requires: ["memberships", "permissions"],
  integrates: ["outbox", "audit"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 1,
  names: NAMES,
  contract,
  build,
};
