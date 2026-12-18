import type {
  BlockSqlContext,
  BlockSqlContractFunction,
  BlockSqlNames,
} from "../context.ts";
import type { BlockContributes } from "../contributions.ts";
import type { BlockSqlDefinition } from "../module-types.ts";

import { sqlIdent } from "../../core/template.ts";
import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import { schemaPreamble, serviceGrant, lockTable } from "../shared.ts";

/** The table formats `options.storage` picks. */
const STORAGE_FORMATS = ["block", "state-pg"] as const;

const NAMES: BlockSqlNames = {
  options: ["storage"],
  tables: {
    subscriptions: {
      name: "chat_state_subscriptions",
      app: { writes: false },
      optional: ["createdAt"],
      columns: {
        prefix: "key_prefix",
        thread: "thread_id",
        createdAt: "created_at",
      },
    },
    locks: {
      name: "chat_state_locks",
      app: { writes: false },
      optional: ["updatedAt"],
      columns: {
        prefix: "key_prefix",
        thread: "thread_id",
        token: "token",
        expiresAt: "expires_at",
        updatedAt: "updated_at",
      },
    },
    cache: {
      name: "chat_state_cache",
      app: { writes: false },
      optional: ["updatedAt"],
      columns: {
        prefix: "key_prefix",
        key: "cache_key",
        value: "value",
        expiresAt: "expires_at",
        updatedAt: "updated_at",
      },
    },
    lists: {
      name: "chat_state_lists",
      app: { writes: false },
      columns: {
        id: "id",
        prefix: "key_prefix",
        key: "list_key",
        value: "value",
        expiresAt: "expires_at",
      },
    },
    queues: {
      name: "chat_state_queues",
      app: { writes: false },
      columns: {
        id: "id",
        prefix: "key_prefix",
        thread: "thread_id",
        value: "value",
        expiresAt: "expires_at",
      },
    },
    installations: {
      name: "chat_installations",
      app: { writes: false },
      // An app that runs one bot per deployment needs no install registry.
      optionalTable: true,
      optional: ["metadata", "installedBy"],
      // The row outlives a tenant purge until the app revokes its credential
      // (installations.uninstallTenant in better-supabase/chat-sdk), so the
      // purger doesn't revoke it.
      lifecycle: {
        tenant: "tenant",
        purge: false,
        credentials: ["credentialRef"],
      },
      columns: {
        id: "id",
        tenant: "tenant_id",
        adapter: "adapter",
        externalId: "external_id",
        credentialRef: "credential_ref",
        metadata: "metadata",
        installedBy: "installed_by",
        installedAt: "installed_at",
        uninstalledAt: "uninstalled_at",
      },
    },
  },
};

/**
 * `true` when `options.storage` is `"state-pg"`: the tables match
 * `@chat-adapter/state-pg` (text values, a `seq` key inside a composite primary
 * key), so either adapter reads the other's rows.
 */
function statePgStorage(ctx: BlockSqlContext): boolean {
  const storage = ctx.text("storage", "block");

  if (!STORAGE_FORMATS.some((format) => format === storage)) {
    throw new TypeError(
      `blocks.chat-sdk-state.options.storage must be ${STORAGE_FORMATS.map((name) => `"${name}"`).join(" or ")}`,
    );
  }

  return storage === "state-pg";
}

function build(ctx: BlockSqlContext): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const pg = statePgStorage(ctx);
  // The value type, and the casts in and out of it: state-pg stores JSON text.
  const valueType = pg ? "text" : "jsonb";
  const store = (value: string): string => (pg ? `(${value})::text` : value);
  const load = (value: string): string => (pg ? `(${value})::jsonb` : value);
  const installs = ctx.hasTable("installations");

  const id = ctx.idType;
  const fn = (name: string): string => ctx.fn(name);
  const sub = ctx.table("subscriptions");
  const lk = ctx.table("locks");
  const ca = ctx.table("cache");
  const li = ctx.table("lists");
  const qu = ctx.table("queues");
  const ins = installs ? ctx.table("installations") : "";
  const cs = (column: string): string => ctx.col("subscriptions", column);
  const cl = (column: string): string => ctx.col("locks", column);
  const cc = (column: string): string => ctx.col("cache", column);
  const cli = (column: string): string => ctx.col("lists", column);
  const cq = (column: string): string => ctx.col("queues", column);
  const ci = (column: string): string => ctx.col("installations", column);

  const line = (table: string, column: string, type: string): string =>
    ctx.has(table, column) ? `\n  ${ctx.col(table, column)} ${type},` : "";

  // Over the app's table the module's primary keys and inline unique
  // constraints are dropped, so each on conflict target gets its own index.
  const key = (
    table: string,
    what: string,
    columns: readonly string[],
  ): string =>
    ctx.owns(table)
      ? ""
      : `\ncreate unique index if not exists ${sqlIdent(`bsb_${ctx.tableName(table).name}_${what}_key`)} on ${ctx.table(table)} (${columns.map((column) => ctx.col(table, column)).join(", ")});`;

  const touched = (table: string, value: string): string =>
    ctx.has(table, "updatedAt")
      ? `, ${ctx.col(table, "updatedAt")} = ${value}`
      : "";

  const metadata = ctx.has("installations", "metadata");
  const installedBy = ctx.has("installations", "installedBy");

  const INSTALLATION_KEYS: Readonly<Record<string, string>> = {
    id: "id",
    tenant: "tenant_id",
    adapter: "adapter",
    externalId: "external_id",
    credentialRef: "credential_ref",
    metadata: "metadata",
    installedBy: "installed_by",
    installedAt: "installed_at",
    uninstalledAt: "uninstalled_at",
  };

  // The API reads the default column names; over the app's table the row
  // also holds the app's own columns.
  const installationJson = (row: string): string =>
    ctx.owns("installations")
      ? `to_jsonb(${row})`
      : `jsonb_build_object(${Object.entries(INSTALLATION_KEYS)
          .map(([logical, name]) => {
            if (ctx.has("installations", logical)) {
              return `'${name}', ${row}.${ci(logical)}`;
            }

            return logical === "metadata"
              ? `'${name}', '{}'::jsonb`
              : `'${name}', null`;
          })
          .join(", ")})`;

  const ttl = (ms: string): string =>
    `case when ${ms} is null or ${ms} <= 0 then null else clock_timestamp() + make_interval(secs => ${ms} / 1000.0) end`;

  // Expiry reads the wall clock, so a long transaction sees TTLs pass.
  const live = (column: string): string =>
    `(${column} is null or ${column} > clock_timestamp())`;

  const lockJson = (row: string): string =>
    `jsonb_build_object('thread_id', ${row}.${cl("thread")}, 'token', ${row}.${cl("token")}, 'expires_at', ${row}.${cl("expiresAt")})`;

  const installTable = installs
    ? `-- A workspace (a Slack team, a GitHub installation, a WhatsApp number) that
-- installed a bot. credential_ref names its token in a CredentialProvider;
-- the token itself never lands here. Uninstalling keeps the row, so a
-- reinstall finds its tenant, and the app revokes the credential.
create table if not exists ${ins} (
  ${ci("id")} uuid primary key default gen_random_uuid(),
  ${ci("tenant")} ${id},
  ${ci("adapter")} text not null check (length(${ci("adapter")}) between 1 and 100),
  ${ci("externalId")} text not null check (length(${ci("externalId")}) between 1 and 500),
  ${ci("credentialRef")} jsonb check (${ci("credentialRef")} is null or (jsonb_typeof(${ci("credentialRef")}) = 'object' and ${ci("credentialRef")} ? 'provider')),${line("installations", "metadata", "jsonb not null default '{}'::jsonb")}${line("installations", "installedBy", "uuid references auth.users (id) on delete set null")}
  ${ci("installedAt")} timestamptz not null default now(),
  ${ci("uninstalledAt")} timestamptz,
  unique (${ci("adapter")}, ${ci("externalId")})
);
create index if not exists chat_installations_tenant_idx on ${ins} (${ci("tenant")});${
        installedBy
          ? `\ncreate index if not exists chat_installations_installed_by_idx on ${ins} (${ci("installedBy")});`
          : ""
      }${key("installations", "external", ["adapter", "externalId"])}
${lockTable(ins)}

`
    : "";

  const installFunctions = installs
    ? `

-- Records an install, or a reinstall of an uninstalled workspace, and
-- returns the row. A reinstall replaces the credential_ref; the caller
-- revokes the old one it gets back as previous_credential_ref.
create or replace function ${fn("chat_install")}(adapter text, external_id text, tenant ${id} default null, credential_ref jsonb default null, installed_by uuid default null, metadata jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_previous jsonb;
  v_row ${ins}%rowtype;
begin
  select ${ci("credentialRef")} into v_previous from ${ins}
  where ${ci("adapter")} = chat_install.adapter and ${ci("externalId")} = chat_install.external_id
  for update;
  insert into ${ins} as i (${ci("tenant")}, ${ci("adapter")}, ${ci("externalId")}, ${ci("credentialRef")}${installedBy ? `, ${ci("installedBy")}` : ""}${metadata ? `, ${ci("metadata")}` : ""})
  values (tenant, adapter, external_id, credential_ref${installedBy ? ", installed_by" : ""}${metadata ? ", coalesce(metadata, '{}'::jsonb)" : ""})
  on conflict (${ci("adapter")}, ${ci("externalId")}) do update
    set ${ci("tenant")} = coalesce(excluded.${ci("tenant")}, i.${ci("tenant")}),
        ${ci("credentialRef")} = excluded.${ci("credentialRef")},${installedBy ? `\n        ${ci("installedBy")} = coalesce(excluded.${ci("installedBy")}, i.${ci("installedBy")}),` : ""}${metadata ? `\n        ${ci("metadata")} = i.${ci("metadata")} || excluded.${ci("metadata")},` : ""}
        ${ci("installedAt")} = clock_timestamp(),
        ${ci("uninstalledAt")} = null
  returning * into v_row;
  return ${installationJson("v_row")} || jsonb_build_object(
    'previous_credential_ref',
    case when v_previous is distinct from v_row.${ci("credentialRef")} then v_previous end
  );
end;
$$;
${serviceGrant(`${fn("chat_install")}(text, text, ${id}, jsonb, uuid, jsonb)`)}

create or replace function ${fn("chat_installation")}(adapter text, external_id text)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select ${installationJson("i")} from ${ins} i
  where i.${ci("adapter")} = chat_installation.adapter and i.${ci("externalId")} = chat_installation.external_id;
$$;
${serviceGrant(`${fn("chat_installation")}(text, text)`)}

create or replace function ${fn("list_chat_installations")}(tenant ${id} default null, adapter text default null, include_uninstalled boolean default false)
returns jsonb
language sql
stable
set search_path = ''
as $$
  select coalesce(jsonb_agg(${installationJson("i")} order by i.${ci("installedAt")} desc), '[]'::jsonb)
  from ${ins} i
  where (list_chat_installations.tenant is null or i.${ci("tenant")} = list_chat_installations.tenant)
    and (list_chat_installations.adapter is null or i.${ci("adapter")} = list_chat_installations.adapter)
    and (coalesce(include_uninstalled, false) or i.${ci("uninstalledAt")} is null);
$$;
${serviceGrant(`${fn("list_chat_installations")}(${id}, text, boolean)`)}

-- Marks the install removed, clears its credential_ref and returns the row
-- with the ref it held, so the caller revokes the credential. Null when
-- there was no live install.
create or replace function ${fn("chat_uninstall")}(adapter text, external_id text)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_ref jsonb;
  v_row ${ins}%rowtype;
begin
  ${loadRecordUnguarded(
    `select i.${ci("credentialRef")} into v_ref from ${ins} i
  where i.${ci("adapter")} = chat_uninstall.adapter and i.${ci("externalId")} = chat_uninstall.external_id
    and i.${ci("uninstalledAt")} is null
  for update;`,
    "return null;",
    "service caller",
  )}
  update ${ins} i set ${ci("uninstalledAt")} = clock_timestamp(), ${ci("credentialRef")} = null
  where i.${ci("adapter")} = chat_uninstall.adapter and i.${ci("externalId")} = chat_uninstall.external_id
  returning * into v_row;
  return ${installationJson("v_row")} || jsonb_build_object('previous_credential_ref', v_ref);
end;
$$;
${serviceGrant(`${fn("chat_uninstall")}(text, text)`)}`
    : "";

  return `${schemaPreamble(ctx)}
-- The Chat SDK StateAdapter in Postgres: thread subscriptions, locks with a
-- token, a key-value cache, capped lists and per-thread message queues, each
-- under a key prefix so several bots share the tables. Only the service role
-- reads and writes; better-supabase/chat-sdk's createSupabaseState() calls
-- these functions. Expired rows read as missing; purge_chat_state() deletes
-- them, e.g. from pg_cron:
--   select cron.schedule('purge-chat-state', '*/15 * * * *', 'select ${fn("purge_chat_state")}()');
create table if not exists ${sub} (
  ${cs("prefix")} text not null,
  ${cs("thread")} text not null,${line("subscriptions", "createdAt", "timestamptz not null default now()")}
  primary key (${cs("prefix")}, ${cs("thread")})
);${key("subscriptions", "thread", ["prefix", "thread"])}
${lockTable(sub)}

create table if not exists ${lk} (
  ${cl("prefix")} text not null,
  ${cl("thread")} text not null,
  ${cl("token")} text not null,
  ${cl("expiresAt")} timestamptz not null,${line("locks", "updatedAt", "timestamptz not null default now()")}
  primary key (${cl("prefix")}, ${cl("thread")})
);
create index if not exists chat_state_locks_expires_idx on ${lk} (${cl("expiresAt")});${key("locks", "thread", ["prefix", "thread"])}
${lockTable(lk)}

create table if not exists ${ca} (
  ${cc("prefix")} text not null,
  ${cc("key")} text not null,
  ${cc("value")} ${valueType} not null,
  ${cc("expiresAt")} timestamptz,${line("cache", "updatedAt", "timestamptz not null default now()")}
  primary key (${cc("prefix")}, ${cc("key")})
);
create index if not exists chat_state_cache_expires_idx on ${ca} (${cc("expiresAt")})${pg ? "" : ` where ${cc("expiresAt")} is not null`};${key("cache", "key", ["prefix", "key"])}
${lockTable(ca)}

create table if not exists ${li} (${
    pg
      ? `
  ${cli("prefix")} text not null,
  ${cli("key")} text not null,
  ${cli("id")} bigserial not null,
  ${cli("value")} text not null,
  ${cli("expiresAt")} timestamptz,
  primary key (${cli("prefix")}, ${cli("key")}, ${cli("id")})`
      : `
  ${cli("id")} bigint generated always as identity primary key,
  ${cli("prefix")} text not null,
  ${cli("key")} text not null,
  ${cli("value")} jsonb not null,
  ${cli("expiresAt")} timestamptz`
  }
);
${pg ? "" : `create index if not exists chat_state_lists_key_idx on ${li} (${cli("prefix")}, ${cli("key")}, ${cli("id")});\n`}create index if not exists chat_state_lists_expires_idx on ${li} (${cli("expiresAt")})${pg ? "" : ` where ${cli("expiresAt")} is not null`};
${lockTable(li)}

create table if not exists ${qu} (${
    pg
      ? `
  ${cq("prefix")} text not null,
  ${cq("thread")} text not null,
  ${cq("id")} bigserial not null,
  ${cq("value")} text not null,
  ${cq("expiresAt")} timestamptz not null,
  primary key (${cq("prefix")}, ${cq("thread")}, ${cq("id")})`
      : `
  ${cq("id")} bigint generated always as identity primary key,
  ${cq("prefix")} text not null,
  ${cq("thread")} text not null,
  ${cq("value")} jsonb not null,
  ${cq("expiresAt")} timestamptz not null`
  }
);
${pg ? "" : `create index if not exists chat_state_queues_thread_idx on ${qu} (${cq("prefix")}, ${cq("thread")}, ${cq("id")});\n`}create index if not exists chat_state_queues_expires_idx on ${qu} (${cq("expiresAt")});
${lockTable(qu)}

${installTable}create or replace function ${fn("chat_state_subscribe")}(prefix text, thread_id text)
returns void
language sql
set search_path = ''
as $$
  insert into ${sub} (${cs("prefix")}, ${cs("thread")}) values (prefix, thread_id)
  on conflict do nothing;
$$;
${serviceGrant(`${fn("chat_state_subscribe")}(text, text)`)}

create or replace function ${fn("chat_state_unsubscribe")}(prefix text, thread_id text)
returns void
language sql
set search_path = ''
as $$
  delete from ${sub} s where s.${cs("prefix")} = chat_state_unsubscribe.prefix and s.${cs("thread")} = chat_state_unsubscribe.thread_id;
$$;
${serviceGrant(`${fn("chat_state_unsubscribe")}(text, text)`)}

create or replace function ${fn("chat_state_is_subscribed")}(prefix text, thread_id text)
returns boolean
language sql
stable
set search_path = ''
as $$
  select exists (select 1 from ${sub} s where s.${cs("prefix")} = chat_state_is_subscribed.prefix and s.${cs("thread")} = chat_state_is_subscribed.thread_id);
$$;
${serviceGrant(`${fn("chat_state_is_subscribed")}(text, text)`)}

-- Takes the thread's lock when it is free or expired: { thread_id, token,
-- expires_at }, or null while another holder's lock is live.
create or replace function ${fn("chat_state_acquire_lock")}(prefix text, thread_id text, token text, ttl_ms bigint)
returns jsonb
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_lock ${lk}%rowtype;
begin
  ${requireTouched(
    `insert into ${lk} as l (${cl("prefix")}, ${cl("thread")}, ${cl("token")}, ${cl("expiresAt")})
  values (prefix, thread_id, token, clock_timestamp() + make_interval(secs => greatest(coalesce(ttl_ms, 0), 1) / 1000.0))
  on conflict (${cl("prefix")}, ${cl("thread")}) do update
    set ${cl("token")} = excluded.${cl("token")}, ${cl("expiresAt")} = excluded.${cl("expiresAt")}${touched("locks", "clock_timestamp()")}
    where l.${cl("expiresAt")} <= clock_timestamp()
  returning * into v_lock;`,
    "return null;",
  )}
  return ${lockJson("v_lock")};
end;
$$;
${serviceGrant(`${fn("chat_state_acquire_lock")}(text, text, text, bigint)`)}

-- Extends a live lock the token still holds; an expired lock stays expired.
create or replace function ${fn("chat_state_extend_lock")}(prefix text, thread_id text, token text, ttl_ms bigint)
returns boolean
language plpgsql
set search_path = ''
as $$
begin
  update ${lk} l
  set ${cl("expiresAt")} = clock_timestamp() + make_interval(secs => greatest(coalesce(ttl_ms, 0), 1) / 1000.0)${touched("locks", "clock_timestamp()")}
  where l.${cl("prefix")} = chat_state_extend_lock.prefix
    and l.${cl("thread")} = chat_state_extend_lock.thread_id
    and l.${cl("token")} = chat_state_extend_lock.token
    and l.${cl("expiresAt")} > clock_timestamp();
  return found;
end;
$$;
${serviceGrant(`${fn("chat_state_extend_lock")}(text, text, text, bigint)`)}

create or replace function ${fn("chat_state_release_lock")}(prefix text, thread_id text, token text)
returns boolean
language plpgsql
set search_path = ''
as $$
begin
  delete from ${lk} l
  where l.${cl("prefix")} = chat_state_release_lock.prefix
    and l.${cl("thread")} = chat_state_release_lock.thread_id
    and l.${cl("token")} = chat_state_release_lock.token;
  return found;
end;
$$;
${serviceGrant(`${fn("chat_state_release_lock")}(text, text, text)`)}

create or replace function ${fn("chat_state_force_release_lock")}(prefix text, thread_id text)
returns boolean
language plpgsql
set search_path = ''
as $$
begin
  delete from ${lk} l
  where l.${cl("prefix")} = chat_state_force_release_lock.prefix
    and l.${cl("thread")} = chat_state_force_release_lock.thread_id;
  return found;
end;
$$;
${serviceGrant(`${fn("chat_state_force_release_lock")}(text, text)`)}

-- { value } for a live key, or null, so a stored JSON null stays apart from
-- a missing key.
create or replace function ${fn("chat_state_get")}(prefix text, key text)
returns jsonb
language sql
set search_path = ''
as $$
  select jsonb_build_object('value', ${load(`c.${cc("value")}`)})
  from ${ca} c
  where c.${cc("prefix")} = chat_state_get.prefix and c.${cc("key")} = chat_state_get.key
    and ${live(`c.${cc("expiresAt")}`)};
$$;
${serviceGrant(`${fn("chat_state_get")}(text, text)`)}

create or replace function ${fn("chat_state_set")}(prefix text, key text, value jsonb, ttl_ms bigint default null)
returns void
language sql
set search_path = ''
as $$
  insert into ${ca} (${cc("prefix")}, ${cc("key")}, ${cc("value")}, ${cc("expiresAt")})
  values (prefix, key, ${store("value")}, ${ttl("ttl_ms")})
  on conflict (${cc("prefix")}, ${cc("key")}) do update
    set ${cc("value")} = excluded.${cc("value")}, ${cc("expiresAt")} = excluded.${cc("expiresAt")}${touched("cache", "clock_timestamp()")};
$$;
${serviceGrant(`${fn("chat_state_set")}(text, text, jsonb, bigint)`)}

-- Writes the key unless a live value holds it; true when it wrote.
create or replace function ${fn("chat_state_set_if_not_exists")}(prefix text, key text, value jsonb, ttl_ms bigint default null)
returns boolean
language plpgsql
set search_path = ''
as $$
#variable_conflict use_column
begin
  insert into ${ca} as c (${cc("prefix")}, ${cc("key")}, ${cc("value")}, ${cc("expiresAt")})
  values (prefix, key, ${store("value")}, ${ttl("ttl_ms")})
  on conflict (${cc("prefix")}, ${cc("key")}) do update
    set ${cc("value")} = excluded.${cc("value")}, ${cc("expiresAt")} = excluded.${cc("expiresAt")}${touched("cache", "clock_timestamp()")}
    where c.${cc("expiresAt")} is not null and c.${cc("expiresAt")} <= clock_timestamp();
  return found;
end;
$$;
${serviceGrant(`${fn("chat_state_set_if_not_exists")}(text, text, jsonb, bigint)`)}

-- Keeps the greater of the live number under the key and the new one (chat's
-- setMax, for cancellation scopes). A write refreshes the TTL; a smaller or
-- equal number leaves the row as it is. An expired or non-numeric value is
-- replaced.
create or replace function ${fn("chat_state_set_max")}(prefix text, key text, value jsonb, ttl_ms bigint default null)
returns void
language sql
set search_path = ''
as $$
  insert into ${ca} as c (${cc("prefix")}, ${cc("key")}, ${cc("value")}, ${cc("expiresAt")})
  values (prefix, key, ${store("value")}, ${ttl("ttl_ms")})
  on conflict (${cc("prefix")}, ${cc("key")}) do update
    set ${cc("value")} = excluded.${cc("value")}, ${cc("expiresAt")} = excluded.${cc("expiresAt")}${touched("cache", "clock_timestamp()")}
    where not ${live(`c.${cc("expiresAt")}`)}
      or jsonb_typeof(${load(`c.${cc("value")}`)} -> 'v') is distinct from 'number'
      or (${load(`c.${cc("value")}`)} ->> 'v')::numeric < (${load(`excluded.${cc("value")}`)} ->> 'v')::numeric;
$$;
${serviceGrant(`${fn("chat_state_set_max")}(text, text, jsonb, bigint)`)}

-- Deletes the key's value and its list.
create or replace function ${fn("chat_state_delete")}(prefix text, key text)
returns void
language plpgsql
set search_path = ''
as $$
begin
  delete from ${ca} c where c.${cc("prefix")} = chat_state_delete.prefix and c.${cc("key")} = chat_state_delete.key;
  delete from ${li} l where l.${cli("prefix")} = chat_state_delete.prefix and l.${cli("key")} = chat_state_delete.key;
end;
$$;
${serviceGrant(`${fn("chat_state_delete")}(text, text)`)}

-- Appends to the list, keeps the newest max_length entries and moves the
-- whole list's expiry to ttl_ms from now; without ttl_ms the list keeps its
-- expiry. Appends to one list take an advisory lock, so concurrent trims
-- leave exactly max_length entries.
create or replace function ${fn("chat_state_append_to_list")}(prefix text, key text, value jsonb, max_length integer default null, ttl_ms bigint default null)
returns void
language plpgsql
set search_path = ''
as $$
declare
  v_expires timestamptz;
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('chat_state_list:' || prefix || ':' || key));
  v_expires := coalesce(
    ${ttl("ttl_ms")},
    (select max(k.${cli("expiresAt")}) from ${li} k
     where k.${cli("prefix")} = chat_state_append_to_list.prefix and k.${cli("key")} = chat_state_append_to_list.key)
  );
  insert into ${li} (${cli("prefix")}, ${cli("key")}, ${cli("value")}, ${cli("expiresAt")})
  values (prefix, key, ${store("value")}, v_expires);
  if max_length is not null and max_length > 0 then
    delete from ${li} l
    where l.${cli("prefix")} = chat_state_append_to_list.prefix and l.${cli("key")} = chat_state_append_to_list.key
      and l.${cli("id")} < (
        select k.${cli("id")} from ${li} k
        where k.${cli("prefix")} = chat_state_append_to_list.prefix and k.${cli("key")} = chat_state_append_to_list.key
        order by k.${cli("id")} desc
        offset max_length - 1 limit 1
      );
  end if;
  if ttl_ms is not null and ttl_ms > 0 then
    update ${li} l set ${cli("expiresAt")} = v_expires
    where l.${cli("prefix")} = chat_state_append_to_list.prefix and l.${cli("key")} = chat_state_append_to_list.key
      and l.${cli("expiresAt")} is distinct from v_expires;
  end if;
end;
$$;
${serviceGrant(`${fn("chat_state_append_to_list")}(text, text, jsonb, integer, bigint)`)}

create or replace function ${fn("chat_state_get_list")}(prefix text, key text)
returns jsonb
language sql
set search_path = ''
as $$
  select coalesce(jsonb_agg(${load(`l.${cli("value")}`)} order by l.${cli("id")}), '[]'::jsonb)
  from ${li} l
  where l.${cli("prefix")} = chat_state_get_list.prefix and l.${cli("key")} = chat_state_get_list.key
    and ${live(`l.${cli("expiresAt")}`)};
$$;
${serviceGrant(`${fn("chat_state_get_list")}(text, text)`)}

-- Queues an entry for a busy thread, keeps the newest max_size live entries
-- and returns the depth after the insert.
create or replace function ${fn("chat_state_enqueue")}(prefix text, thread_id text, entry jsonb, expires_at timestamptz, max_size integer default null)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  v_depth integer;
begin
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('chat_state_queue:' || prefix || ':' || thread_id));
  delete from ${qu} q
  where q.${cq("prefix")} = chat_state_enqueue.prefix and q.${cq("thread")} = chat_state_enqueue.thread_id
    and q.${cq("expiresAt")} <= clock_timestamp();
  insert into ${qu} (${cq("prefix")}, ${cq("thread")}, ${cq("value")}, ${cq("expiresAt")})
  values (prefix, thread_id, ${store("entry")}, expires_at);
  if max_size is not null and max_size > 0 then
    delete from ${qu} q
    where q.${cq("prefix")} = chat_state_enqueue.prefix and q.${cq("thread")} = chat_state_enqueue.thread_id
      and q.${cq("id")} < (
        select k.${cq("id")} from ${qu} k
        where k.${cq("prefix")} = chat_state_enqueue.prefix and k.${cq("thread")} = chat_state_enqueue.thread_id
        order by k.${cq("id")} desc
        offset max_size - 1 limit 1
      );
  end if;
  select count(*)::integer into v_depth from ${qu} q
  where q.${cq("prefix")} = chat_state_enqueue.prefix and q.${cq("thread")} = chat_state_enqueue.thread_id
    and q.${cq("expiresAt")} > clock_timestamp();
  return v_depth;
end;
$$;
${serviceGrant(`${fn("chat_state_enqueue")}(text, text, jsonb, timestamptz, integer)`)}

-- Removes and returns the oldest entry, or null. An expired entry comes back
-- too, so the SDK can report it as dropped. Concurrent workers skip an entry
-- another one is taking.
create or replace function ${fn("chat_state_dequeue")}(prefix text, thread_id text)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  v_value jsonb;
begin
  delete from ${qu} q
  where ${pg ? `q.${cq("prefix")} = chat_state_dequeue.prefix and q.${cq("thread")} = chat_state_dequeue.thread_id\n    and ` : ""}q.${cq("id")} = (
    select k.${cq("id")} from ${qu} k
    where k.${cq("prefix")} = chat_state_dequeue.prefix and k.${cq("thread")} = chat_state_dequeue.thread_id
    order by k.${cq("id")}
    limit 1
    for update skip locked
  )
  returning ${load(`q.${cq("value")}`)} into v_value;
  return v_value;
end;
$$;
${serviceGrant(`${fn("chat_state_dequeue")}(text, text)`)}

create or replace function ${fn("chat_state_queue_depth")}(prefix text, thread_id text)
returns integer
language sql
set search_path = ''
as $$
  select count(*)::integer from ${qu} q
  where q.${cq("prefix")} = chat_state_queue_depth.prefix and q.${cq("thread")} = chat_state_queue_depth.thread_id
    and q.${cq("expiresAt")} > clock_timestamp();
$$;
${serviceGrant(`${fn("chat_state_queue_depth")}(text, text)`)}

-- Deletes expired locks, cache keys, list entries and queued messages, at
-- most batch of each per call; returns how many rows went.
create or replace function ${fn("purge_chat_state")}(batch integer default 5000)
returns integer
language plpgsql
set search_path = ''
as $$
declare
  v_limit integer := greatest(coalesce(batch, 5000), 1);
  v_count integer := 0;
  v_rows integer;
begin
  delete from ${lk} l where ctid in (select ctid from ${lk} where ${cl("expiresAt")} <= clock_timestamp() limit v_limit);
  get diagnostics v_rows = row_count;
  v_count := v_count + v_rows;
  delete from ${ca} c where ctid in (select ctid from ${ca} where ${cc("expiresAt")} <= clock_timestamp() limit v_limit);
  get diagnostics v_rows = row_count;
  v_count := v_count + v_rows;
  ${pg ? `delete from ${li} l where ctid in (select ctid from ${li} where ${cli("expiresAt")} <= clock_timestamp() limit v_limit);` : `delete from ${li} l where l.${cli("id")} in (select ${cli("id")} from ${li} where ${cli("expiresAt")} <= clock_timestamp() limit v_limit);`}
  get diagnostics v_rows = row_count;
  v_count := v_count + v_rows;
  ${pg ? `delete from ${qu} q where ctid in (select ctid from ${qu} where ${cq("expiresAt")} <= clock_timestamp() limit v_limit);` : `delete from ${qu} q where q.${cq("id")} in (select ${cq("id")} from ${qu} where ${cq("expiresAt")} <= clock_timestamp() limit v_limit);`}
  get diagnostics v_rows = row_count;
  return v_count + v_rows;
end;
$$;
${serviceGrant(`${fn("purge_chat_state")}(integer)`)}${installFunctions}`;
}

function contract(ctx: BlockSqlContext): readonly BlockSqlContractFunction[] {
  const pair = ["text", "text"] as const;

  const state: readonly BlockSqlContractFunction[] = [
    { name: "chat_state_subscribe", args: pair, returns: "void" },
    { name: "chat_state_unsubscribe", args: pair, returns: "void" },
    { name: "chat_state_is_subscribed", args: pair, returns: "boolean" },
    {
      name: "chat_state_acquire_lock",
      args: ["text", "text", "text", "bigint"],
      returns: "jsonb",
    },
    {
      name: "chat_state_extend_lock",
      args: ["text", "text", "text", "bigint"],
      returns: "boolean",
    },
    {
      name: "chat_state_release_lock",
      args: ["text", "text", "text"],
      returns: "boolean",
    },
    { name: "chat_state_force_release_lock", args: pair, returns: "boolean" },
    { name: "chat_state_get", args: pair, returns: "jsonb" },
    {
      name: "chat_state_set",
      args: ["text", "text", "jsonb", "bigint"],
      returns: "void",
    },
    {
      name: "chat_state_set_if_not_exists",
      args: ["text", "text", "jsonb", "bigint"],
      returns: "boolean",
    },
    {
      name: "chat_state_set_max",
      args: ["text", "text", "jsonb", "bigint"],
      returns: "void",
    },
    { name: "chat_state_delete", args: pair, returns: "void" },
    {
      name: "chat_state_append_to_list",
      args: ["text", "text", "jsonb", "integer", "bigint"],
      returns: "void",
    },
    { name: "chat_state_get_list", args: pair, returns: "jsonb" },
    {
      name: "chat_state_enqueue",
      args: ["text", "text", "jsonb", "timestamptz", "integer"],
      returns: "integer",
    },
    { name: "chat_state_dequeue", args: pair, returns: "jsonb" },
    { name: "chat_state_queue_depth", args: pair, returns: "integer" },
    { name: "purge_chat_state", args: ["integer"], returns: "integer" },
  ];

  if (!ctx.hasTable("installations")) {
    return state;
  }

  return [
    ...state,
    {
      name: "chat_install",
      args: ["text", "text", "{id}", "jsonb", "uuid", "jsonb"],
      returns: "jsonb",
    },
    { name: "chat_installation", args: pair, returns: "jsonb" },
    {
      name: "list_chat_installations",
      args: ["{id}", "text", "boolean"],
      returns: "jsonb",
    },
    { name: "chat_uninstall", args: pair, returns: "jsonb" },
  ];
}

const CONTRIBUTES: BlockContributes = {
  housekeeping: (own) => [
    {
      job: own.fnName("purge_chat_state"),
      function: own.fn("purge_chat_state"),
      every: "15 minutes",
    },
  ],
};

export const CHAT_SDK_STATE: BlockSqlDefinition = {
  contributes: CONTRIBUTES,
  name: "chat-sdk-state",
  title: "Chat SDK state",
  description:
    "The Chat SDK StateAdapter in Postgres for better-supabase/chat-sdk: thread subscriptions, token locks, a TTL cache with a numeric max, capped lists and per-thread queues under a key prefix, plus the bot installations per workspace with a credential_ref instead of the token. Service role only.",
  requires: ["housekeeping"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 3,
  names: NAMES,
  contract,
  build,
};
