import type { BlockSqlContext } from "../context.ts";

import { STALE_WRITE, STALE_WRITE_SQLSTATE } from "../../core/stale-write.ts";
import {
  loadRecord,
  loadRecordUnguarded,
  requireTouched,
} from "../record-guard.ts";
import {
  fail,
  serviceGrant,
  userGrant,
  withExtraFields,
  writeExtraColumns,
} from "../shared.ts";
import { moduleOperations } from "./permissions-model.ts";

/** The connections module's functions. */
export function connectionsFunctions(ctx: BlockSqlContext): string {
  const connections = ctx.table("connections");
  const syncs = ctx.table("syncs");
  const mappings = ctx.table("mappings");
  const c = (column: string): string => ctx.col("connections", column);
  const s = (column: string): string => ctx.col("syncs", column);
  const m = (column: string): string => ctx.col("mappings", column);
  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;
  const ops = moduleOperations("connections");
  const read = ctx.permission("read", ops.read);
  const manage = ctx.permission("manage", ops.manage);
  // Columns the app's schema files add to the connections table.
  const extras = ctx.extraColumns("connections", ["fields"]);

  /** A connection row as the client reads it. The token never leaves. */
  const connectionJson = (row: string): string =>
    withExtraFields(connectionColumns(row), row, extras);

  const connectionColumns = (row: string): string =>
    `jsonb_build_object('id', ${row}.${c("id")}, 'organizationId', ${row}.${c("tenant")}, 'userId', ${row}.${c("user")}, 'provider', ${row}.${c("provider")}, 'accountId', ${row}.${c("accountId")}, 'label', ${row}.${c("label")}, 'scopes', to_jsonb(${row}.${c("scopes")}), 'status', ${row}.${c("status")}, 'credentialRef', ${row}.${c("credentialRef")}, 'tokenExpiresAt', ${row}.${c("tokenExpiresAt")}, 'lastRefreshedAt', ${row}.${c("lastRefreshedAt")}, 'lastError', ${row}.${c("lastError")}, 'lastErrorAt', ${row}.${c("lastErrorAt")}, 'metadata', ${row}.${c("metadata")}, 'createdAt', ${row}.${c("createdAt")}, 'updatedAt', ${row}.${c("updatedAt")})`;

  const syncJson = (row: string): string =>
    `jsonb_build_object('id', ${row}.${s("id")}, 'organizationId', ${row}.${s("tenant")}, 'connectionId', ${row}.${s("connection")}, 'resource', ${row}.${s("resource")}, 'targetType', ${row}.${s("targetType")}, 'targetId', ${row}.${s("targetId")}, 'cursor', ${row}.${s("cursor")}, 'fullResync', ${row}.${s("fullResync")}, 'status', ${row}.${s("status")}, 'lastRunAt', ${row}.${s("lastRunAt")}, 'lastSuccessAt', ${row}.${s("lastSuccessAt")}, 'lastError', ${row}.${s("lastError")}, 'lastErrorAt', ${row}.${s("lastErrorAt")}, 'failures', ${row}.${s("failures")}, 'nextAttemptAt', ${row}.${s("nextAttemptAt")}, 'disabledAt', ${row}.${s("disabledAt")})`;

  const mappingJson = (row: string): string =>
    `jsonb_build_object('externalId', ${row}.${m("externalId")}, 'subjectType', ${row}.${m("subjectType")}, 'subjectId', ${row}.${m("subjectId")}, 'etag', ${row}.${m("etag")}, 'lastSeenAt', ${row}.${m("lastSeenAt")}, 'removedAt', ${row}.${m("removedAt")})`;

  const connectionEvent = (type: string, row: string): string =>
    ctx.record({
      type,
      payload: `jsonb_build_object('organizationId', ${row}.${c("tenant")}::text, 'connectionId', ${row}.${c("id")}, 'provider', ${row}.${c("provider")}, 'accountId', ${row}.${c("accountId")}, 'userId', ${row}.${c("user")}, 'status', ${row}.${c("status")})`,
      subject: `'connections/' || ${row}.${c("id")}::text`,
      tenant: `${row}.${c("tenant")}`,
      audit: {
        category: "integration",
        targetType: "connection",
        recordId: `${row}.${c("id")}::text`,
        targetLabel: `${row}.${c("provider")} || ':' || ${row}.${c("accountId")}`,
      },
    });

  return `
-- Connects an account, or updates the one with the same tenant, provider,
-- account and user. connection: { userId, label, scopes, status,
-- credentialRef, tokenExpiresAt, metadata, createdBy, fields }; keys left
-- out keep their value, and fields sets the app's extra columns. The server calls it after the OAuth callback stored the token.
create or replace function ${fn("upsert_connection")}(tenant ${id}, provider text, account_id text, connection jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_item jsonb := coalesce(upsert_connection.connection, '{}'::jsonb);
  v_user uuid := nullif(v_item ->> 'userId', '')::uuid;
  v_row ${connections}%rowtype;
  v_created boolean;
  v_seen timestamptz;
begin
  if v_item ? 'status' and v_item ->> 'status' not in ('active', 'reauthorize', 'disabled') then
    ${fail("CONNECTION_INVALID", "status must be active, reauthorize or disabled", "22023")}
  end if;
  if v_item ? 'credentialRef' and jsonb_typeof(v_item -> 'credentialRef') not in ('object', 'null') then
    ${fail("CONNECTION_INVALID", "credentialRef must be an object", "22023")}
  end if;
  select y.${c("updatedAt")} into v_seen from ${connections} y
    where y.${c("tenant")} = upsert_connection.tenant and y.${c("provider")} = upsert_connection.provider
      and y.${c("accountId")} = upsert_connection.account_id and y.${c("user")} is not distinct from v_user
    for update;
  v_created := not found;
  -- expectedVersion is the updatedAt the caller read; a new account has none.
  if v_item ? 'expectedVersion' and not v_created and v_seen is distinct from (v_item ->> 'expectedVersion')::timestamptz then
    ${fail(STALE_WRITE, "the connection changed since it was read", STALE_WRITE_SQLSTATE)}
  end if;
  insert into ${connections} as x (${c("tenant")}, ${c("user")}, ${c("provider")}, ${c("accountId")}, ${c("label")}, ${c("scopes")}, ${c("status")}, ${c("credentialRef")}, ${c("tokenExpiresAt")}, ${c("metadata")}, ${c("createdBy")})
  values (upsert_connection.tenant, v_user, upsert_connection.provider, upsert_connection.account_id,
    nullif(v_item ->> 'label', ''),
    coalesce(array(select jsonb_array_elements_text(v_item -> 'scopes')), '{}'),
    coalesce(v_item ->> 'status', 'active'),
    nullif(v_item -> 'credentialRef', 'null'::jsonb),
    (v_item ->> 'tokenExpiresAt')::timestamptz,
    coalesce(v_item -> 'metadata', '{}'::jsonb),
    nullif(v_item ->> 'createdBy', '')::uuid)
  on conflict (${c("tenant")}, ${c("provider")}, ${c("accountId")}, ${c("user")}) do update set
    ${c("label")} = case when v_item ? 'label' then excluded.${c("label")} else x.${c("label")} end,
    ${c("scopes")} = case when v_item ? 'scopes' then excluded.${c("scopes")} else x.${c("scopes")} end,
    ${c("status")} = case when v_item ? 'status' then excluded.${c("status")} else x.${c("status")} end,
    ${c("credentialRef")} = case when v_item ? 'credentialRef' then excluded.${c("credentialRef")} else x.${c("credentialRef")} end,
    ${c("tokenExpiresAt")} = case when v_item ? 'tokenExpiresAt' then excluded.${c("tokenExpiresAt")} else x.${c("tokenExpiresAt")} end,
    ${c("metadata")} = case when v_item ? 'metadata' then excluded.${c("metadata")} else x.${c("metadata")} end,
    ${c("lastError")} = case when coalesce(excluded.${c("status")}, 'active') = 'active' and v_item ? 'credentialRef' then null else x.${c("lastError")} end,
    ${c("updatedAt")} = now()
  returning x.* into v_row;${writeExtraColumns(connections, extras, "coalesce(v_item -> 'fields', '{}'::jsonb)", `x.${c("id")} = v_row.${c("id")}`, "v_row")}
  if v_created then
    ${connectionEvent("connection.created", "v_row")}
  else
    ${connectionEvent("connection.updated", "v_row")}
  end if;
  return ${connectionJson("v_row")} || jsonb_build_object('created', v_created);
end;
$$;
${serviceGrant(`${fn("upsert_connection")}(${id}, text, text, jsonb)`)}

-- One connection the caller can see, or null.
create or replace function ${fn("get_connection")}(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${connectionJson("x")} from ${connections} x where x.${c("id")} = get_connection.connection_id
$$;
${userGrant(`${fn("get_connection")}(uuid)`)}

-- The tenant's connections the caller can see: all of them with the read
-- permission, else the caller's own.
create or replace function ${fn("list_connections")}(tenant ${id})
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${connectionJson("x")} order by x.${c("provider")}, x.${c("accountId")}, x.${c("id")}), '[]'::jsonb)
  from ${connections} x where x.${c("tenant")} = list_connections.tenant
$$;
${userGrant(`${fn("list_connections")}(${id})`)}

-- Disconnects an account: deletes the row with its sync state and mappings
-- and returns it, so the caller revokes its credential_ref through the
-- CredentialProvider. The manage permission deletes any connection of the
-- tenant, a member their own. Null when the caller sees no such row.
create or replace function ${fn("delete_connection")}(connection_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${connections}%rowtype;
begin
  ${loadRecord(
    `select * into v_row from ${connections} where ${c("id")} = delete_connection.connection_id;`,
    "return null;",
    `if not (${ctx.scope.can(`v_row.${c("tenant")}`, manage)} or coalesce(v_row.${c("user")} = (select auth.uid()), false)) then
    if not (${ctx.scope.can(`v_row.${c("tenant")}`, read)}) then
      return null;
    end if;
    ${fail("CONNECTION_FORBIDDEN", "not allowed to disconnect this account")}
  end if;`,
  )}
  delete from ${connections} where ${c("id")} = v_row.${c("id")};
  ${connectionEvent("connection.deleted", "v_row")}
  return ${connectionJson("v_row")};
end;
$$;
${userGrant(`${fn("delete_connection")}(uuid)`)}

-- Claims the refresh of a connection's token for lease_seconds, so one worker
-- refreshes at a time. Returns the connection with the claim, or null when
-- another worker holds the lease or the connection is not active.
create or replace function ${fn("claim_connection_refresh")}(connection_id uuid, lease_seconds integer default 60)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${connections}%rowtype;
begin
  if claim_connection_refresh.lease_seconds is null or claim_connection_refresh.lease_seconds not between 1 and 3600 then
    ${fail("CONNECTION_INVALID", "lease_seconds must be between 1 and 3600", "22023")}
  end if;
  ${requireTouched(
    `update ${connections} x set
    ${c("refreshClaim")} = gen_random_uuid(),
    ${c("refreshLeaseUntil")} = now() + make_interval(secs => claim_connection_refresh.lease_seconds)
  where x.${c("id")} = claim_connection_refresh.connection_id
    and x.${c("status")} = 'active'
    and (x.${c("refreshLeaseUntil")} is null or x.${c("refreshLeaseUntil")} <= now())
  returning x.* into v_row;`,
    "return null;",
  )}
  return ${connectionJson("v_row")} || jsonb_build_object('claim', v_row.${c("refreshClaim")});
end;
$$;
${serviceGrant(`${fn("claim_connection_refresh")}(uuid, integer)`)}

-- Ends a claimed refresh that worked: the new expiry, and the new
-- credential_ref when the provider rotated it. False when the claim is no
-- longer the connection's (the lease ran out and another worker took it).
create or replace function ${fn("complete_connection_refresh")}(connection_id uuid, claim uuid, expires_at timestamptz, credential_ref jsonb default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update ${connections} x set
    ${c("tokenExpiresAt")} = complete_connection_refresh.expires_at,
    ${c("credentialRef")} = coalesce(complete_connection_refresh.credential_ref, x.${c("credentialRef")}),
    ${c("refreshClaim")} = null,
    ${c("refreshLeaseUntil")} = null,
    ${c("lastRefreshedAt")} = now(),
    ${c("lastError")} = null,
    ${c("lastErrorAt")} = null,
    ${c("updatedAt")} = now()
  where x.${c("id")} = complete_connection_refresh.connection_id and x.${c("refreshClaim")} = complete_connection_refresh.claim;
  return found;
end;
$$;
${serviceGrant(`${fn("complete_connection_refresh")}(uuid, uuid, timestamptz, jsonb)`)}

-- Ends a claimed refresh that failed. reauthorize: the provider refused the
-- grant (OAuth invalid_grant), so the connection waits for a person to
-- connect it again and records connection.updated.
create or replace function ${fn("fail_connection_refresh")}(connection_id uuid, claim uuid, error text, reauthorize boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${connections}%rowtype;
begin
  ${requireTouched(
    `update ${connections} x set
    ${c("refreshClaim")} = null,
    ${c("refreshLeaseUntil")} = null,
    ${c("lastError")} = left(fail_connection_refresh.error, 2000),
    ${c("lastErrorAt")} = now(),
    ${c("status")} = case when fail_connection_refresh.reauthorize then 'reauthorize' else x.${c("status")} end,
    ${c("updatedAt")} = now()
  where x.${c("id")} = fail_connection_refresh.connection_id and x.${c("refreshClaim")} = fail_connection_refresh.claim
  returning x.* into v_row;`,
    "return false;",
  )}
  if fail_connection_refresh.reauthorize then
    ${connectionEvent("connection.updated", "v_row")}
  end if;
  return true;
end;
$$;
${serviceGrant(`${fn("fail_connection_refresh")}(uuid, uuid, text, boolean)`)}

-- Active connections whose token expires within within_seconds and whose
-- refresh no worker holds, soonest first.
create or replace function ${fn("due_connection_refreshes")}(within_seconds integer default 300, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${connectionJson("x")} order by x.${c("tokenExpiresAt")}), '[]'::jsonb)
  from (
    select * from ${connections} y
    where y.${c("status")} = 'active'
      and y.${c("tokenExpiresAt")} <= now() + make_interval(secs => greatest(coalesce(due_connection_refreshes.within_seconds, 300), 0))
      and (y.${c("refreshLeaseUntil")} is null or y.${c("refreshLeaseUntil")} <= now())
    order by y.${c("tokenExpiresAt")}
    limit least(greatest(coalesce(due_connection_refreshes.max_rows, 100), 1), 1000)
  ) x
$$;
${serviceGrant(`${fn("due_connection_refreshes")}(integer, integer)`)}

-- Claims a run of one resource's sync for lease_seconds, creating its state
-- on first use. Returns the state with the claim, or null when another
-- worker holds the lease, the sync is disabled, its backoff has not passed
-- (unless force) or the connection is not active.
create or replace function ${fn("claim_connection_sync")}(connection_id uuid, resource text, target_type text default null, target_id text default null, lease_seconds integer default 300, force boolean default false)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${id};
  v_row ${syncs}%rowtype;
begin
  if claim_connection_sync.lease_seconds is null or claim_connection_sync.lease_seconds not between 1 and 86400 then
    ${fail("CONNECTION_SYNC_INVALID", "lease_seconds must be between 1 and 86400", "22023")}
  end if;
  ${loadRecordUnguarded(
    `select ${c("tenant")} into v_tenant from ${connections}
    where ${c("id")} = claim_connection_sync.connection_id and ${c("status")} = 'active';`,
    "return null;",
    "service caller",
  )}
  insert into ${syncs} (${s("tenant")}, ${s("connection")}, ${s("resource")}, ${s("targetType")}, ${s("targetId")})
  values (v_tenant, claim_connection_sync.connection_id, claim_connection_sync.resource, claim_connection_sync.target_type, claim_connection_sync.target_id)
  on conflict (${s("connection")}, ${s("resource")}) do nothing;
  ${requireTouched(
    `update ${syncs} x set
    ${s("claim")} = gen_random_uuid(),
    ${s("leaseUntil")} = now() + make_interval(secs => claim_connection_sync.lease_seconds),
    ${s("lastRunAt")} = now(),
    ${s("targetType")} = coalesce(claim_connection_sync.target_type, x.${s("targetType")}),
    ${s("targetId")} = coalesce(claim_connection_sync.target_id, x.${s("targetId")}),
    ${s("updatedAt")} = now()
  where x.${s("connection")} = claim_connection_sync.connection_id
    and x.${s("resource")} = claim_connection_sync.resource
    and x.${s("status")} <> 'disabled'
    and (x.${s("leaseUntil")} is null or x.${s("leaseUntil")} <= now())
    and (claim_connection_sync.force or x.${s("nextAttemptAt")} <= now())
  returning x.* into v_row;`,
    "return null;",
  )}
  return ${syncJson("v_row")} || jsonb_build_object('claim', v_row.${s("claim")});
end;
$$;
${serviceGrant(`${fn("claim_connection_sync")}(uuid, text, text, text, integer, boolean)`)}

-- Ends a claimed run that worked: stores the provider's new cursor, clears the
-- full resync flag and the failures, and schedules the next run at next_at
-- (default now). False when the claim is no longer the sync's.
create or replace function ${fn("complete_connection_sync")}(sync_id uuid, claim uuid, cursor text, next_at timestamptz default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update ${syncs} x set
    ${s("cursor")} = complete_connection_sync.cursor,
    ${s("fullResync")} = false,
    ${s("status")} = 'idle',
    ${s("claim")} = null,
    ${s("leaseUntil")} = null,
    ${s("lastSuccessAt")} = now(),
    ${s("lastError")} = null,
    ${s("lastErrorAt")} = null,
    ${s("failures")} = 0,
    ${s("nextAttemptAt")} = coalesce(complete_connection_sync.next_at, now()),
    ${s("updatedAt")} = now()
  where x.${s("id")} = complete_connection_sync.sync_id and x.${s("claim")} = complete_connection_sync.claim;
  return found;
end;
$$;
${serviceGrant(`${fn("complete_connection_sync")}(uuid, uuid, text, timestamptz)`)}

-- Ends a claimed run that failed. The next attempt waits base_seconds times
-- two to the power of the failures so far, at most max_seconds; after
-- max_failures failures in a row the sync is disabled. full_resync: the
-- provider dropped the cursor (Google answers 410 Gone), so the next run lists
-- everything again. Returns { failures, nextAttemptAt, disabled }, or null
-- when the claim is no longer the sync's.
create or replace function ${fn("fail_connection_sync")}(sync_id uuid, claim uuid, error text, full_resync boolean default false, max_failures integer default 8, base_seconds integer default 60, max_seconds integer default 21600)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${syncs}%rowtype;
begin
  if coalesce(fail_connection_sync.max_failures, 0) < 1 or coalesce(fail_connection_sync.base_seconds, -1) < 0 or coalesce(fail_connection_sync.max_seconds, -1) < 0 then
    ${fail("CONNECTION_SYNC_INVALID", "max_failures must be at least 1 and the backoff seconds at least 0", "22023")}
  end if;
  ${requireTouched(
    `update ${syncs} x set
    ${s("failures")} = x.${s("failures")} + 1,
    ${s("status")} = case when x.${s("failures")} + 1 >= fail_connection_sync.max_failures then 'disabled' else 'failing' end,
    ${s("disabledAt")} = case when x.${s("failures")} + 1 >= fail_connection_sync.max_failures then now() else null end,
    ${s("cursor")} = case when fail_connection_sync.full_resync then null else x.${s("cursor")} end,
    ${s("fullResync")} = x.${s("fullResync")} or coalesce(fail_connection_sync.full_resync, false),
    ${s("claim")} = null,
    ${s("leaseUntil")} = null,
    ${s("lastError")} = left(fail_connection_sync.error, 2000),
    ${s("lastErrorAt")} = now(),
    ${s("nextAttemptAt")} = now() + make_interval(secs => least(fail_connection_sync.max_seconds::double precision,
      fail_connection_sync.base_seconds * power(2::double precision, least(x.${s("failures")}, 30)))),
    ${s("updatedAt")} = now()
  where x.${s("id")} = fail_connection_sync.sync_id and x.${s("claim")} = fail_connection_sync.claim
  returning x.* into v_row;`,
    "return null;",
  )}
  return jsonb_build_object('failures', v_row.${s("failures")}, 'nextAttemptAt', v_row.${s("nextAttemptAt")}, 'disabled', v_row.${s("status")} = 'disabled');
end;
$$;
${serviceGrant(`${fn("fail_connection_sync")}(uuid, uuid, text, boolean, integer, integer, integer)`)}

-- Starts a failing or disabled sync again now, with the manage permission.
-- full_resync drops the cursor so the next run lists everything.
create or replace function ${fn("reset_connection_sync")}(sync_id uuid, full_resync boolean default false)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${id};
begin
  select ${s("tenant")} into v_tenant from ${syncs} where ${s("id")} = reset_connection_sync.sync_id;
  if not found or not (${ctx.scope.can("v_tenant", read)} or ${ctx.scope.can("v_tenant", manage)}) then
    return false;
  end if;
  if not (${ctx.scope.can("v_tenant", manage)}) then
    ${fail("CONNECTION_FORBIDDEN", "not allowed to reset this sync")}
  end if;
  update ${syncs} x set
    ${s("status")} = 'idle',
    ${s("failures")} = 0,
    ${s("disabledAt")} = null,
    ${s("nextAttemptAt")} = now(),
    ${s("cursor")} = case when reset_connection_sync.full_resync then null else x.${s("cursor")} end,
    ${s("fullResync")} = x.${s("fullResync")} or coalesce(reset_connection_sync.full_resync, false),
    ${s("updatedAt")} = now()
  where x.${s("id")} = reset_connection_sync.sync_id;
  return found;
end;
$$;
${userGrant(`${fn("reset_connection_sync")}(uuid, boolean)`)}

-- The sync state of a connection's resources the caller can see.
create or replace function ${fn("list_connection_syncs")}(connection_id uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${syncJson("x")} order by x.${s("resource")}), '[]'::jsonb)
  from ${syncs} x where x.${s("connection")} = list_connection_syncs.connection_id
$$;
${userGrant(`${fn("list_connection_syncs")}(uuid)`)}

-- Syncs whose next attempt is due, not disabled, unleased and of an active
-- connection, the longest waiting first, with the connection's provider.
create or replace function ${fn("due_connection_syncs")}(max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${syncJson("x")} || jsonb_build_object('provider', x.provider) order by x.${s("nextAttemptAt")}), '[]'::jsonb)
  from (
    select y.*, k.${c("provider")} as provider from ${syncs} y
    join ${connections} k on k.${c("id")} = y.${s("connection")} and k.${c("status")} = 'active'
    where y.${s("status")} <> 'disabled'
      and y.${s("nextAttemptAt")} <= now()
      and (y.${s("leaseUntil")} is null or y.${s("leaseUntil")} <= now())
    order by y.${s("nextAttemptAt")}
    limit least(greatest(coalesce(due_connection_syncs.max_rows, 100), 1), 1000)
  ) x
$$;
${serviceGrant(`${fn("due_connection_syncs")}(integer)`)}

-- Of items [{ externalId, etag }], the ones a sync has to apply: no mapping
-- yet, no local record, a deleted mapping or another etag. Each comes back
-- with the mapping's subjectType and subjectId when there is one.
create or replace function ${fn("changed_connection_mappings")}(connection_id uuid, resource text, items jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('externalId', i.external_id, 'subjectType', x.${m("subjectType")}, 'subjectId', x.${m("subjectId")}, 'removedAt', x.${m("removedAt")}) order by i.position), '[]'::jsonb)
  from (
    select distinct on (e.item ->> 'externalId') e.item ->> 'externalId' as external_id, e.item ->> 'etag' as etag, e.position
    from jsonb_array_elements(coalesce(changed_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ) i
  left join ${mappings} x
    on x.${m("connection")} = changed_connection_mappings.connection_id
    and x.${m("resource")} = coalesce(changed_connection_mappings.resource, '')
    and x.${m("externalId")} = i.external_id
  where x.${m("id")} is null or x.${m("subjectId")} is null or x.${m("removedAt")} is not null
    or x.${m("etag")} is distinct from i.etag
$$;
${serviceGrant(`${fn("changed_connection_mappings")}(uuid, text, jsonb)`)}

-- Records what a sync applied: items [{ externalId, etag, subjectType,
-- subjectId, deleted }]. Every item counts as seen now; the result lists the
-- mappings that changed (new, another etag or record, deleted or back) with
-- created and deleted flags, so a caller can tell what the batch moved.
create or replace function ${fn("upsert_connection_mappings")}(connection_id uuid, resource text, items jsonb)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_tenant ${id};
  v_changed jsonb;
begin
  ${loadRecordUnguarded(`select ${c("tenant")} into v_tenant from ${connections} where ${c("id")} = upsert_connection_mappings.connection_id;`, fail("CONNECTION_NOT_FOUND", "connection not found", "P0002"), "service caller")}
  with input as materialized (
    select distinct on (e.item ->> 'externalId')
      e.item ->> 'externalId' as external_id,
      e.item ->> 'etag' as etag,
      nullif(e.item ->> 'subjectType', '') as subject_type,
      nullif(e.item ->> 'subjectId', '') as subject_id,
      coalesce((e.item ->> 'deleted')::boolean, false) as deleted
    from jsonb_array_elements(coalesce(upsert_connection_mappings.items, '[]'::jsonb)) with ordinality as e(item, position)
    where nullif(e.item ->> 'externalId', '') is not null
    order by e.item ->> 'externalId', e.position desc
  ),
  previous as materialized (
    select x.${m("externalId")} as external_id, x.${m("etag")} as etag, x.${m("subjectType")} as subject_type,
      x.${m("subjectId")} as subject_id, x.${m("removedAt")} as removed_at
    from ${mappings} x join input i on i.external_id = x.${m("externalId")}
    where x.${m("connection")} = upsert_connection_mappings.connection_id
      and x.${m("resource")} = coalesce(upsert_connection_mappings.resource, '')
  ),
  written as (
    insert into ${mappings} as x (${m("tenant")}, ${m("connection")}, ${m("resource")}, ${m("externalId")}, ${m("subjectType")}, ${m("subjectId")}, ${m("etag")}, ${m("lastSeenAt")}, ${m("removedAt")})
    select v_tenant, upsert_connection_mappings.connection_id, coalesce(upsert_connection_mappings.resource, ''), i.external_id,
      i.subject_type, i.subject_id, i.etag, now(), case when i.deleted then now() end
    from input i
    on conflict (${m("connection")}, ${m("resource")}, ${m("externalId")}) do update set
      ${m("subjectType")} = coalesce(excluded.${m("subjectType")}, x.${m("subjectType")}),
      ${m("subjectId")} = coalesce(excluded.${m("subjectId")}, x.${m("subjectId")}),
      ${m("etag")} = excluded.${m("etag")},
      ${m("lastSeenAt")} = now(),
      ${m("removedAt")} = case when excluded.${m("removedAt")} is null then null else coalesce(x.${m("removedAt")}, excluded.${m("removedAt")}) end,
      ${m("updatedAt")} = now()
    returning x.*
  )
  select coalesce(jsonb_agg(${mappingJson("w")} || jsonb_build_object('created', p.external_id is null, 'deleted', w.${m("removedAt")} is not null) order by w.${m("externalId")}), '[]'::jsonb)
    into v_changed
  from written w
  left join previous p on p.external_id = w.${m("externalId")}
  where p.external_id is null
    or p.etag is distinct from w.${m("etag")}
    or p.subject_id is distinct from w.${m("subjectId")}
    or p.subject_type is distinct from w.${m("subjectType")}
    or (p.removed_at is null) <> (w.${m("removedAt")} is null);
  return v_changed;
end;
$$;
${serviceGrant(`${fn("upsert_connection_mappings")}(uuid, text, jsonb)`)}

-- The mappings of the given external ids, deleted ones included.
create or replace function ${fn("find_connection_mappings")}(connection_id uuid, resource text, external_ids text[])
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${mappingJson("x")} order by x.${m("externalId")}), '[]'::jsonb)
  from ${mappings} x
  where x.${m("connection")} = find_connection_mappings.connection_id
    and x.${m("resource")} = coalesce(find_connection_mappings.resource, '')
    and x.${m("externalId")} = any(find_connection_mappings.external_ids)
$$;
${serviceGrant(`${fn("find_connection_mappings")}(uuid, text, text[])`)}

-- The live mappings a full listing did not see since seen_before: items the
-- provider no longer has, which the caller deletes locally and then records
-- as deleted.
create or replace function ${fn("stale_connection_mappings")}(connection_id uuid, resource text, seen_before timestamptz)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${mappingJson("x")} order by x.${m("externalId")}), '[]'::jsonb)
  from ${mappings} x
  where x.${m("connection")} = stale_connection_mappings.connection_id
    and x.${m("resource")} = coalesce(stale_connection_mappings.resource, '')
    and x.${m("removedAt")} is null
    and x.${m("lastSeenAt")} < stale_connection_mappings.seen_before
$$;
${serviceGrant(`${fn("stale_connection_mappings")}(uuid, text, timestamptz)`)}
`;
}
