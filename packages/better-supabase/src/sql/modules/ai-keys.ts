import type { AiKeysEvents } from "../../blocks/ai-keys/events.ts";
import type {
  BlockSqlContext,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition } from "../module-types.ts";
import type { Columns } from "./module-columns.ts";

import { sqlIdent } from "../../core/template.ts";
import { createdOrUpdated } from "../event-verbs.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import {
  fail,
  raise,
  revokeTable,
  schemaPreamble,
  SERVICE_CALLER,
  serviceGrant,
  userGrant,
} from "../shared.ts";
import { tenantRefGuard } from "./credentials.ts";
import { asText } from "./over-app.ts";
import { moduleOperations } from "./permissions-model.ts";

const KEYS = {
  id: "id",
  tenant: "tenant_id",
  provider: "provider",
  name: "name",
  credentialRef: "credential_ref",
  settings: "settings",
  enabled: "enabled",
  createdBy: "created_by",
  lastUsedAt: "last_used_at",
  createdAt: "created_at",
  updatedAt: "updated_at",
} as const;

const BATCHES = {
  id: "id",
  tenant: "tenant_id",
  user: "user_id",
  provider: "provider",
  reference: "reference",
  status: "status",
  rawStatus: "raw_status",
  itemCount: "item_count",
  counts: "counts",
  error: "error",
  metadata: "metadata",
  resultsSaved: "results_saved",
  polls: "polls",
  nextPollAt: "next_poll_at",
  expiresAt: "expires_at",
  completedAt: "completed_at",
  createdAt: "created_at",
  updatedAt: "updated_at",
} as const;

const ITEMS = {
  batch: "batch_id",
  request: "request_id",
  tenant: "tenant_id",
  status: "status",
  output: "output",
  usage: "usage",
  error: "error",
  createdAt: "created_at",
} as const;

const EVENTS: BlockSqlEvents<AiKeysEvents> = {
  "ai_provider_key.created": {
    subject: "organizations",
    payload: ["organizationId", "keyId", "provider", "name"],
  },
  "ai_provider_key.updated": {
    subject: "organizations",
    payload: ["organizationId", "keyId", "provider", "name"],
  },
  "ai_provider_key.deleted": {
    subject: "organizations",
    payload: ["organizationId", "keyId", "provider", "name"],
  },
};

const NAMES: BlockSqlNames = {
  events: EVENTS,
  options: ["pollEvery"],
  tables: {
    keys: {
      name: "ai_provider_keys",
      columns: KEYS,
      lifecycle: { tenant: "tenant", credentials: ["credentialRef"] },
      app: {},
      optional: [
        "settings",
        "enabled",
        "createdBy",
        "lastUsedAt",
        "createdAt",
        "updatedAt",
      ],
    },
    batches: {
      name: "ai_batches",
      columns: BATCHES,
      lifecycle: { user: "user", tenant: "tenant" },
      app: {},
      optional: [
        "rawStatus",
        "itemCount",
        "counts",
        "error",
        "metadata",
        "polls",
        "expiresAt",
        "completedAt",
        "updatedAt",
      ],
      typed: ["status"],
    },
    items: {
      name: "ai_batch_items",
      columns: ITEMS,
      lifecycle: { tenant: "tenant" },
      app: {},
      optional: ["usage", "error", "createdAt"],
      typed: ["status"],
    },
  },
};

const SLUG = "^[a-z0-9][a-z0-9._-]{0,63}$";

/**
 * Matches a settings key, at any depth, whose name says it holds a secret. The
 * block's `upsert` refuses the same names before the call.
 */
const SECRET_SETTING =
  'lax $.** ? (@.type() == "object").keyvalue() ? (@.key like_regex "key|token|secret|passw|authorization" flag "i")';

/**
 * The quoted columns of `table`. A column the app's table lacks is empty, so
 * every use of an optional column checks `ctx.has` first.
 */
function presentColumns<T extends Readonly<Record<string, string>>>(
  ctx: BlockSqlContext,
  table: string,
  spec: T,
): Columns<T> {
  // SAFETY: the keys are spec's own keys, each mapped to its quoted name.
  return Object.fromEntries(
    Object.keys(spec).map((key) => [
      key,
      ctx.has(table, key) ? ctx.col(table, key) : "",
    ]),
  ) as Columns<T>;
}

/** `jsonb_build_object` over a spec's columns, `missing` for the ones absent. */
function presentJson(
  ctx: BlockSqlContext,
  table: string,
  spec: Readonly<Record<string, string>>,
  row: string,
  missing?: Readonly<Record<string, string>>,
): string {
  const pairs = Object.entries(spec).map(
    ([key, name]) =>
      `'${name}', ${ctx.has(table, key) ? `${row}.${ctx.col(table, key)}` : (missing?.[key] ?? "null")}`,
  );

  return `jsonb_build_object(${pairs.join(", ")})`;
}

const KEY_DEFAULTS = { settings: "'{}'::jsonb", enabled: "true" };

const BATCH_DEFAULTS = {
  itemCount: "0",
  counts: "'{}'::jsonb",
  metadata: "'{}'::jsonb",
  polls: "0",
};

function build(ctx: BlockSqlContext): string {
  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const k = presentColumns(ctx, "keys", KEYS);
  const b = presentColumns(ctx, "batches", BATCHES);
  const i = presentColumns(ctx, "items", ITEMS);
  const key = (column: keyof typeof KEYS): boolean => ctx.has("keys", column);

  const batch = (column: keyof typeof BATCHES): boolean =>
    ctx.has("batches", column);

  const item = (column: keyof typeof ITEMS): boolean =>
    ctx.has("items", column);

  const line = (present: boolean, definition: string): string =>
    present ? `\n  ${definition},` : "";

  const unique = (table: string, what: string, columns: string): string =>
    ctx.owns(table)
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName(table).name}_${what}_key`)} on ${ctx.table(table)} (${columns});`;

  const keys = ctx.table("keys");
  const batches = ctx.table("batches");
  const items = ctx.table("items");
  const permissions = moduleOperations("ai-keys");
  const use = ctx.permission("use", permissions.use);
  const manage = ctx.permission("manage", permissions.manage);
  const pollEvery = ctx.number("pollEvery", 60);

  if (!Number.isInteger(pollEvery) || pollEvery < 1) {
    throw new TypeError(
      "blocks.ai-keys.options.pollEvery must be a whole number of seconds",
    );
  }

  const keyJson = (row: string): string =>
    presentJson(ctx, "keys", KEYS, row, KEY_DEFAULTS);

  const keyEvent = (type: string, row: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${k.tenant}::text, 'keyId', ${row}.${k.id}, 'provider', ${row}.${k.provider}, 'name', ${row}.${k.name})`,
      subject: `'organizations/' || ${row}.${k.tenant}::text || '/ai-provider-keys/' || ${row}.${k.id}::text`,
      tenant: `${row}.${k.tenant}`,
      audit: {
        category: "security",
        targetType: "ai_provider_key",
        recordId: `${row}.${k.id}::text`,
        targetLabel: `${row}.${k.provider} || '/' || ${row}.${k.name}`,
      },
    });

  const batchJson = (row: string): string =>
    presentJson(ctx, "batches", BATCHES, row, BATCH_DEFAULTS);

  const itemJson = (row: string): string =>
    presentJson(ctx, "items", ITEMS, row);

  const batchStatus = (row: string): string =>
    asText(ctx, "batches", `${row}.${b.status}`);

  const keyIdKey = { expr: `x.${k.id}`, dir: "asc", type: "uuid" } as const;
  const batchIdKey = { expr: `x.${b.id}`, dir: "asc", type: "uuid" } as const;
  const never = "to_timestamp(0)";

  const keyProviderKeys = [
    { expr: `x.${k.provider}`, dir: "asc", type: "text" },
    { expr: `lower(x.${k.name})`, dir: "asc", type: "text" },
    keyIdKey,
  ] as const;

  const keyEnabled = key("enabled") ? `x.${k.enabled}::text` : "'true'";

  const keyPage = {
    name: "page_ai_provider_keys",
    from: keys,
    alias: "x",
    where: [
      `x.${k.tenant} = page_ai_provider_keys.tenant`,
      filterAny("provider", `x.${k.provider}`),
      filterAny("enabled", keyEnabled),
      `(v_search is null or x.${k.provider} ilike v_search or x.${k.name} ilike v_search)`,
    ],
    keys: keyProviderKeys,
    sorts: {
      provider: [
        { expr: `x.${k.provider}`, dir: "asc", type: "text" },
        keyIdKey,
      ],
      name: [
        { expr: `lower(x.${k.name})`, dir: "asc", type: "text" },
        keyIdKey,
      ],
      createdAt: [
        {
          expr: key("createdAt") ? `x.${k.createdAt}` : never,
          dir: "desc",
          type: "timestamptz",
        },
        keyIdKey,
      ],
    },
    facets: { provider: `x.${k.provider}`, enabled: keyEnabled },
    rowJson: keyJson("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("AI_KEYS_INVALID", message, "22023"),
  } as const;

  const batchPage = {
    name: "page_ai_batches",
    from: batches,
    alias: "x",
    where: [
      `x.${b.tenant} = page_ai_batches.tenant`,
      filterAny("status", batchStatus("x")),
      filterAny("provider", `x.${b.provider}`),
    ],
    keys: [
      { expr: `x.${b.createdAt}`, dir: "desc", type: "timestamptz" },
      batchIdKey,
    ],
    sorts: {
      createdAt: [
        { expr: `x.${b.createdAt}`, dir: "desc", type: "timestamptz" },
        batchIdKey,
      ],
      provider: [
        { expr: `x.${b.provider}`, dir: "asc", type: "text" },
        batchIdKey,
      ],
      status: [
        { expr: batchStatus("x"), dir: "asc", type: "text" },
        batchIdKey,
      ],
    },
    facets: { status: batchStatus("x"), provider: `x.${b.provider}` },
    rowJson: batchJson("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("AI_BATCH_INVALID", message, "22023"),
  } as const;

  const keyInsert: readonly (readonly [string, string])[] = [
    [k.tenant, "upsert_ai_provider_key.tenant"],
    [k.provider, "upsert_ai_provider_key.provider"],
    [k.name, "coalesce(upsert_ai_provider_key.name, 'default')"],
    [k.credentialRef, "upsert_ai_provider_key.credential_ref"],
    ...(key("settings")
      ? ([
          [k.settings, "coalesce(upsert_ai_provider_key.settings, '{}')"],
        ] as const)
      : []),
    ...(key("enabled")
      ? ([
          [k.enabled, "coalesce(upsert_ai_provider_key.enabled, true)"],
        ] as const)
      : []),
    ...(key("createdBy") ? ([[k.createdBy, "auth.uid()"]] as const) : []),
  ];

  const keyUpdate = [
    `${k.credentialRef} = excluded.${k.credentialRef}`,
    ...(key("settings") ? [`${k.settings} = excluded.${k.settings}`] : []),
    ...(key("enabled") ? [`${k.enabled} = excluded.${k.enabled}`] : []),
    ...(key("updatedAt") ? [`${k.updatedAt} = now()`] : []),
  ];

  const batchInsert: readonly (readonly [string, string])[] = [
    [b.tenant, "record_ai_batch.tenant"],
    [
      b.user,
      `case when ${SERVICE_CALLER} then (v_fields ->> 'user_id')::uuid else auth.uid() end`,
    ],
    [b.provider, "record_ai_batch.provider"],
    [b.reference, "record_ai_batch.reference"],
    [
      b.status,
      ctx.cast(
        "batches",
        "status",
        "coalesce(v_fields ->> 'status', 'pending')",
      ),
    ],
    ...(batch("rawStatus")
      ? ([[b.rawStatus, "v_fields ->> 'raw_status'"]] as const)
      : []),
    ...(batch("itemCount")
      ? ([
          [b.itemCount, "coalesce((v_fields ->> 'item_count')::integer, 0)"],
        ] as const)
      : []),
    ...(batch("counts")
      ? ([[b.counts, "coalesce(v_fields -> 'counts', '{}')"]] as const)
      : []),
    ...(batch("metadata")
      ? ([[b.metadata, "coalesce(v_fields -> 'metadata', '{}')"]] as const)
      : []),
    ...(batch("expiresAt")
      ? ([[b.expiresAt, "(v_fields ->> 'expires_at')::timestamptz"]] as const)
      : []),
    [b.nextPollAt, `now() + interval '${pollEvery} seconds'`],
  ];

  const batchUpdate = [
    `${b.status} = ${ctx.cast("batches", "status", `coalesce(v_fields ->> 'status', ${batchStatus("x")})`)}`,
    ...(batch("rawStatus")
      ? [
          `${b.rawStatus} = coalesce(v_fields ->> 'raw_status', x.${b.rawStatus})`,
        ]
      : []),
    ...(batch("counts")
      ? [`${b.counts} = coalesce(v_fields -> 'counts', x.${b.counts})`]
      : []),
    ...(batch("error")
      ? [
          `${b.error} = case when v_fields ? 'error' then left(v_fields ->> 'error', 4000) else x.${b.error} end`,
        ]
      : []),
    ...(batch("expiresAt")
      ? [
          `${b.expiresAt} = coalesce((v_fields ->> 'expires_at')::timestamptz, x.${b.expiresAt})`,
        ]
      : []),
    `${b.resultsSaved} = coalesce((v_fields ->> 'results_saved')::boolean, x.${b.resultsSaved})`,
    `${b.nextPollAt} = case when v_fields ? 'next_poll_at' then (v_fields ->> 'next_poll_at')::timestamptz else x.${b.nextPollAt} end`,
    ...(batch("completedAt")
      ? [
          `${b.completedAt} = case when coalesce(v_fields ->> 'status', ${batchStatus("x")}) <> 'pending' then coalesce(x.${b.completedAt}, now()) else null end`,
        ]
      : []),
    ...(batch("updatedAt") ? [`${b.updatedAt} = now()`] : []),
  ];

  const itemInsert: readonly (readonly [string, string])[] = [
    [i.batch, "upsert_ai_batch_items.id"],
    [i.request, "item ->> 'request_id'"],
    [i.tenant, "v_tenant"],
    [i.status, ctx.cast("items", "status", "item ->> 'status'")],
    [i.output, "item -> 'output'"],
    ...(item("usage") ? ([[i.usage, "item -> 'usage'"]] as const) : []),
    ...(item("error")
      ? ([[i.error, "left(item ->> 'error', 4000)"]] as const)
      : []),
  ];

  const enabledKey = (row: string): string =>
    key("enabled") ? ` and ${row}.${k.enabled}` : "";

  const touchUsed = key("lastUsedAt")
    ? `
  with touched as (
    update ${keys} y set ${k.lastUsedAt} = now()
    where y.${k.tenant} = ai_provider_keys_for.tenant${enabledKey("y")}
      and (ai_provider_keys_for.providers is null or y.${k.provider} = any (ai_provider_keys_for.providers))
      and (y.${k.lastUsedAt} is null or y.${k.lastUsedAt} < now() - interval '1 minute')
    returning y.${k.id}
  )`
    : "";

  const refCheck = (column: string): string =>
    `check (jsonb_typeof(${column}) = 'object' and ${column} ? 'provider')`;

  return `${schemaPreamble(ctx)}
-- A tenant's own provider keys (BYOK). credential_ref names the key in a
-- CredentialProvider, such as Vault; the key itself is never stored here.
-- settings holds the provider's other options (a region, a project id) and
-- must not hold secrets: upsert_ai_provider_key refuses a key named like one.
-- last_used_at is when ai_provider_keys_for last resolved the key, to the
-- minute.
create table if not exists ${keys} (
  ${k.id} uuid primary key default gen_random_uuid(),
  ${k.tenant} ${id} not null,
  ${k.provider} text not null check (${k.provider} ~ '${SLUG}'),
  ${k.name} text not null default 'default' check (length(${k.name}) between 1 and 100),
  ${k.credentialRef} jsonb not null ${refCheck(k.credentialRef)},${line(key("settings"), `${k.settings} jsonb not null default '{}' check (jsonb_typeof(${k.settings}) = 'object')`)}${line(key("enabled"), `${k.enabled} boolean not null default true`)}${line(key("createdBy"), `${k.createdBy} uuid references auth.users (id) on delete set null`)}${line(key("lastUsedAt"), `${k.lastUsedAt} timestamptz`)}${line(key("createdAt"), `${k.createdAt} timestamptz not null default now()`)}${line(key("updatedAt"), `${k.updatedAt} timestamptz not null default now()`)}
  unique (${k.tenant}, ${k.provider}, ${k.name})
);${unique("keys", "name", `${k.tenant}, ${k.provider}, ${k.name}`)}${key("createdBy") ? `\ncreate index if not exists ai_provider_keys_created_by_idx on ${keys} (${k.createdBy});` : ""}
alter table ${keys} enable row level security;
${revokeTable(keys)}
grant select on ${keys} to authenticated;
grant all on ${keys} to service_role;
${renderPolicy(makePolicy({ table: keys, name: "ai_provider_keys_read", command: "select", roles: ["authenticated"], using: ctx.scope.check(k.tenant, manage) }), { target: keys })}

-- Batch jobs started with a provider's batch API, polled until they finish.
-- reference is the SDK's batch reference ({ version, id, provider }).
create table if not exists ${batches} (
  ${b.id} uuid primary key default gen_random_uuid(),
  ${b.tenant} ${id} not null,
  ${b.user} uuid references auth.users (id) on delete cascade,
  ${b.provider} text not null check (length(${b.provider}) between 1 and 100),
  ${b.reference} jsonb not null check (jsonb_typeof(${b.reference}) = 'object'),
  ${b.status} text not null default 'pending' check (${b.status} in ('pending', 'completed', 'failed', 'cancelled')),${line(batch("rawStatus"), `${b.rawStatus} text check (length(${b.rawStatus}) <= 100)`)}${line(batch("itemCount"), `${b.itemCount} integer not null default 0 check (${b.itemCount} >= 0)`)}${line(batch("counts"), `${b.counts} jsonb not null default '{}' check (jsonb_typeof(${b.counts}) = 'object')`)}${line(batch("error"), `${b.error} text check (length(${b.error}) <= 4000)`)}${line(batch("metadata"), `${b.metadata} jsonb not null default '{}' check (jsonb_typeof(${b.metadata}) = 'object')`)}
  ${b.resultsSaved} boolean not null default false,${line(batch("polls"), `${b.polls} integer not null default 0`)}
  ${b.nextPollAt} timestamptz default now(),${line(batch("expiresAt"), `${b.expiresAt} timestamptz`)}${line(batch("completedAt"), `${b.completedAt} timestamptz`)}
  ${b.createdAt} timestamptz not null default now()${batch("updatedAt") ? `,\n  ${b.updatedAt} timestamptz not null default now()` : ""}
);
create index if not exists ai_batches_due_idx on ${batches} (${b.nextPollAt}) where ${b.status} = 'pending' or not ${b.resultsSaved};
create index if not exists ai_batches_tenant_idx on ${batches} (${b.tenant}, ${b.createdAt} desc, ${b.id} desc);
create index if not exists ai_batches_user_idx on ${batches} (${b.user});
alter table ${batches} enable row level security;
${revokeTable(batches)}
grant select on ${batches} to authenticated;
grant all on ${batches} to service_role;
${renderPolicy(makePolicy({ table: batches, name: "ai_batches_read", command: "select", roles: ["authenticated"], using: `${b.user} = (select auth.uid()) or ${ctx.scope.check(b.tenant, manage)}` }), { target: batches })}

create table if not exists ${items} (
  ${i.batch} uuid not null references ${batches} (${b.id}) on delete cascade,
  ${i.request} text not null check (length(${i.request}) between 1 and 200),
  ${i.tenant} ${id} not null,
  ${i.status} text not null check (${i.status} in ('succeeded', 'failed', 'cancelled', 'expired')),
  ${i.output} jsonb,${line(item("usage"), `${i.usage} jsonb`)}${line(item("error"), `${i.error} text check (length(${i.error}) <= 4000)`)}${line(item("createdAt"), `${i.createdAt} timestamptz not null default now()`)}
  primary key (${i.batch}, ${i.request})
);${unique("items", "request", `${i.batch}, ${i.request}`)}
create index if not exists ai_batch_items_tenant_idx on ${items} (${i.tenant});
alter table ${items} enable row level security;
${revokeTable(items)}
grant select on ${items} to authenticated;
grant all on ${items} to service_role;
${renderPolicy(makePolicy({ table: items, name: "ai_batch_items_read", command: "select", roles: ["authenticated"], using: `exists (select 1 from ${batches} y where y.${b.id} = ${i.batch})` }), { target: items })}

create or replace function ${fn("list_ai_provider_keys")}(tenant ${id})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${keyJson("x")} order by x.${k.provider}, x.${k.name}), '[]')
  from ${keys} x where x.${k.tenant} = list_ai_provider_keys.tenant
$$;
${userGrant(`${fn("list_ai_provider_keys")}(${id})`)}

-- The tenant's provider keys as a keyset page (ADR 1077), by provider and
-- name. filters is { provider, enabled (a value or a list), search (provider,
-- name), sort (provider, name, createdAt), direction, facet, count, limit,
-- after, paged, total, totalCap }.
create or replace function ${fn("page_ai_provider_keys")}(tenant ${id}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_ai_provider_keys.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(keyPage)}
begin
  ${listBody(keyPage)}
end;
$$;
${userGrant(`${fn("page_ai_provider_keys")}(${id}, jsonb)`)}

-- One provider key the caller can read, or null.
create or replace function ${fn("get_ai_provider_key")}(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${keyJson("x")} from ${keys} x where x.${k.id} = get_ai_provider_key.id
$$;
${userGrant(`${fn("get_ai_provider_key")}(uuid)`)}

-- Adds or replaces a tenant's key for a provider (${manage} or the service
-- role). Returns the key and the credential_ref it replaced, which the caller
-- revokes when it differs.
create or replace function ${fn("upsert_ai_provider_key")}(tenant ${id}, provider text, credential_ref jsonb, name text default 'default', settings jsonb default '{}', enabled boolean default true)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_old jsonb;
  v_inserted boolean;
  v_row ${keys}%rowtype;
begin
  if not (${SERVICE_CALLER} or ${ctx.scope.can("upsert_ai_provider_key.tenant", manage)}) then
    ${raise("you may not manage provider keys here", "42501", "AI_PROVIDER_KEY_FORBIDDEN")}
  end if;
  ${tenantRefGuard("upsert_ai_provider_key.credential_ref", "upsert_ai_provider_key.tenant")}
  if jsonb_typeof(upsert_ai_provider_key.settings) = 'object' and jsonb_path_exists(upsert_ai_provider_key.settings, '${SECRET_SETTING}') then
    ${raise("settings must not hold secrets: store them in the credential", "22023", "AI_PROVIDER_KEY_SETTINGS_SECRET")}
  end if;
  if coalesce(upsert_ai_provider_key.settings ->> 'baseURL', 'https://') !~* '^https://' then
    ${raise("settings.baseURL must be an https URL", "22023", "AI_PROVIDER_KEY_BASE_URL_UNSAFE")}
  end if;
  select x.${k.credentialRef} into v_old from ${keys} x
  where x.${k.tenant} = upsert_ai_provider_key.tenant and x.${k.provider} = upsert_ai_provider_key.provider and x.${k.name} = coalesce(upsert_ai_provider_key.name, 'default')
  for update;
  v_inserted := not found;
  insert into ${keys} (${keyInsert.map(([column]) => column).join(", ")})
  values (${keyInsert.map(([, value]) => value).join(", ")})
  on conflict (${k.tenant}, ${k.provider}, ${k.name}) do update set
    ${keyUpdate.join(",\n    ")}
  returning * into v_row;
  ${createdOrUpdated("v_inserted", (verb) => keyEvent(`ai_provider_key.${verb}`, "v_row"))}
  return jsonb_build_object('key', ${keyJson("v_row")}, 'replaced', v_old);
end;
$$;
${userGrant(`${fn("upsert_ai_provider_key")}(${id}, text, jsonb, text, jsonb, boolean)`)}

-- Deletes a key (${manage} or the service role) and returns it, so the caller
-- revokes its credential; null when there is no such key.
create or replace function ${fn("delete_ai_provider_key")}(id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${keys}%rowtype;
begin
  select * into v_row from ${keys} x where x.${k.id} = delete_ai_provider_key.id for update;
  if not found or not (${SERVICE_CALLER} or ${ctx.scope.can(`v_row.${k.tenant}`, manage)}) then
    return null;
  end if;
  delete from ${keys} x where x.${k.id} = v_row.${k.id};
  ${keyEvent("ai_provider_key.deleted", "v_row")}
  return ${keyJson("v_row")};
end;
$$;
${userGrant(`${fn("delete_ai_provider_key")}(uuid)`)}

-- Deletes every key of a tenant and returns them (service role), for the
-- step that revokes their credentials when a tenant is deleted.
create or replace function ${fn("delete_ai_provider_keys")}(tenant ${id})
returns jsonb
language sql
security definer
set search_path = ''
as $$
  with gone as (
    delete from ${keys} x where x.${k.tenant} = delete_ai_provider_keys.tenant returning x.*
  )
  select coalesce(jsonb_agg(${keyJson("gone")}), '[]') from gone
$$;
${serviceGrant(`${fn("delete_ai_provider_keys")}(${id})`)}

-- The enabled keys of a tenant, for the request that resolves them (service
-- role). Stamps last_used_at on each, at most once a minute.
create or replace function ${fn("ai_provider_keys_for")}(tenant ${id}, providers text[] default null)
returns jsonb
language sql
volatile
security definer
set search_path = ''
as $$${touchUsed}
  select coalesce(jsonb_agg(${keyJson("x")} order by x.${k.provider}, x.${k.name}), '[]')
  from ${keys} x
  where x.${k.tenant} = ai_provider_keys_for.tenant${enabledKey("x")}
    and (ai_provider_keys_for.providers is null or x.${k.provider} = any (ai_provider_keys_for.providers))
$$;
${serviceGrant(`${fn("ai_provider_keys_for")}(${id}, text[])`)}

-- Records a started batch (${use} or the service role). fields: user_id
-- (service role only), item_count, metadata, status, raw_status, counts,
-- expires_at.
create or replace function ${fn("record_ai_batch")}(tenant ${id}, provider text, reference jsonb, fields jsonb default '{}')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${batches}%rowtype;
  v_fields jsonb := coalesce(record_ai_batch.fields, '{}');
begin
  if not (${SERVICE_CALLER} or (auth.uid() is not null and ${ctx.scope.can("record_ai_batch.tenant", use)})) then
    ${raise("you may not start batches here", "42501", "AI_BATCH_FORBIDDEN")}
  end if;
  insert into ${batches} (${batchInsert.map(([column]) => column).join(", ")})
  values (
    ${batchInsert.map(([, value]) => value).join(",\n    ")}
  )
  returning * into v_row;
  return ${batchJson("v_row")};
end;
$$;
${userGrant(`${fn("record_ai_batch")}(${id}, text, jsonb, jsonb)`)}

-- Writes what a poll learned (service role). fields: status, raw_status,
-- counts, error, expires_at, results_saved, next_poll_at.
create or replace function ${fn("update_ai_batch")}(id uuid, fields jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row ${batches}%rowtype;
  v_fields jsonb := coalesce(update_ai_batch.fields, '{}');
begin
  ${requireTouched(
    `update ${batches} x set
    ${batchUpdate.join(",\n    ")}
  where x.${b.id} = update_ai_batch.id
  returning * into v_row;`,
    raise(
      "batch % not found",
      "P0002",
      "AI_BATCH_NOT_FOUND",
      "update_ai_batch.id",
    ),
  )}
  return ${batchJson("v_row")};
end;
$$;
${serviceGrant(`${fn("update_ai_batch")}(uuid, jsonb)`)}

-- Claims batches to poll (service role): pending ones, and finished ones
-- whose results aren't saved yet. Each claim pushes next_poll_at out by
-- lease_seconds, so two pollers don't take the same batch.
create or replace function ${fn("due_ai_batches")}(batch integer default 20, lease_seconds integer default 300)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
begin
  with due as (
    select y.${b.id} from ${batches} y
    where (y.${b.status} = 'pending' or not y.${b.resultsSaved}) and y.${b.nextPollAt} <= now()
    order by y.${b.nextPollAt}
    limit least(greatest(due_ai_batches.batch, 1), 200)
    for update skip locked
  ), claimed as (
    update ${batches} x set
      ${[
        ...(batch("polls") ? [`${b.polls} = x.${b.polls} + 1`] : []),
        `${b.nextPollAt} = now() + make_interval(secs => greatest(due_ai_batches.lease_seconds, 1))`,
        ...(batch("updatedAt") ? [`${b.updatedAt} = now()`] : []),
      ].join(",\n      ")}
    from due where x.${b.id} = due.${b.id}
    returning x.*
  )
  select coalesce(jsonb_agg(${batchJson("claimed")}), '[]') into v_rows from claimed;
  return v_rows;
end;
$$;
${serviceGrant(`${fn("due_ai_batches")}(integer, integer)`)}

-- Saves result items: { "items": [{ "request_id", "status", "output",
-- "usage", "error" }] } (service role). Returns how many were written.
create or replace function ${fn("upsert_ai_batch_items")}(id uuid, items jsonb)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tenant ${id};
  v_items jsonb := case when jsonb_typeof(upsert_ai_batch_items.items) = 'object' then upsert_ai_batch_items.items -> 'items' else upsert_ai_batch_items.items end;
  v_count integer;
begin
  ${loadRecordUnguarded(`select x.${b.tenant} into v_tenant from ${batches} x where x.${b.id} = upsert_ai_batch_items.id;`, raise("batch % not found", "P0002", "AI_BATCH_NOT_FOUND", "upsert_ai_batch_items.id"), "service caller")}
  insert into ${items} (${itemInsert.map(([column]) => column).join(", ")})
  select ${itemInsert.map(([, value]) => value).join(", ")}
  from jsonb_array_elements(case when jsonb_typeof(v_items) = 'array' then v_items else '[]' end) item
  on conflict (${i.batch}, ${i.request}) do update set
    ${itemInsert
      .slice(3)
      .map(([column]) => `${column} = excluded.${column}`)
      .join(",\n    ")};
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
${serviceGrant(`${fn("upsert_ai_batch_items")}(uuid, jsonb)`)}

create or replace function ${fn("get_ai_batch")}(id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${batchJson("x")} from ${batches} x where x.${b.id} = get_ai_batch.id
$$;
${userGrant(`${fn("get_ai_batch")}(uuid)`)}

create or replace function ${fn("list_ai_batches")}(tenant ${id}, status text default null, max_rows integer default 50)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${batchJson("x")} order by x.${b.createdAt} desc), '[]')
  from (
    select * from ${batches} y
    where y.${b.tenant} = list_ai_batches.tenant and (list_ai_batches.status is null or ${batchStatus("y")} = list_ai_batches.status)
    order by y.${b.createdAt} desc
    limit least(greatest(list_ai_batches.max_rows, 1), 200)
  ) x
$$;
${userGrant(`${fn("list_ai_batches")}(${id}, text, integer)`)}

-- The tenant's batches as a keyset page (ADR 1077), newest first. filters is
-- { status, provider (a value or a list), sort (createdAt, provider, status),
-- direction, facet, count, limit, after, paged, total, totalCap }.
-- Batches have no text, so there is no search.
create or replace function ${fn("page_ai_batches")}(tenant ${id}, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_ai_batches.filters, '{}'::jsonb);
  ${listDeclare(batchPage)}
begin
  ${listBody(batchPage)}
end;
$$;
${userGrant(`${fn("page_ai_batches")}(${id}, jsonb)`)}

-- A page of a batch's results, after request_id after.
create or replace function ${fn("list_ai_batch_items")}(id uuid, after text default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${itemJson("x")} order by x.${i.request}), '[]')
  from (
    select * from ${items} y
    where y.${i.batch} = list_ai_batch_items.id and (list_ai_batch_items.after is null or y.${i.request} > list_ai_batch_items.after)
    order by y.${i.request}
    limit least(greatest(list_ai_batch_items.max_rows, 1), 1000)
  ) x
$$;
${userGrant(`${fn("list_ai_batch_items")}(uuid, text, integer)`)}`;
}

export const AI_PROVIDERS: BlockSqlDefinition = {
  name: "ai-keys",
  scopes: ["tenant"],
  title: "AI providers",
  description:
    "A tenant's own provider keys as credential_ref rows, and a registry of provider batch jobs with their results and a poll claim. Sandboxes live in ai-chat.",
  requires: ["memberships", "permissions"],
  integrates: ["ai-chat"],
  target: "schema",
  version: 3,
  names: NAMES,
  upgrades: [
    {
      from: 2,
      description:
        "ai_provider_keys gains last_used_at, which ai_provider_keys_for stamps at most once a minute, so that function is no longer stable. upsert_ai_provider_key refuses settings with a key named like a secret (key, token, secret, password, authorization) at any depth (AI_PROVIDER_KEY_SETTINGS_SECRET) and a settings.baseURL that is not https (AI_PROVIDER_KEY_BASE_URL_UNSAFE). Stored settings are not re-checked: select the rows whose settings match the same JSON path to find them.",
      sql: () => "",
    },
  ],
  build,
};
