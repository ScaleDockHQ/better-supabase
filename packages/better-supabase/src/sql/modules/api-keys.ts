import type { ApiKeysEvents } from "../../blocks/api-keys/events.ts";
import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlEvents,
  BlockSqlNames,
} from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { sqlIdent, sqlString } from "../../core/template.ts";
import {
  filterAny,
  listBody,
  listDeclare,
  searchPattern,
} from "../list-template.ts";
import {
  ensureCheck,
  extraFieldsArg,
  extraFieldsJson,
  fail,
  lockTable,
  schemaPreamble,
  SERVICE_CALLER,
  writeExtraColumns,
} from "../shared.ts";
import { accessModel, moduleOperations } from "./permissions-model.ts";
import { interactiveOnlyKeys } from "./permissions-operations.ts";
import { providerSql, providerTenantFilter } from "./permissions-provider.ts";

const EVENTS: BlockSqlEvents<ApiKeysEvents> = {
  "api_key.created": {
    subject: "api-keys",
    payload: ["keyId", "organizationId", "userId", "name", "publicId"],
  },
  "api_key.revoked": {
    subject: "api-keys",
    payload: ["keyId", "organizationId", "userId", "name", "publicId"],
  },
  "api_key.rotated": {
    subject: "api-keys",
    payload: [
      "keyId",
      "organizationId",
      "userId",
      "name",
      "publicId",
      "previousKeyId",
    ],
  },
};

/** The keys a key read returns, which no extra column may shadow. */
const KEY_KEYS: readonly string[] = [
  "id",
  "organization_id",
  "user_id",
  "name",
  "prefix",
  "public_id",
  "scopes",
  "kind",
  "rate_limit",
  "expires_at",
  "last_used_at",
  "revoked_at",
  "rotated_from",
  "created_by",
  "created_at",
  "state",
  "successor_id",
  "status",
  "key",
  "fields",
];

const NAMES: BlockSqlNames = {
  entities: { api_key: { table: "keys", singular: "api_key", primary: true } },
  events: EVENTS,
  options: ["scopes", "kinds", "touchInterval", "prefix"],
  tables: {
    keys: {
      name: "api_keys",
      lifecycle: { tenant: "tenant", export: false },
      columns: {
        id: "id",
        tenant: "tenant_id",
        user: "user_id",
        name: "name",
        prefix: "prefix",
        publicId: "public_id",
        secretHash: "secret_hash",
        scopes: "scopes",
        kind: "kind",
        rateLimit: "rate_limit",
        windowStart: "window_started_at",
        windowHits: "window_hits",
        expiresAt: "expires_at",
        lastUsedAt: "last_used_at",
        revokedAt: "revoked_at",
        rotatedFrom: "rotated_from",
        createdBy: "created_by",
        createdAt: "created_at",
      },
      app: {},
      optional: [
        "kind",
        "rateLimit",
        "windowStart",
        "windowHits",
        "lastUsedAt",
        "rotatedFrom",
        "createdBy",
      ],
      typed: ["kind"],
    },
  },
};

const SCOPE = /^(\*|[A-Za-z][A-Za-z0-9_.:-]*)$/;
const PREFIX = /^[a-z][a-z0-9]*$/;
const KIND = /^[a-z][a-z0-9_-]*$/;

/**
 * `blocks.api-keys.options.scopes`: the scopes a key may carry, every scope
 * when unset, or `"catalog"` for the authorization provider's permission keys
 * (`authorization.permissions`).
 */
function allowedScopes(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): readonly string[] | undefined {
  const option = ctx.option("scopes");

  if (option === undefined) {
    return undefined;
  }

  if (option === "catalog") {
    if (!layout.permissionCatalog) {
      throw new TypeError(
        'blocks.api-keys.options.scopes is "catalog", but the config has no authorization.permissions to read. Set authorization, or list the scopes.',
      );
    }

    return layout.permissionCatalog;
  }

  const scopes = ctx.list("scopes", []);

  for (const scope of scopes) {
    if (!SCOPE.test(scope)) {
      throw new TypeError(
        `blocks.api-keys.options.scopes: "${scope}" is not a scope. Use names such as "deals:read" or "invoice.read"`,
      );
    }
  }

  return scopes;
}

/** `blocks.api-keys.options.kinds`: the kinds a key may have, any when unset. */
function kindsOf(ctx: BlockSqlContext): readonly string[] {
  const kinds = ctx.list("kinds", []);

  for (const kind of kinds) {
    if (!KIND.test(kind)) {
      throw new TypeError(
        `blocks.api-keys.options.kinds: "${kind}" is not a kind. Use lowercase names such as "client" or "export"`,
      );
    }
  }

  return kinds;
}

function prefixOf(ctx: BlockSqlContext): string {
  const prefix = ctx.text("prefix", "bs");

  if (!PREFIX.test(prefix)) {
    throw new TypeError(
      `blocks.api-keys.options.prefix must be lowercase letters and digits, not "${prefix}"`,
    );
  }

  return prefix;
}

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const id = ctx.idType;
  const t = ctx.table("keys");
  const c = (logical: string): string => ctx.col("keys", logical);
  const fn = (name: string): string => ctx.fn(name);
  const has = (logical: string): boolean => ctx.has("keys", logical);

  const of = (alias: string, logical: string, absent = "null"): string =>
    has(logical) ? `${alias}.${c(logical)}` : absent;

  const owns = ctx.owns("keys");
  const kind = has("kind");
  const rotates = has("rotatedFrom");
  const touches = has("lastUsedAt");
  const limits = has("rateLimit") && has("windowStart") && has("windowHits");

  const line = (logical: string, type: (col: string) => string): string =>
    has(logical) ? `  ${c(logical)} ${type(c(logical))},\n` : "";

  const permissions = moduleOperations("api-keys");

  const can = (tenant: string, action: "manage" | "own"): string =>
    ctx.can("tenant", tenant, ctx.permission(action, permissions[action]));

  const allowed = allowedScopes(ctx, layout);
  const prefix = sqlString(prefixOf(ctx));
  const touch = Math.max(0, Math.trunc(ctx.number("touchInterval", 60)));

  const reset = limits
    ? `(k.${c("windowStart")} is null or k.${c("windowStart")} + interval '1 minute' <= now())`
    : "";

  const nextHits = limits
    ? `case when ${reset} then 1 else k.${c("windowHits")} + 1 end`
    : "";

  const due = (alias: string): string =>
    touches
      ? `(${alias}.${c("lastUsedAt")} is null or ${alias}.${c("lastUsedAt")} + interval '${touch} seconds' <= now())`
      : "false";

  const wildcard =
    allowed === undefined && accessModel(ctx) === "provider"
      ? `
  if '*' = any (coalesce(scopes, '{}')) then
    ${fail("API_KEY_SCOPE_WILDCARD", "The authorization provider checks scopes as exact permission keys, so a key cannot carry *", "22023")}
  end if;`
      : "";

  const scopeCheck = allowed
    ? `
  if exists (select 1 from unnest(coalesce(scopes, '{}')) s where s <> all (${sqlString(`{${allowed.join(",")}}`)}::text[])) then
    ${fail("API_KEY_SCOPE_UNKNOWN", "A scope is not one of blocks.api-keys.options.scopes", "22023")}
  end if;`
    : "";

  const interactive = interactiveOnlyKeys(ctx, layout);

  const interactiveCheck = interactiveScopeCheck(interactive);
  const mapsScopes = ctx.of("permissions").mode !== "custom";

  // The caller's own keys: an API key, OAuth client or agent reaches them only
  // when its scopes carry the own-keys permission, as create_api_key requires.
  const ownKeys = (user: string): string =>
    `(${user} = auth.uid() and ${
      mapsScopes
        ? `better_supabase.cap_allows(${ctx.permission("own", permissions.own)})`
        : "(auth.jwt() -> 'api_key' is null and coalesce(auth.jwt() ->> 'client_id', '') = '' and auth.jwt() -> 'act' is null)"
    })`;

  const withinToken = (scopes: string): string =>
    tokenScopeCheck(scopes, mapsScopes);

  const catalog = scopeCatalog(ctx, layout, interactive);

  // member_can compares the provider's ids as text. Casting them to the
  // tenant type could turn a noncanonical id into a grant.
  const direct =
    ctx.scope.kind === "tenant" &&
    mapsScopes &&
    accessModel(ctx) === "provider" &&
    layout.accessProvider
      ? {
          ids: providerSql(layout.accessProvider, "idsWith", {
            permission: "s",
          }),
          filter: providerTenantFilter(
            ctx.of("permissions"),
            "s",
            "t.id",
          ).trim(),
        }
      : undefined;

  const held = (
    scopes: string,
    tenant: string,
    grants?: HeldScopeCheck["direct"],
  ): string =>
    heldScopeCheck({
      scopes,
      tenant,
      catalog,
      direct: grants,
      // can_reach also counts a permission the creator holds only on some rows
      // (through a share or a row condition), when the provider says so.
      can: (id, key) =>
        ctx.scope.kind === "tenant"
          ? `coalesce(better_supabase.can_reach('tenant', ${id}, ${key}), false)`
          : ctx.can("tenant", id, key),
      memberTenants: `${ctx.of("memberships").fn("member_organization_ids")}()`,
    });

  const state = (alias: string): string => `case
      when ${alias}.${c("revokedAt")} is not null and ${alias}.${c("revokedAt")} <= now() then 'revoked'
      when ${alias}.${c("expiresAt")} is not null and ${alias}.${c("expiresAt")} <= now() then 'expired'
      when ${alias}.${c("revokedAt")} is not null then 'grace'
      else 'active'
    end`;

  const successor = (alias: string): string =>
    rotates
      ? `(select s.${c("id")} from ${t} s where s.${c("rotatedFrom")} = ${alias}.${c("id")} order by s.${c("createdAt")} desc limit 1)`
      : "null::uuid";

  const extras = ctx.extraColumns("keys", KEY_KEYS);
  const kinds = kindsOf(ctx);
  // Version 3 had no kind argument; drop its signatures so calls stay unambiguous.
  const previousArgs = `text, text, text, ${id}, boolean, text[], timestamptz, integer, text`;
  const createArgs = `${previousArgs}, text`;

  const index = (logical: string, name: string): string =>
    has(logical)
      ? `create index if not exists ${ctx.naming.rename(name)} on ${t} (${c(logical)});\n`
      : "";

  const kindCheck =
    kinds.length === 0
      ? `alter table ${t} drop constraint if exists ${ctx.naming.rename("api_keys_kind_check")};`
      : ensureCheck(
          t,
          "api_keys_kind_check",
          `${c("kind")} is null or ${c("kind")} = any (${sqlString(`{${kinds.join(",")}}`)}::text[])`,
        );

  const json = (
    alias: string,
    withSuccessor = true,
  ): string => `jsonb_build_object(
    'id', ${alias}.${c("id")},
    'organization_id', ${alias}.${c("tenant")},
    'user_id', ${alias}.${c("user")},
    'name', ${alias}.${c("name")},
    'prefix', ${alias}.${c("prefix")},
    'public_id', ${alias}.${c("publicId")},
    'scopes', to_jsonb(${alias}.${c("scopes")}),
    'kind', ${of(alias, "kind")},
    'rate_limit', ${of(alias, "rateLimit")},
    'expires_at', ${alias}.${c("expiresAt")},
    'last_used_at', ${of(alias, "lastUsedAt")},
    'revoked_at', ${alias}.${c("revokedAt")},
    'rotated_from', ${of(alias, "rotatedFrom")},
    'created_by', ${of(alias, "createdBy")},
    'created_at', ${alias}.${c("createdAt")},
    'state', ${state(alias)}${withSuccessor ? `,\n    'successor_id', ${successor(alias)}` : ""}${extraFieldsJson(alias, extras)}
  )`;

  const keyPage = {
    name: "page_api_keys",
    from: t,
    alias: "x",
    where: [
      `(case when page_api_keys.tenant is null then ${ownKeys(`x.${c("user")}`)} else x.${c("tenant")} = page_api_keys.tenant and (${SERVICE_CALLER} or ${can("page_api_keys.tenant", "manage")} or ${ownKeys(`x.${c("user")}`)}) end)`,
      filterAny("userId", `x.${c("user")}::text`),
      filterAny("revoked", `(x.${c("revokedAt")} is not null)::text`),
      `(v_search is null or x.${c("name")} ilike v_search or x.${c("prefix")} ilike v_search)`,
    ],
    keys: [
      { expr: `x.${c("createdAt")}`, dir: "desc", type: "timestamptz" },
      { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
    ],
    sorts: {
      createdAt: [
        { expr: `x.${c("createdAt")}`, dir: "desc", type: "timestamptz" },
        { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
      ],
      name: [
        { expr: `x.${c("name")}`, dir: "asc", type: "text" },
        { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
      ],
      expiresAt: [
        { expr: `x.${c("expiresAt")}`, dir: "asc", type: "timestamptz" },
        { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
      ],
      lastUsedAt: [
        {
          expr: of("x", "lastUsedAt", "null::timestamptz"),
          dir: "desc",
          type: "timestamptz",
        },
        { expr: `x.${c("id")}`, dir: "asc", type: "uuid" },
      ],
    },
    facets: { revoked: `(x.${c("revokedAt")} is not null)::text` },
    rowJson: json("x"),
    defaultLimit: 50,
    maxLimit: 200,
    invalid: (message: string) => fail("API_KEY_INVALID", message, "22023"),
  } as const;

  const touchOnly = touches
    ? `update ${t} k set ${c("lastUsedAt")} = now() where k.${c("id")} = found.${c("id")};`
    : "";

  const counting = limits
    ? `  if found.${c("rateLimit")} is not null then
    -- One update counts the hit and, for an allowed request, touches last_used_at.
    update ${t} k set
      ${c("windowStart")} = case when ${reset} then now() else k.${c("windowStart")} end,
      ${c("windowHits")} = ${nextHits}${touches ? `,\n      ${c("lastUsedAt")} = case when ${nextHits} <= k.${c("rateLimit")} and ${due("k")} then now() else k.${c("lastUsedAt")} end` : ""}
    where k.${c("id")} = found.${c("id")}
    returning k.${c("windowStart")}, k.${c("windowHits")} into started, hits;
    if hits > found.${c("rateLimit")} then
      return jsonb_build_object(
        'status', 'rate_limited',
        'retry_after', greatest(1, ceil(extract(epoch from started + interval '1 minute' - now()))::integer),
        'limit', found.${c("rateLimit")}
      );
    end if;${touches ? `\n  elsif ${due("found")} then\n    ${touchOnly}` : ""}
  end if;`
    : touches
      ? `  if ${due("found")} then
    ${touchOnly}
  end if;`
      : "";

  // Who may change a key: a manager of its tenant, or the user it acts as.
  const mayChange = (alias: string): string =>
    `((${alias}.${c("tenant")} is not null and ${can(`${alias}.${c("tenant")}`, "manage")}) or coalesce(${ownKeys(`${alias}.${c("user")}`)}, false) or ${SERVICE_CALLER})`;

  const keyEvent = (type: string, row: string, extra = ""): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('keyId', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}::text, 'userId', ${row}.${c("user")}, 'name', ${row}.${c("name")}, 'publicId', ${row}.${c("publicId")}${extra})`,
      subject: `'api-keys/' || ${row}.${c("id")}::text`,
      tenant: `${row}.${c("tenant")}`,
      audit: {
        category: "security",
        targetType: "api_key",
        recordId: `${row}.${c("id")}::text`,
        targetLabel: `${row}.${c("name")}`,
      },
    });

  return `${schemaPreamble(ctx)}
-- API keys: \`<prefix>_<public id>_<secret>\`. Only the SHA-256 of the secret
-- is stored. A key acts as its user (user_id), as its tenant (organization_id
-- without user_id), or as a user inside one tenant (both).
create table if not exists ${t} (
  ${c("id")} uuid primary key default gen_random_uuid(),
  ${c("tenant")} ${id},
  ${c("user")} uuid references auth.users (id) on delete cascade,
  ${c("name")} text not null check (length(trim(${c("name")})) > 0),
  ${c("prefix")} text not null check (${c("prefix")} ~ '^[a-z][a-z0-9]*$'),
  ${c("publicId")} text not null unique check (${c("publicId")} ~ '^[0-9a-f]{16}$'),
  ${c("secretHash")} text not null check (${c("secretHash")} ~ '^[0-9a-f]{64}$'),
  ${c("scopes")} text[] not null default '{}',
${line("rateLimit", (col) => `integer check (${col} > 0)`)}${line("windowStart", () => "timestamptz")}${line("windowHits", () => "integer not null default 0")}  ${c("expiresAt")} timestamptz,
${line("lastUsedAt", () => "timestamptz")}  ${c("revokedAt")} timestamptz,
${line("rotatedFrom", () => `uuid references ${t} (${c("id")}) on delete set null`)}${line("createdBy", () => "uuid references auth.users (id) on delete set null default auth.uid()")}  ${c("createdAt")} timestamptz not null default now(),
  check (${c("tenant")} is not null or ${c("user")} is not null)
);
${
  owns
    ? `-- verify_api_key updates the counters on every request; free space on each
-- page keeps those updates HOT (no index writes).
alter table ${t} set (fillfactor = 80);
`
    : `create unique index if not exists ${sqlIdent(`bsb_${ctx.tableName("keys").name}_public_id_key`)} on ${t} (${c("publicId")});
`
}create index if not exists ${ctx.naming.rename("api_keys_tenant_idx")} on ${t} (${c("tenant")});
create index if not exists ${ctx.naming.rename("api_keys_user_idx")} on ${t} (${c("user")});
${index("rotatedFrom", "api_keys_rotated_from_idx")}${index("createdBy", "api_keys_created_by_idx")}${
    owns && kind
      ? `-- What a key is for (blocks.api-keys.options.kinds), such as client or export.
alter table ${t} add column if not exists ${c("kind")} text;
${kindCheck}`
      : ""
  }
${lockTable(t)}

-- Creates a key. TypeScript generates the public id and the secret and sends
-- only the secret's SHA-256. A tenant key needs api_keys.manage; a personal
-- key in a tenant needs api_keys.own there.
drop function if exists ${fn("create_api_key")}(${previousArgs});
drop function if exists ${fn("create_api_key")}(${previousArgs}, jsonb);
${extraFieldsArg(extras).drop(fn("create_api_key"), createArgs)}
create or replace function ${fn("create_api_key")}(
  name text,
  public_id text,
  secret_hash text,
  tenant ${id} default null,
  personal boolean default false,
  scopes text[] default '{}',
  expires_at timestamptz default null,
  rate_limit integer default null,
  prefix text default ${prefix},
  kind text default null${extraFieldsArg(extras).param}
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid := case when personal then auth.uid() end;
  created ${t};
begin
  if personal and owner is null then
    ${fail("API_KEY_SIGN_IN", "Sign in to create a personal API key")}
  end if;
  if not personal and tenant is null then
    ${fail("API_KEY_TENANT_REQUIRED", "A tenant API key needs a tenant", "22023")}
  end if;
  if not (${SERVICE_CALLER}) then
    if not personal and not ${can("tenant", "manage")} then
      ${fail("API_KEY_FORBIDDEN", "Not allowed to manage API keys in this tenant")}
    end if;
    if personal and tenant is not null and not ${can("tenant", "own")} then
      ${fail("API_KEY_FORBIDDEN", "Not allowed to create API keys in this tenant")}
    end if;
    if personal and tenant is null and exists (
      select 1 from ${ctx.of("memberships").fn("member_organization_ids")}() as m(id)
      where m.id not in (select ${ctx.scope.ids(ctx.permission("own", permissions.own))})
    ) then
      ${fail("API_KEY_FORBIDDEN", "Not allowed to create API keys for every tenant")}
    end if;
  end if;${scopeCheck}${interactiveCheck}${withinToken("scopes")}${wildcard}${held("scopes", "tenant", direct)}
  if expires_at is not null and expires_at <= now() then
    ${fail("API_KEY_EXPIRED", "expires_at is in the past", "22023")}
  end if;
  insert into ${t} (${c("tenant")}, ${c("user")}, ${c("name")}, ${c("prefix")}, ${c("publicId")}, ${c("secretHash")}, ${c("scopes")}${kind ? `, ${c("kind")}` : ""}${has("rateLimit") ? `, ${c("rateLimit")}` : ""}, ${c("expiresAt")})
  values (tenant, owner, create_api_key.name, create_api_key.prefix, create_api_key.public_id, create_api_key.secret_hash, coalesce(create_api_key.scopes, '{}')${kind ? `, ${ctx.cast("keys", "kind", "create_api_key.kind")}` : ""}${has("rateLimit") ? ", create_api_key.rate_limit" : ""}, create_api_key.expires_at)
  returning * into created;${writeExtraColumns(t, extras, "create_api_key.fields", `x.${c("id")} = created.${c("id")}`, "created")}
  ${keyEvent("api_key.created", "created")}
  return ${json("created")};
end;
$$;

-- A tenant's keys for its managers, or the caller's own keys.
create or replace function ${fn("list_api_keys")}(tenant ${id} default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  -- One plain filter per branch, so each reads through the tenant or user index.
  if list_api_keys.tenant is null then
    return (select coalesce(jsonb_agg(${json("k")} order by k.${c("createdAt")} desc), '[]'::jsonb)
      from ${t} k where ${ownKeys(`k.${c("user")}`)});
  end if;
  if ${SERVICE_CALLER} or ${can("list_api_keys.tenant", "manage")} then
    return (select coalesce(jsonb_agg(${json("k")} order by k.${c("createdAt")} desc), '[]'::jsonb)
      from ${t} k where k.${c("tenant")} = list_api_keys.tenant);
  end if;
  return (select coalesce(jsonb_agg(${json("k")} order by k.${c("createdAt")} desc), '[]'::jsonb)
    from ${t} k where k.${c("tenant")} = list_api_keys.tenant and ${ownKeys(`k.${c("user")}`)});
end;
$$;

-- A tenant's API keys for its managers (the caller's own otherwise) or, without a tenant, the caller's personal keys, as a keyset page, newest first (ADR 1077). filters is { userId, revoked (each a value or a list), search, sort (createdAt, name, expiresAt, lastUsedAt), direction, facet, count, limit, after, paged, total, totalCap }.
create or replace function ${fn("page_api_keys")}(tenant ${id} default null, filters jsonb default '{}')
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
#variable_conflict use_variable
declare
  v_filters jsonb := coalesce(page_api_keys.filters, '{}'::jsonb);
  v_search text := ${searchPattern()};
  ${listDeclare(keyPage)}
begin
  
  ${listBody(keyPage)}
end;
$$;

create or replace function ${fn("revoke_api_key")}(key uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  found ${t};
begin
  select * into found from ${t} k where k.${c("id")} = revoke_api_key.key;
  if found.${c("id")} is null or not ${mayChange("found")} then
    ${fail("API_KEY_NOT_FOUND", "API key not found", "P0002")}
  end if;
  update ${t} k set ${c("revokedAt")} = now()
  where k.${c("id")} = found.${c("id")} and (k.${c("revokedAt")} is null or k.${c("revokedAt")} > now());
  ${keyEvent("api_key.revoked", "found")}
  return true;
end;
$$;

-- Replaces a key with a new secret. The old key keeps working for grace,
-- so deployments can switch over.
create or replace function ${fn("rotate_api_key")}(
  key uuid,
  public_id text,
  secret_hash text,
  grace interval default interval '1 day'
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  old ${t};
  created ${t};
begin
  select * into old from ${t} k where k.${c("id")} = rotate_api_key.key for update;
  if old.${c("id")} is null or not ${mayChange("old")} then
    ${fail("API_KEY_NOT_FOUND", "API key not found", "P0002")}
  end if;
  -- The new secret acts as the key's user, so only that user rotates a personal key.
  if old.${c("user")} is not null and old.${c("user")} is distinct from auth.uid() and not ${SERVICE_CALLER} then
    ${fail("API_KEY_FORBIDDEN", "Only its own user can rotate a personal key; revoke it instead", "42501")}
  end if;${withinToken(`old.${c("scopes")}`)}${held(`old.${c("scopes")}`, `old.${c("tenant")}`)}
  if old.${c("revokedAt")} is not null and old.${c("revokedAt")} <= now() then
    ${fail("API_KEY_REVOKED", "A revoked API key cannot be rotated", "22023")}
  end if;
  if old.${c("expiresAt")} is not null and old.${c("expiresAt")} <= now() then
    ${fail("API_KEY_EXPIRED", "An expired API key cannot be rotated", "22023")}
  end if;
  if grace is null or grace < interval '0' then
    ${fail("API_KEY_GRACE", "grace must be zero or more", "22023")}
  end if;
  insert into ${t} (${c("tenant")}, ${c("user")}, ${c("name")}, ${c("prefix")}, ${c("publicId")}, ${c("secretHash")}, ${c("scopes")}${kind ? `, ${c("kind")}` : ""}${has("rateLimit") ? `, ${c("rateLimit")}` : ""}, ${c("expiresAt")}${rotates ? `, ${c("rotatedFrom")}` : ""}${extras.map((extra) => `, ${extra.ident}`).join("")})
  values (old.${c("tenant")}, old.${c("user")}, old.${c("name")}, old.${c("prefix")}, rotate_api_key.public_id, rotate_api_key.secret_hash, old.${c("scopes")}${kind ? `, old.${c("kind")}` : ""}${has("rateLimit") ? `, old.${c("rateLimit")}` : ""}, old.${c("expiresAt")}${rotates ? `, old.${c("id")}` : ""}${extras.map((extra) => `, old.${extra.ident}`).join("")})
  returning * into created;
  update ${t} k set ${c("revokedAt")} = now() + grace where k.${c("id")} = old.${c("id")};
  ${keyEvent("api_key.rotated", "created", `, 'previousKeyId', old.${c("id")}`)}
  return ${json("created")};
end;
$$;

-- Server-side: checks a presented key and counts the request. Returns
-- { status: 'ok', key } or { status: 'invalid' }, or
-- { status: 'rate_limited', retry_after, limit } with the key's requests per minute.
-- It never raises for a bad key, so the counter update commits.
create or replace function ${fn("verify_api_key")}(public_id text, secret_hash text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  found ${t};
  started timestamptz;
  hits integer;
begin
  select * into found from ${t} k where k.${c("publicId")} = verify_api_key.public_id;
  if found.${c("id")} is null
    or found.${c("secretHash")} <> verify_api_key.secret_hash
    or (found.${c("expiresAt")} is not null and found.${c("expiresAt")} <= now())
    or (found.${c("revokedAt")} is not null and found.${c("revokedAt")} <= now())
    or (found.${c("user")} is not null and better_supabase.user_disabled(found.${c("user")}))
    or (found.${c("user")} is not null and exists (
      select 1 from auth.users u
      where u.id = found.${c("user")} and (u.banned_until > now() or u.deleted_at is not null)
    ))
    or (found.${c("tenant")} is not null and better_supabase.tenant_disabled(found.${c("tenant")}))
    or (found.${c("user")} is not null and found.${c("tenant")} is not null
      and ${ctx.of("memberships").fn("organization_member_role")}(found.${c("tenant")}, found.${c("user")}) is null)
  then
    return jsonb_build_object('status', 'invalid');
  end if;
${counting}
  return jsonb_build_object('status', 'ok', 'key', ${json("found", false)});
end;
$$;

-- For policies: whether the request's API key carries scope. Requests
-- without an API key (a signed-in user) are not limited by scopes. Wrap the
-- calls in (select ...) so they run once per statement, not once per row:
--   using (organization_id = (select better_supabase.api_key_tenant()) and (select better_supabase.has_scope('deals:read')))
create or replace function ${fn("has_scope")}(scope text)
returns boolean
language sql
stable
set search_path = ''
as $$
  select case
    when auth.jwt() -> 'api_key' is null then true
    else coalesce(auth.jwt() -> 'api_key' -> 'scopes', '[]'::jsonb) ?| array['*', has_scope.scope]
  end
$$;

-- The tenant of the request's tenant API key, or null.
create or replace function ${fn("api_key_tenant")}()
returns ${id}
language sql
stable
set search_path = ''
as $$
  select nullif(auth.jwt() -> 'api_key' ->> 'organization_id', '')::${id}
$$;

revoke execute on function ${fn("create_api_key")}(${createArgs}${extraFieldsArg(extras).type}) from public, anon;
revoke execute on function ${fn("list_api_keys")}(${id}) from public, anon;
revoke execute on function ${fn("page_api_keys")}(${id}, jsonb) from public, anon;
revoke execute on function ${fn("revoke_api_key")}(uuid) from public, anon;
revoke execute on function ${fn("rotate_api_key")}(uuid, text, text, interval) from public, anon;
revoke execute on function ${fn("verify_api_key")}(text, text) from public, anon, authenticated;
grant execute on function ${fn("create_api_key")}(${createArgs}${extraFieldsArg(extras).type}) to authenticated, service_role;
grant execute on function ${fn("list_api_keys")}(${id}) to authenticated, service_role;
grant execute on function ${fn("page_api_keys")}(${id}, jsonb) to authenticated, service_role;
grant execute on function ${fn("revoke_api_key")}(uuid) to authenticated, service_role;
grant execute on function ${fn("rotate_api_key")}(uuid, text, text, interval) to authenticated, service_role;
grant execute on function ${fn("verify_api_key")}(text, text) to service_role;
grant execute on function ${fn("has_scope")}(text) to anon, authenticated, service_role;
grant execute on function ${fn("api_key_tenant")}() to anon, authenticated, service_role;`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const extra = extraFieldsArg(ctx.extraColumns("keys", KEY_KEYS)).contract;

  return [
    {
      name: "create_api_key",
      args: [
        "text",
        "text",
        "text",
        "{id}",
        "boolean",
        "text[]",
        "timestamptz",
        "integer",
        "text",
        "text",
        ...extra,
      ],
      returns: "jsonb",
    },
    { name: "list_api_keys", args: ["{id}"], returns: "jsonb" },
    { name: "page_api_keys", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "revoke_api_key", args: ["uuid"], returns: "boolean" },
    {
      name: "rotate_api_key",
      args: ["uuid", "text", "text", "interval"],
      returns: "jsonb",
    },
    { name: "verify_api_key", args: ["text", "text"], returns: "jsonb" },
    { name: "has_scope", args: ["text"], returns: "boolean" },
    { name: "api_key_tenant", args: [], returns: "{id}" },
  ];
}

export const API_KEYS: BlockSqlDefinition = {
  name: "api-keys",
  scopes: ["tenant"],
  title: "API keys",
  description:
    "Hashed API keys for tenants and users with scopes, expiry, rotation with a grace period, a per-key rate limit and throttled last-used tracking. verify_api_key() backs apiKeyResolver; has_scope() and api_key_tenant() go in policies.",
  requires: ["memberships", "permissions"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 6,
  names: NAMES,
  contract,
  upgrades: [
    {
      from: 4,
      description:
        "create_api_key and rotate_api_key refuse a scope the caller can't reach in the key's tenant (API_KEY_SCOPE_NOT_HELD), for signed-in users too: better_supabase.can_reach, which counts a permission held only through shares when the provider sets functions.idsReaching; * and prefix.* need every key they stand for. Stored keys are not re-checked: the api-keys docs page has the query that finds keys whose scopes exceed their creator's.",
      sql: () => "",
    },
    {
      from: 5,
      description:
        "verify_api_key returns the key's limit in its rate_limited answer, so a 429 can send RateLimit-Policy. No stored value changes.",
      sql: () => "",
    },
  ],
  build,
};

/**
 * The permission keys a `*` or `prefix.*` scope stands for, as a SQL set of
 * `key` rows: the provider's catalog, or the permissions table of the roles and
 * catalog models. Interactive-only keys are left out, since no key carries
 * them. `undefined` when nothing lists the keys, so a pattern is refused.
 */
function scopeCatalog(
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
  interactive: readonly string[],
): string | undefined {
  const skip =
    interactive.length === 0
      ? ""
      : ` where scope_key <> all (${sqlString(`{${interactive.join(",")}}`)}::text[])`;

  if (layout.permissionCatalog && layout.permissionCatalog.length > 0) {
    return `(select scope_key from unnest(${sqlString(`{${layout.permissionCatalog.join(",")}}`)}::text[]) c(scope_key)${skip})`;
  }

  const access = ctx.of("permissions");

  if (accessModel(ctx) === "provider" || !access.hasTable("permissions")) {
    return undefined;
  }

  // A platform-only key is inserted into the catalog and no tenant role holds
  // it. * must not require it, or a tenant owner who holds every tenant key
  // is refused (API_KEY_SCOPE_NOT_HELD).
  const tenantHeld =
    accessModel(ctx) === "catalog" &&
    access.hasTable("rolePermissions") &&
    access.hasTable("roles")
      ? ` where exists (
          select 1 from ${access.table("rolePermissions")} rp
          join ${access.table("roles")} r
            on r.${access.col("roles", "id")} = rp.${access.col("rolePermissions", "role")}
          where rp.${access.col("rolePermissions", "permission")} = p.${access.col("permissions", "id")}
            and r.${access.col("roles", "scope")} is distinct from 'platform'
        )`
      : "";

  return `(select scope_key from (select p.${access.col("permissions", "key")}::text as scope_key from ${access.table("permissions")} p${tenantHeld}) c${skip})`;
}

interface HeldScopeCheck {
  /** The text[] expression with the key's scopes. */
  readonly scopes: string;
  /** The key's tenant, or null for a personal key that acts in every tenant. */
  readonly tenant: string;
  /** The keys a pattern scope stands for, from `scopeCatalog`. */
  readonly catalog: string | undefined;
  readonly direct: { ids: string; filter: string } | undefined;
  readonly can: (tenant: string, key: string) => string;
  /** The set of tenants the caller belongs to. */
  readonly memberTenants: string;
}

/**
 * The creator holds every scope the key carries: in the key's tenant, or in
 * every tenant they belong to for a personal key without one. `*` and
 * `prefix.*` need every key they stand for, so a pattern is refused rather than
 * narrowed. The service role is not checked.
 */
function heldScopeCheck(check: HeldScopeCheck): string {
  const direct = check.direct
    ? `
        with direct_grants as materialized (
          select g.id::text as id from ${check.direct.ids} as g(id)
          where personal and tenant is null and s is not null
            and better_supabase.interactive_session()
        )`
    : "";

  const scalar = check.can("t.id", "s");

  const exact = check.direct
    ? `(case
            when t.id::text in (select id from direct_grants)
              and ${check.direct.filter.replaceAll("\n", "\n            ")} then true
            else ${scalar}
          end)`
    : scalar;

  const holds =
    check.catalog === undefined
      ? `(s <> '*' and right(s, 2) <> '.*' and ${exact})`
      : `(case
          when s = '*' or right(s, 2) = '.*' then (
            select coalesce(bool_and(${check.can("t.id", "k.scope_key")}), false)
            from ${check.catalog} k where better_supabase.permission_matches(s, k.scope_key)
          )
          else ${exact}
        end)`;

  return `
  if not (${SERVICE_CALLER}) and exists (
    select 1 from unnest(coalesce(${check.scopes}, '{}')) s
    where (${check.tenant} is null and not exists (select 1 from ${check.memberTenants} as m(id)))
      or exists (${direct}
        select 1 from (
          select ${check.tenant} where ${check.tenant} is not null
          union all
          select m.id from ${check.memberTenants} as m(id) where ${check.tenant} is null
        ) t(id)
        where not ${holds}
      )
  ) then
    ${fail("API_KEY_SCOPE_NOT_HELD", "A key may only carry scopes its creator holds in its tenant", "42501")}
  end if;`;
}

/** Refuses an interactive-only permission key as a key scope. */
function interactiveScopeCheck(interactive: readonly string[]): string {
  return interactive.length === 0
    ? ""
    : `
  if exists (select 1 from unnest(coalesce(scopes, '{}')) s where s = any (${sqlString(`{${interactive.join(",")}}`)}::text[])) then
    ${fail("API_KEY_FORBIDDEN", "Only a signed-in user may use this permission, so an API key cannot carry it")}
  end if;`;
}

/**
 * An API key, OAuth client or agent hands on at most its own scopes: a key's
 * scopes (or *), or the keys the token's OAuth scopes map to.
 */
function tokenScopeCheck(scopes: string, mapsScopes: boolean): string {
  return `
  if (auth.jwt() -> 'api_key' is not null
      or coalesce(auth.jwt() ->> 'client_id', '') <> ''
      or auth.jwt() -> 'act' is not null) and exists (
    select 1 from unnest(coalesce(${scopes}, '{}')) s
    where not case
      when auth.jwt() -> 'api_key' is not null then
        coalesce(auth.jwt() -> 'api_key' -> 'scopes', '[]'::jsonb) ?| array['*', s]
      else exists (
        select 1
        from unnest(case jsonb_typeof(auth.jwt() -> 'scope')
            when 'string' then regexp_split_to_array(btrim(auth.jwt() ->> 'scope'), '\\s+')
            when 'array' then array(select jsonb_array_elements_text(auth.jwt() -> 'scope'))
            else '{}'::text[]
          end) t(scope)
        where t.scope <> ''${
          mapsScopes
            ? `
          and (coalesce(auth.jwt() ->> 'client_id', '') = ''
            or better_supabase.client_may_use(auth.jwt() ->> 'client_id', t.scope))`
            : ""
        }
          and (t.scope = s${
            mapsScopes
              ? ` or exists (
            select 1 from unnest(better_supabase.scope_permissions(t.scope)) k(key)
            where better_supabase.permission_matches(k.key, s)
          )`
              : ""
          })
      )
    end
  ) then
    ${fail("API_KEY_FORBIDDEN", "A token may only give a key the scopes it holds itself")}
  end if;`;
}
