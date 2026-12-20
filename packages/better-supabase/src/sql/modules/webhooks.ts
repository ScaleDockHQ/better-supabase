import type { WebhooksEvents } from "../../blocks/webhooks/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";
import type { HookNames } from "./webhooks-sql.ts";

import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  defaultPartition,
  defaultPartitionName,
  lockTable,
  MONTHLY_PARTITIONS,
  registerPartitions,
  schemaPreamble,
  SERVICE_CALLER,
  updatedAt,
} from "../shared.ts";
import { deliveryFunctions } from "./webhooks-deliveries.ts";
import { endpointFunctions } from "./webhooks-endpoints.ts";
import {
  ADDED_COLUMNS,
  functions,
  hookNames,
  touched,
  WEBHOOK_STATUSES,
} from "./webhooks-sql.ts";

const EVENTS: BlockSqlEvents<WebhooksEvents> = {
  "webhook_endpoint.disabled": {
    subject: "webhooks",
    payload: ["endpointId", "organizationId", "failingSince"],
    retries: true,
  },
  "webhook_endpoint.secret_rotated": {
    subject: "webhooks",
    payload: ["endpointId", "organizationId"],
  },
};

const NAMES: BlockSqlNames = {
  entities: {
    webhook_endpoint: {
      table: "endpoints",
      singular: "webhook_endpoint",
      primary: true,
    },
  },
  events: EVENTS,
  options: [
    "allowHttp",
    "defaultFormat",
    "disableAfter",
    "endpointFields",
    "eventIdType",
    "partitioned",
    "runIdType",
    "secretStorage",
    "statuses",
  ],
  tables: {
    endpoints: {
      name: "webhook_endpoints",
      app: {
        unused: () => [...(ADDED_COLUMNS["endpoints"] ?? []), "recordTables"],
      },
      lifecycle: { tenant: "tenant", credentials: ["credentialRef"] },
      columns: {
        id: "id",
        tenant: "tenant_id",
        name: "name",
        url: "url",
        enabled: "enabled",
        eventTypes: "event_types",
        permissions: "permissions",
        batch: "batch",
        signing: "signing",
        format: "format",
        credentialRef: "credential_ref",
        failingSince: "first_failed_at",
        disabledAt: "disabled_at",
        disabledReason: "disabled_reason",
        createdBy: "created_by",
        ownerChangedAt: "owner_changed_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
        recordTables: "record_tables",
      },
      optional: [
        "tenant",
        "name",
        "permissions",
        "batch",
        "signing",
        "format",
        "credentialRef",
        "failingSince",
        "disabledAt",
        "disabledReason",
        "createdBy",
        "ownerChangedAt",
        "updatedAt",
        "recordTables",
      ],
    },
    secrets: {
      name: "webhook_endpoint_secrets",
      app: {
        unused: (ctx) => [
          ctx.text("secretStorage", "vault") === "column"
            ? "vaultId"
            : "secret",
        ],
      },
      // Purged with the tenant (a trigger drops the Vault secret), never exported.
      lifecycle: { tenant: "tenant", export: false },
      columns: {
        id: "id",
        endpoint: "endpoint_id",
        tenant: "tenant_id",
        secret: "secret",
        vaultId: "vault_secret_id",
        expiresAt: "expires_at",
        createdAt: "created_at",
      },
      optional: ["tenant", "secret", "vaultId", "expiresAt"],
    },
    deliveries: {
      name: "webhook_deliveries",
      app: { unused: () => ADDED_COLUMNS["deliveries"] ?? [] },
      lifecycle: { tenant: "tenant" },
      columns: {
        id: "id",
        tenant: "tenant_id",
        endpoint: "endpoint_id",
        event: "event_id",
        run: "run_id",
        type: "event_type",
        subject: "subject",
        payload: "payload",
        readPermission: "read_permission",
        status: "status",
        attempt: "attempt",
        availableAt: "available_at",
        leasedUntil: "lease_expires_at",
        responseStatus: "response_status",
        responseBody: "response_body",
        durationMs: "duration_ms",
        lastError: "last_error",
        processedAt: "processed_at",
        createdAt: "created_at",
        updatedAt: "updated_at",
      },
      optional: [
        "tenant",
        "event",
        "run",
        "subject",
        "readPermission",
        "responseStatus",
        "responseBody",
        "durationMs",
        "lastError",
        "processedAt",
        "updatedAt",
      ],
    },
  },
  hooks: ["after_webhook_delivery"],
};

const FORMAT = /^[a-z][a-z0-9-]{0,39}$/;

/** `blocks.webhooks.options.defaultFormat`, checked before it reaches SQL. */
function defaultFormat(ctx: BlockSqlContext): string {
  const format = ctx.text("defaultFormat", "cloudevents");

  if (!FORMAT.test(format)) {
    throw new TypeError(
      `blocks.webhooks.options.defaultFormat "${format}" must match ${String(FORMAT)}`,
    );
  }

  return format;
}

const formatColumn = (column: string, fallback: string): string =>
  `text not null default '${fallback}' check (${column} ~ '^[a-z][a-z0-9-]{0,39}$')`;

/**
 * The column default follows `defaultFormat`; `add column` alone keeps the
 * default of the table that first had the column.
 */
function formatDefault(ctx: BlockSqlContext, n: HookNames): string {
  return n.has("endpoints", "format")
    ? `alter table ${n.table("endpoints")} alter column ${n.col("endpoints", "format")} set default '${defaultFormat(ctx)}';\n`
    : "";
}

export const ADOPTED_FORMAT_ERROR =
  'blocks.webhooks: your endpoints table maps no format column, so every endpoint gets options.defaultFormat. Set it explicitly: "standard" keeps the 0.8 body, "cloudevents" sends CloudEvents. Or map columns.endpoints.format.';

/**
 * Without a format column every endpoint uses `defaultFormat`, whose default
 * changed from the 0.8 body to `cloudevents` in 0.9, so an adopted table has to
 * choose it.
 */
function requireAdoptedFormat(ctx: BlockSqlContext, n: HookNames): void {
  if (
    !ctx.owns("endpoints") &&
    !n.has("endpoints", "format") &&
    ctx.option("defaultFormat") === undefined
  ) {
    throw new TypeError(ADOPTED_FORMAT_ERROR);
  }
}

/** `add column if not exists` for columns a table created by version 2 lacks. */
function added(
  n: HookNames,
  table: string,
  columns: readonly (readonly [string, string])[],
): string {
  return columns
    .filter(([logical]) => n.has(table, logical))
    .map(
      ([logical, definition]) =>
        `alter table ${n.table(table)} add column if not exists ${n.col(table, logical)} ${definition};\n`,
    )
    .join("");
}

/**
 * `columns` on a table the block owns. On the app's table the block's create
 * table already turns into the columns it lacks.
 */
const ownAdded = (
  ctx: BlockSqlContext,
  table: string,
  columns: readonly (readonly [string, string])[],
): readonly (readonly [string, string])[] => (ctx.owns(table) ? columns : []);

/**
 * The GIN index on `record_tables`, the record tables an endpoint listens to
 * (`options.endpointFields`), for the app's own record triggers to match on.
 */
function recordTablesIndex(ctx: BlockSqlContext, n: HookNames): string {
  if (!n.has("endpoints", "recordTables") || !ctx.owns("endpoints")) {
    return "";
  }

  return `
create index if not exists ${ctx.naming.rename("webhook_endpoints_record_tables_idx")} on ${n.table("endpoints")} using gin (${n.col("endpoints", "recordTables")});`;
}

function tables(ctx: BlockSqlContext, n: HookNames): string {
  if (!ctx.manages) {
    return "";
  }

  const id = ctx.idType;
  const d = (logical: string) => n.col("endpoints", logical);
  const s = (logical: string) => n.col("secrets", logical);
  const v = (logical: string) => n.col("deliveries", logical);

  const opt = (table: string, logical: string, definition: string) =>
    n.has(table, logical) ? [`${n.col(table, logical)} ${definition}`] : [];

  const policy = (
    table: string,
    name: string,
    spec: {
      command: "select" | "insert" | "update" | "delete";
      using?: string;
      check?: string;
    },
  ) =>
    `\n${renderPolicy(
      makePolicy({
        table: n.table(table),
        name,
        roles: ["authenticated"],
        ...spec,
      }),
      { target: n.table(table) },
    )}`;

  const scoped = n.clientAccess;
  const signingType = `text not null default 'v1' check (${d("signing")} in ('v1', 'v1a'))`;
  const formatType = formatColumn(d("format"), defaultFormat(ctx));
  const credentialRefType = `jsonb check (${d("credentialRef")} is null or (jsonb_typeof(${d("credentialRef")}) = 'object' and ${d("credentialRef")} ? 'provider'))`;

  const urlCheck = n.allowHttp
    ? `check (${d("url")} ~* '^https?://')`
    : `check (${d("url")} ~* '^https://')`;

  const endpoints = `
create table if not exists ${n.table("endpoints")} (
  ${[
    `${d("id")} uuid primary key default gen_random_uuid()`,
    ...opt("endpoints", "tenant", `${id} not null`),
    ...opt(
      "endpoints",
      "name",
      `text not null check (length(trim(${d("name")})) > 0)`,
    ),
    `${d("url")} text not null ${urlCheck}`,
    `${d("enabled")} boolean not null default true`,
    `${d("eventTypes")} text[] not null default '{}'`,
    ...opt("endpoints", "permissions", "text[]"),
    ...opt("endpoints", "batch", "boolean not null default false"),
    ...opt("endpoints", "signing", signingType),
    ...opt("endpoints", "format", formatType),
    ...opt("endpoints", "credentialRef", credentialRefType),
    ...opt("endpoints", "recordTables", "text[] not null default '{}'"),
    ...opt("endpoints", "failingSince", "timestamptz"),
    ...opt("endpoints", "disabledAt", "timestamptz"),
    ...opt("endpoints", "disabledReason", "text"),
    ...opt(
      "endpoints",
      "createdBy",
      "uuid references auth.users (id) on delete set null default auth.uid()",
    ),
    ...opt("endpoints", "ownerChangedAt", "timestamptz"),
    `${d("createdAt")} timestamptz not null default now()`,
    ...opt("endpoints", "updatedAt", "timestamptz not null default now()"),
  ].join(",\n  ")}
);
${added(n, "endpoints", [
  ["permissions", "text[]"],
  ["batch", "boolean not null default false"],
  ["signing", signingType],
  ["format", formatType],
  ["credentialRef", credentialRefType],
  ["recordTables", "text[] not null default '{}'"],
  ...ownAdded(ctx, "endpoints", [["ownerChangedAt", "timestamptz"]]),
])}${formatDefault(ctx, n)}create index if not exists ${ctx.naming.rename("webhook_endpoints_types_idx")} on ${n.table("endpoints")} using gin (${d("eventTypes")});${recordTablesIndex(ctx, n)}
${n.has("endpoints", "tenant") ? `create index if not exists ${ctx.naming.rename("webhook_endpoints_tenant_idx")} on ${n.table("endpoints")} (${d("tenant")});\n` : ""}${n.has("endpoints", "createdBy") ? `create index if not exists ${ctx.naming.rename("webhook_endpoints_created_by_idx")} on ${n.table("endpoints")} (${d("createdBy")});\n` : ""}${n.has("endpoints", "updatedAt") ? `${updatedAt(n.table("endpoints"), d("updatedAt"))}\n` : ""}${lockTable(n.table("endpoints"))}${
    scoped
      ? `
grant select, insert, update, delete on ${n.table("endpoints")} to authenticated;${policy(
          "endpoints",
          "bsb_webhook_endpoints_read",
          { command: "select", using: n.member(d("tenant"), "read") },
        )}
drop policy if exists bsb_webhook_endpoints_write on ${n.table("endpoints")};${policy(
          "endpoints",
          "bsb_webhook_endpoints_insert",
          { command: "insert", check: n.member(d("tenant"), "manage") },
        )}${policy("endpoints", "bsb_webhook_endpoints_update", {
          command: "update",
          using: n.member(d("tenant"), "manage"),
          check: n.member(d("tenant"), "manage"),
        })}${policy("endpoints", "bsb_webhook_endpoints_delete", {
          command: "delete",
          using: n.member(d("tenant"), "manage"),
        })}`
      : ""
  }`;

  const secrets = `
create table if not exists ${n.table("secrets")} (
  ${[
    `${s("id")} uuid primary key default gen_random_uuid()`,
    `${s("endpoint")} uuid not null references ${n.table("endpoints")} (${d("id")}) on delete cascade`,
    ...opt("secrets", "tenant", id),
    ...(n.vault
      ? [`${s("vaultId")} uuid not null`]
      : [`${s("secret")} text not null`]),
    ...opt("secrets", "expiresAt", "timestamptz"),
    `${s("createdAt")} timestamptz not null default now()`,
  ].join(",\n  ")}
);
create index if not exists ${ctx.naming.rename("webhook_endpoint_secrets_endpoint_idx")} on ${n.table("secrets")} (${s("endpoint")});
${lockTable(n.table("secrets"))}`;

  const fallback = defaultPartitionName(ctx.tableName("deliveries"));

  const deliveries = `
create table if not exists ${n.table("deliveries")} (
  ${[
    n.partitioned
      ? `${v("id")} uuid not null default gen_random_uuid()`
      : `${v("id")} uuid primary key default gen_random_uuid()`,
    ...opt("deliveries", "tenant", id),
    `${v("endpoint")} uuid not null references ${n.table("endpoints")} (${d("id")}) on delete cascade`,
    ...opt("deliveries", "event", n.eventIdType),
    ...opt("deliveries", "run", n.runIdType),
    `${v("type")} text not null`,
    ...opt("deliveries", "subject", "text"),
    `${v("payload")} jsonb not null default '{}'`,
    ...opt("deliveries", "readPermission", "text"),
    `${v("status")} text not null default 'pending' check (${v("status")} in (${WEBHOOK_STATUSES.map((status) => `'${status}'`).join(", ")}))`,
    `${v("attempt")} integer not null default 0 check (${v("attempt")} >= 0)`,
    `${v("availableAt")} timestamptz not null default now()`,
    `${v("leasedUntil")} timestamptz`,
    ...opt("deliveries", "responseStatus", "integer"),
    ...opt("deliveries", "responseBody", "text"),
    ...opt("deliveries", "durationMs", "integer"),
    ...opt("deliveries", "lastError", "text"),
    ...opt("deliveries", "processedAt", "timestamptz"),
    `${v("createdAt")} timestamptz not null default now()`,
    ...opt("deliveries", "updatedAt", "timestamptz not null default now()"),
    ...(n.partitioned ? [`primary key (${v("id")}, ${v("createdAt")})`] : []),
  ].join(",\n  ")}
)${n.partitioned ? ` partition by range (${v("createdAt")});\n${defaultPartition(n.table("deliveries"), fallback)}` : ";"}
${added(n, "deliveries", [
  ["subject", "text"],
  ...ownAdded(ctx, "deliveries", [["readPermission", "text"]]),
])}create index if not exists webhook_deliveries_due_idx on ${n.table("deliveries")} (${v("availableAt")}, ${v("leasedUntil")}) where ${v("status")} in (${n.status("pending")}, ${n.status("retrying")}, ${n.status("delivering")});
create index if not exists webhook_deliveries_endpoint_idx on ${n.table("deliveries")} (${v("endpoint")}, ${v("createdAt")} desc);
create index if not exists webhook_deliveries_open_idx on ${n.table("deliveries")} (${v("endpoint")}) where ${v("status")} in (${n.status("pending")}, ${n.status("retrying")});
create index if not exists webhook_deliveries_finished_idx on ${n.table("deliveries")} (${v("createdAt")}) where ${v("status")} in (${n.status("succeeded")}, ${n.status("canceled")}, ${n.status("dead")});${
    n.has("deliveries", "tenant")
      ? `
create index if not exists webhook_deliveries_tenant_created_idx on ${n.table("deliveries")} (${v("tenant")}, ${v("createdAt")} desc, ${v("id")} desc);`
      : ""
  }${
    n.has("deliveries", "event")
      ? `
create ${n.partitioned ? "" : "unique "}index if not exists webhook_deliveries_endpoint_event_idx on ${n.table("deliveries")} (${v("endpoint")}, ${v("event")}) where ${v("event")} is not null;`
      : ""
  }
${lockTable(n.table("deliveries"))}${
    scoped
      ? `
grant select (${deliveryColumns(n)}) on ${n.table("deliveries")} to authenticated;${policy(
          "deliveries",
          "bsb_webhook_deliveries_read",
          { command: "select", using: n.member(v("tenant"), "read") },
        )}`
      : ""
  }${n.partitioned ? `\n\n${MONTHLY_PARTITIONS}\n${registerPartitions(n.table("deliveries"))}` : ""}`;

  return [endpoints, secrets, deliveries].join("\n");
}

/**
 * The deliveries columns a member with the read permission selects: every one
 * but the payload, which holds the record the event carries and goes out only
 * through `get_webhook_delivery` to a caller who may read it.
 */
function deliveryColumns(n: HookNames): string {
  return Object.keys(NAMES.tables["deliveries"]?.columns ?? {})
    .filter((logical) => logical !== "payload" && n.has("deliveries", logical))
    .map((logical) => n.col("deliveries", logical))
    .join(", ");
}

/**
 * An endpoint gets the events its owner may read, so the owner is whoever last
 * pointed it: a signed-in caller who creates it, changes its URL, its event
 * types, its record tables or its owner, or turns it back on, becomes the
 * owner, and the deliveries still queued for the old owner are dead-lettered.
 * The service role keeps the owner it sets. The trigger sorts after
 * `bsb_actor`, so a created-by stamp can't put the old owner back. An endpoint
 * whose owner goes away (its user is deleted) is turned off with its queued
 * deliveries, because an endpoint without an owner gets what a service
 * principal's would.
 */
function ownership(ctx: BlockSqlContext, n: HookNames): string {
  const trigger = ctx.trigger("webhook_endpoint_owner");
  const fn = ctx.fn("own_webhook_endpoint");

  if (!n.owned) {
    return `drop trigger if exists ${trigger} on ${n.table("endpoints")};`;
  }

  const d = (logical: string) => n.col("endpoints", logical);
  const v = (logical: string) => n.col("deliveries", logical);

  const pointed = [
    `new.${d("url")} is distinct from old.${d("url")}`,
    `new.${d("eventTypes")} is distinct from old.${d("eventTypes")}`,
    ...(n.has("endpoints", "recordTables")
      ? [`new.${d("recordTables")} is distinct from old.${d("recordTables")}`]
      : []),
    `new.${d("createdBy")} is distinct from old.${d("createdBy")}`,
    `(new.${d("enabled")} and not old.${d("enabled")})`,
  ];

  const stamp = [
    n.has("deliveries", "lastError")
      ? `, ${v("lastError")} = 'The endpoint changed owner'`
      : "",
    n.has("deliveries", "processedAt") ? `, ${v("processedAt")} = now()` : "",
    touched(n, "deliveries"),
  ].join("");

  const disabled = [
    n.has("endpoints", "disabledAt")
      ? `\n    new.${d("disabledAt")} := now();`
      : "",
    n.has("endpoints", "disabledReason")
      ? `\n    new.${d("disabledReason")} := 'owner_removed';`
      : "",
  ].join("");

  return `
create or replace function ${fn}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'UPDATE' and old.${d("createdBy")} is not null and new.${d("createdBy")} is null then
    new.${d("enabled")} := false;${disabled}
    update ${n.table("deliveries")} v
    set ${v("status")} = ${n.status("dead")}, ${v("leasedUntil")} = null${stamp}
    where v.${v("endpoint")} = new.${d("id")}
      and v.${v("status")} in (${n.status("pending")}, ${n.status("retrying")}, ${n.status("delivering")});
    return new;
  end if;
  if (${SERVICE_CALLER}) or auth.uid() is null then
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.${d("createdBy")} := auth.uid();
    return new;
  end if;
  if ${pointed.join("\n    or ")} then
    new.${d("createdBy")} := auth.uid();
    new.${d("ownerChangedAt")} := clock_timestamp();
    update ${n.table("deliveries")} v
    set ${v("status")} = ${n.status("dead")}, ${v("leasedUntil")} = null${stamp}
    where v.${v("endpoint")} = new.${d("id")}
      and v.${v("status")} in (${n.status("pending")}, ${n.status("retrying")}, ${n.status("delivering")});
  end if;
  return new;
end;
$$;
revoke execute on function ${fn}() from public, anon, authenticated;
drop trigger if exists ${trigger} on ${n.table("endpoints")};
create trigger ${trigger} before insert or update on ${n.table("endpoints")}
  for each row execute function ${fn}();`;
}

/** Re-enabling an endpoint clears its failure streak. */
function reenable(ctx: BlockSqlContext, n: HookNames): string {
  const d = (logical: string) => n.col("endpoints", logical);

  const resets = [
    n.has("endpoints", "failingSince")
      ? `new.${d("failingSince")} := null;`
      : "",
    n.has("endpoints", "disabledAt") ? `new.${d("disabledAt")} := null;` : "",
    n.has("endpoints", "disabledReason")
      ? `new.${d("disabledReason")} := null;`
      : "",
  ].filter(Boolean);

  const trigger = ctx.trigger("webhook_endpoint_reenable");

  if (resets.length === 0) {
    return `drop trigger if exists ${trigger} on ${n.table("endpoints")};`;
  }

  return `
create or replace function ${ctx.fn("reset_webhook_endpoint")}()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.${d("enabled")} and not old.${d("enabled")} then
    ${resets.join("\n    ")}
  end if;
  return new;
end;
$$;
revoke execute on function ${ctx.fn("reset_webhook_endpoint")}() from public, anon, authenticated;
drop trigger if exists ${trigger} on ${n.table("endpoints")};
create trigger ${trigger} before update of ${d("enabled")} on ${n.table("endpoints")}
  for each row execute function ${ctx.fn("reset_webhook_endpoint")}();`;
}

/** Deleting a secret row (or its endpoint) deletes its Vault secret. */
function vaultCleanup(ctx: BlockSqlContext, n: HookNames): string {
  const t = n.table("secrets");
  const trigger = ctx.trigger("webhook_secret_vault");

  if (!n.vault) {
    return `drop trigger if exists ${trigger} on ${t};`;
  }

  return `
create or replace function ${ctx.fn("drop_webhook_vault_secret")}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from vault.secrets vs where vs.id = old.${n.col("secrets", "vaultId")};
  return null;
end;
$$;
revoke execute on function ${ctx.fn("drop_webhook_vault_secret")}() from public, anon, authenticated;
drop trigger if exists ${trigger} on ${t};
create trigger ${trigger} after delete on ${t}
  for each row execute function ${ctx.fn("drop_webhook_vault_secret")}();`;
}

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const n = hookNames(ctx, layout);

  requireAdoptedFormat(ctx, n);

  return [
    `${schemaPreamble(ctx)}${tables(ctx, n)}${ctx.owns("endpoints") ? "" : formatDefault(ctx, n)}`,
    reenable(ctx, n),
    ownership(ctx, n),
    vaultCleanup(ctx, n),
    functions(ctx, n, deliveryFunctions(ctx, n)),
    endpointFunctions(ctx, n),
  ].join("\n");
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "publish_webhook_event",
      args: ["text", "jsonb", "{id}", "text", "text", "text"],
      returns: "integer",
    },
    { name: "publish_webhook_events", args: ["jsonb"], returns: "jsonb" },
    {
      name: "dispatch_webhook",
      args: ["uuid", "text", "jsonb", "text", "text"],
      returns: "uuid",
    },
    {
      name: "claim_webhook_deliveries",
      args: ["integer", "interval", "integer"],
      returns: "jsonb",
    },
    {
      name: "complete_webhook_delivery",
      args: ["uuid", "jsonb"],
      returns: "text",
    },
    { name: "redeliver_webhook", args: ["uuid"], returns: "uuid" },
    { name: "get_webhook_delivery", args: ["uuid"], returns: "jsonb" },
    {
      name: "purge_webhook_deliveries",
      args: ["interval", "boolean", "integer"],
      returns: "integer",
    },
    {
      name: "rotate_webhook_secret",
      args: ["uuid", "interval", "text"],
      returns: "text",
    },
    { name: "webhook_secrets", args: ["uuid"], returns: "text[]" },
    {
      name: "create_webhook_endpoint",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "update_webhook_endpoint",
      args: ["uuid", "jsonb"],
      returns: "jsonb",
    },
    { name: "list_webhook_endpoints", args: ["{id}"], returns: "jsonb" },
    { name: "delete_webhook_endpoint", args: ["uuid"], returns: "boolean" },
  ];
}

const CONTRIBUTES: BlockContributes = {
  housekeeping: (own) => [
    {
      job: own.fnName("purge_webhook_deliveries"),
      function: own.fn("purge_webhook_deliveries"),
      every: "1 day",
    },
  ],
};

export const WEBHOOKS: BlockSqlDefinition = {
  contributes: CONTRIBUTES,
  name: "webhooks",
  title: "Outgoing webhooks",
  description:
    "Outgoing webhooks: endpoints subscribed to event types, a delivery log unique per endpoint and event with leases and retries, direct dispatch, secrets in Vault with overlap while rotating, auto-disable after an endpoint keeps failing and redelivery.",
  requires: ["updated-at", "housekeeping"],
  integrates: ["permissions", "service-accounts", "data-lifecycle"],
  providerFunctions: ["idsWithFor"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 9,
  names: NAMES,
  contract,
  build,
};
