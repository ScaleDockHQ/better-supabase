import {
  branchOnFound,
  loadRecord,
  loadRecordUnguarded,
} from "../record-guard.ts";
import { conflict, serviceGrant, userGrant } from "../shared.ts";

/** What `syncWorkFunctions` takes from the module's `build`: names and helpers. */
export interface SyncWorkContext {
  readonly fn: (name: string) => string;
  readonly id: string;
  readonly lease: number;
  readonly retryBase: number;
  readonly retryMax: number;
  readonly read: string;
  readonly manage: string;
  readonly request: string;
  readonly connections: string;
  readonly idMaps: string;
  readonly states: string;
  readonly cursors: string;
  readonly hooks: string;
  readonly c: (column: string) => string;
  readonly m: (column: string) => string;
  readonly s: (column: string) => string;
  readonly u: (column: string) => string;
  readonly w: (column: string) => string;
  readonly check: (tenant: string, key: string, message: string) => string;
  /** The guard after a lookup by id; see `recordGuard`. */
  readonly guard: (
    tenant: string,
    readKey: string,
    key: string,
    notFound: string,
    message: string,
  ) => string;
  readonly serviceOnly: (message: string) => string;
  readonly invalid: (message: string) => string;
  readonly missing: (message: string) => string;
  readonly loadConnection: (name: string, lock?: string) => string;
  readonly connectionJson: (row: string) => string;
  readonly connectionEvent: (type: string, row: string) => string;
  readonly stateJson: (row: string) => string;
  readonly mapJson: (row: string) => string;
  readonly stateEvent: (type: string, row: string, extra: string) => string;
  readonly nudge: (connection: string, delay?: string) => string;
}

const textList = (values: readonly string[]): string =>
  values.map((value) => `'${value}'`).join(", ");

const FAILURE_KINDS = [
  "transient",
  "rate_limited",
  "unauthorized",
  "conflict",
  "permanent",
] as const;

const SLUG = "^[a-z][a-z0-9_-]{0,62}$";

/** The functions that queue, claim, complete and fail records, and pulls. */
export function syncWorkFunctions(h: SyncWorkContext): string {
  const {
    fn,
    id,
    lease,
    retryBase,
    retryMax,
    read,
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
  } = h;

  return `
-- Queues a record for sync. The same content (payload_hash) that already
-- synced is a no-op, so asking twice pushes once. New content resets a failed,
-- skipped or conflicting record to pending; a record being pushed right now
-- stays claimed and goes again after it completes.
create or replace function ${fn("request_sync")}(tenant ${id}, connection_id uuid, entity text, local_id text, payload_hash text, direction text default 'push')
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn ${connections};
  v_row ${states};
  v_queued boolean := true;
begin
  ${check("request_sync.tenant", request, "requesting a sync needs the sync.request permission")}
  if request_sync.entity is null or request_sync.entity !~ '${SLUG}' then
    ${invalid("an entity is a lowercase name")}
  end if;
  if request_sync.local_id is null or length(request_sync.local_id) not between 1 and 200 then
    ${invalid("a local id has 1 to 200 characters")}
  end if;
  if request_sync.payload_hash is null or length(request_sync.payload_hash) not between 1 and 200 then
    ${invalid("a payload hash has 1 to 200 characters")}
  end if;
  if request_sync.direction is null or request_sync.direction not in ('push', 'pull') then
    ${invalid("direction is push or pull")}
  end if;
  ${loadRecordUnguarded(`select * into v_conn from ${connections} where ${c("id")} = request_sync.connection_id and ${c("tenant")} = request_sync.tenant;`, missing("no such sync connection"), "organization argument")}
  if v_conn.${c("status")} = 'disabled' then
    ${conflict("SYNC_CONNECTION_DISABLED", "the connection is disabled")}
  end if;
  ${branchOnFound(
    `select * into v_row from ${states}
    where ${s("connection")} = v_conn.${c("id")} and ${s("entity")} = request_sync.entity and ${s("localId")} = request_sync.local_id and ${s("direction")} = request_sync.direction for update;`,
    `insert into ${states} (${s("tenant")}, ${s("connection")}, ${s("entity")}, ${s("localId")}, ${s("direction")}, ${s("payloadHash")})
    values (request_sync.tenant, v_conn.${c("id")}, request_sync.entity, request_sync.local_id, request_sync.direction, request_sync.payload_hash)
    returning * into v_row;`,
    `  elsif v_row.${s("status")} = 'synced' and v_row.${s("payloadHash")} = request_sync.payload_hash then
    v_queued := false;
  elsif v_row.${s("status")} = 'syncing' and v_row.${s("leaseUntil")} > now() then
    update ${states} set ${s("payloadHash")} = request_sync.payload_hash, ${s("updatedAt")} = now()
    where ${s("id")} = v_row.${s("id")} returning * into v_row;
  else
    update ${states} set ${s("payloadHash")} = request_sync.payload_hash, ${s("status")} = 'pending', ${s("attempts")} = 0,
      ${s("nextAttemptAt")} = now(), ${s("claim")} = null, ${s("leaseUntil")} = null, ${s("lastError")} = null, ${s("lastErrorCode")} = null, ${s("updatedAt")} = now()
    where ${s("id")} = v_row.${s("id")} returning * into v_row;
  end if;`,
  )}
  if v_queued then
    ${nudge(`v_conn.${c("id")}`)}
  end if;
  return ${stateJson("v_row")} || jsonb_build_object('queued', v_queued);
end;
$$;
${userGrant(`${fn("request_sync")}(${id}, uuid, text, text, text, text)`)}

-- Service role: takes up to batch due records of an active connection that is
-- not held back by a rate limit, with a lease. A record whose lease ran out is
-- taken again, and fails once it has used every attempt. Each row carries the
-- remote id when the record was synced before, and an idempotency key that
-- stays the same for the same content, so a retried push cannot create twice.
create or replace function ${fn("claim_sync_states")}(connection_id uuid, batch integer default 10, lease integer default ${String(lease)})
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn ${connections};
  v_out jsonb;
begin
  ${serviceOnly("only the service role claims sync work")}
  ${loadConnection("claim_sync_states.connection_id", "for share")}
  if v_conn.${c("status")} <> 'active' or (v_conn.${c("blockedUntil")} is not null and v_conn.${c("blockedUntil")} > now()) then
    return '[]'::jsonb;
  end if;
  update ${states} set ${s("status")} = 'failed', ${s("claim")} = null, ${s("leaseUntil")} = null,
    ${s("lastError")} = 'the lease ran out on the last attempt', ${s("lastErrorCode")} = 'lease_expired', ${s("updatedAt")} = now()
  where ${s("connection")} = v_conn.${c("id")} and ${s("status")} = 'syncing' and ${s("leaseUntil")} < now() and ${s("attempts")} >= ${s("maxAttempts")};
  with picked as (
    select x.${s("id")} as id from ${states} x
    where x.${s("connection")} = v_conn.${c("id")}
      and ((x.${s("status")} = 'pending' and x.${s("nextAttemptAt")} <= now()) or (x.${s("status")} = 'syncing' and x.${s("leaseUntil")} < now()))
    order by x.${s("nextAttemptAt")}, x.${s("createdAt")}
    limit least(greatest(coalesce(claim_sync_states.batch, 10), 1), 200)
    for update skip locked
  ), taken as (
    update ${states} y set ${s("status")} = 'syncing', ${s("claim")} = gen_random_uuid(),
      ${s("leaseUntil")} = now() + make_interval(secs => greatest(coalesce(claim_sync_states.lease, ${String(lease)}), 10)),
      ${s("attempts")} = y.${s("attempts")} + 1, ${s("updatedAt")} = now()
    from picked where y.${s("id")} = picked.id
    returning y.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', t.${s("id")}, 'organizationId', t.${s("tenant")}, 'connectionId', t.${s("connection")}, 'entity', t.${s("entity")}, 'localId', t.${s("localId")},
      'direction', t.${s("direction")}, 'payloadHash', t.${s("payloadHash")}, 'attempt', t.${s("attempts")}, 'maxAttempts', t.${s("maxAttempts")},
      'claim', t.${s("claim")}, 'idempotencyKey', t.${s("id")}::text || ':' || t.${s("payloadHash")},
      'remoteId', (select z.${m("remoteId")} from ${idMaps} z where z.${m("connection")} = t.${s("connection")} and z.${m("entity")} = t.${s("entity")} and z.${m("localId")} = t.${s("localId")}),
      'remoteVersion', (select z.${m("remoteVersion")} from ${idMaps} z where z.${m("connection")} = t.${s("connection")} and z.${m("entity")} = t.${s("entity")} and z.${m("localId")} = t.${s("localId")})
    ) order by t.${s("nextAttemptAt")}, t.${s("createdAt")}), '[]'::jsonb) into v_out
  from taken t;
  return v_out;
end;
$$;
${serviceGrant(`${fn("claim_sync_states")}(uuid, integer, integer)`)}

-- Service role: records a successful push or pull. The remote id is mapped to
-- the local record. Content that changed while the record was being pushed
-- (pushed_hash differs from the state's hash) leaves it pending again.
create or replace function ${fn("complete_sync_state")}(state_id uuid, claim uuid, remote_id text, remote_version text default null, pushed_hash text default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${states};
  v_again boolean;
begin
  ${serviceOnly("only the service role completes sync work")}
  ${loadRecordUnguarded(`select * into v_row from ${states} where ${s("id")} = complete_sync_state.state_id for update;`, missing("no such sync state"), "service caller")}
  if v_row.${s("status")} <> 'syncing' or v_row.${s("claim")} is distinct from complete_sync_state.claim then
    ${conflict("SYNC_NOT_HELD", "the record is not claimed with this claim, or another worker took it")}
  end if;
  if complete_sync_state.remote_id is null or length(complete_sync_state.remote_id) not between 1 and 200 then
    ${invalid("a remote id has 1 to 200 characters")}
  end if;
  if exists (
    select 1 from ${idMaps} z where z.${m("connection")} = v_row.${s("connection")} and z.${m("entity")} = v_row.${s("entity")}
      and z.${m("remoteId")} = complete_sync_state.remote_id and z.${m("localId")} <> v_row.${s("localId")}
  ) then
    ${conflict("SYNC_REMOTE_ID_TAKEN", "another local record already maps to this remote id")}
  end if;
  insert into ${idMaps} (${m("tenant")}, ${m("connection")}, ${m("entity")}, ${m("localId")}, ${m("remoteId")}, ${m("remoteVersion")}, ${m("contentHash")})
  values (v_row.${s("tenant")}, v_row.${s("connection")}, v_row.${s("entity")}, v_row.${s("localId")}, complete_sync_state.remote_id, complete_sync_state.remote_version, coalesce(complete_sync_state.pushed_hash, v_row.${s("payloadHash")}))
  on conflict (${m("connection")}, ${m("entity")}, ${m("localId")}) do update set
    ${m("remoteId")} = excluded.${m("remoteId")}, ${m("remoteVersion")} = excluded.${m("remoteVersion")},
    ${m("contentHash")} = excluded.${m("contentHash")}, ${m("syncedAt")} = now();
  v_again := complete_sync_state.pushed_hash is not null and complete_sync_state.pushed_hash <> v_row.${s("payloadHash")};
  update ${states} set ${s("status")} = case when v_again then 'pending' else 'synced' end,
    ${s("attempts")} = 0, ${s("nextAttemptAt")} = now(), ${s("claim")} = null, ${s("leaseUntil")} = null,
    ${s("remoteId")} = complete_sync_state.remote_id, ${s("lastError")} = null, ${s("lastErrorCode")} = null,
    ${s("syncedAt")} = case when v_again then ${s("syncedAt")} else now() end, ${s("updatedAt")} = now()
  where ${s("id")} = v_row.${s("id")} returning * into v_row;
  update ${connections} set ${c("lastSyncedAt")} = now(), ${c("lastError")} = null where ${c("id")} = v_row.${s("connection")};
  if not v_again then
    ${stateEvent("sync_state.synced", "v_row", `, 'remoteId', v_row.${s("remoteId")}`)}
  end if;
  return ${stateJson("v_row")};
end;
$$;
${serviceGrant(`${fn("complete_sync_state")}(uuid, uuid, text, text, text)`)}

-- Service role: records a failed attempt. kind is transient, rate_limited,
-- unauthorized, conflict or permanent. A transient or rate limited failure
-- retries after the provider's retry_after_seconds, or after an exponential
-- backoff from ${String(retryBase)} seconds up to ${String(retryMax)}, until the record has used every
-- attempt. A rate limit with scope connection holds back the whole connection,
-- other records keep going otherwise. An unauthorized failure puts the
-- connection in needs_auth and gives the attempt back. A conflict waits for
-- resolve_sync_state, and a permanent failure stops the record.
create or replace function ${fn("fail_sync_state")}(state_id uuid, claim uuid, kind text, code text default null, message text default null, retry_after_seconds integer default null, scope text default 'record')
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${states};
  v_conn ${connections};
  v_delay integer;
  v_error text := left(coalesce(fail_sync_state.message, fail_sync_state.code, fail_sync_state.kind), 2000);
begin
  ${serviceOnly("only the service role fails sync work")}
  if fail_sync_state.kind is null or fail_sync_state.kind not in (${textList(FAILURE_KINDS)}) then
    ${invalid(`kind is ${FAILURE_KINDS.join(", ")}`)}
  end if;
  if fail_sync_state.scope is null or fail_sync_state.scope not in ('record', 'connection') then
    ${invalid("scope is record or connection")}
  end if;
  ${loadRecordUnguarded(`select * into v_row from ${states} where ${s("id")} = fail_sync_state.state_id for update;`, missing("no such sync state"), "service caller")}
  if v_row.${s("status")} <> 'syncing' or v_row.${s("claim")} is distinct from fail_sync_state.claim then
    ${conflict("SYNC_NOT_HELD", "the record is not claimed with this claim, or another worker took it")}
  end if;
  v_delay := least(coalesce(fail_sync_state.retry_after_seconds, least(${String(retryBase)}::numeric * power(2, least(greatest(v_row.${s("attempts")} - 1, 0), 20)), ${String(retryMax)})::integer), 86400);
  v_delay := greatest(v_delay, 1);
  if fail_sync_state.kind = 'unauthorized' then
    update ${connections} set ${c("status")} = 'needs_auth', ${c("lastError")} = v_error, ${c("updatedAt")} = now()
    where ${c("id")} = v_row.${s("connection")} returning * into v_conn;
    update ${states} set ${s("status")} = 'pending', ${s("attempts")} = greatest(${s("attempts")} - 1, 0), ${s("nextAttemptAt")} = now(),
      ${s("claim")} = null, ${s("leaseUntil")} = null, ${s("lastError")} = v_error, ${s("lastErrorCode")} = fail_sync_state.code, ${s("updatedAt")} = now()
    where ${s("id")} = v_row.${s("id")} returning * into v_row;
    ${connectionEvent("sync_connection.updated", "v_conn")}
  elsif fail_sync_state.kind = 'conflict' then
    update ${states} set ${s("status")} = 'conflict', ${s("claim")} = null, ${s("leaseUntil")} = null,
      ${s("lastError")} = v_error, ${s("lastErrorCode")} = fail_sync_state.code, ${s("updatedAt")} = now()
    where ${s("id")} = v_row.${s("id")} returning * into v_row;
    ${stateEvent("sync_state.conflicted", "v_row", `, 'code', v_row.${s("lastErrorCode")}, 'error', v_row.${s("lastError")}`)}
  elsif fail_sync_state.kind = 'permanent' or v_row.${s("attempts")} >= v_row.${s("maxAttempts")} then
    update ${states} set ${s("status")} = 'failed', ${s("claim")} = null, ${s("leaseUntil")} = null,
      ${s("lastError")} = v_error, ${s("lastErrorCode")} = fail_sync_state.code, ${s("updatedAt")} = now()
    where ${s("id")} = v_row.${s("id")} returning * into v_row;
    ${stateEvent("sync_state.failed", "v_row", `, 'code', v_row.${s("lastErrorCode")}, 'error', v_row.${s("lastError")}`)}
  else
    update ${states} set ${s("status")} = 'pending', ${s("nextAttemptAt")} = now() + make_interval(secs => v_delay),
      ${s("claim")} = null, ${s("leaseUntil")} = null, ${s("lastError")} = v_error, ${s("lastErrorCode")} = fail_sync_state.code, ${s("updatedAt")} = now()
    where ${s("id")} = v_row.${s("id")} returning * into v_row;
    if fail_sync_state.kind = 'rate_limited' and fail_sync_state.scope = 'connection' then
      update ${connections} set ${c("blockedUntil")} = greatest(coalesce(${c("blockedUntil")}, now()), now() + make_interval(secs => v_delay)), ${c("lastError")} = v_error
      where ${c("id")} = v_row.${s("connection")};
    end if;
    ${nudge(`v_row.${s("connection")}`, "v_delay")}
  end if;
  return ${stateJson("v_row")};
end;
$$;
${serviceGrant(`${fn("fail_sync_state")}(uuid, uuid, text, text, text, integer, text)`)}

-- Service role: a failure that belongs to the connection, such as a pull that
-- was refused. unauthorized needs a new credential; rate_limited holds the
-- connection back for retry_after_seconds.
create or replace function ${fn("report_sync_connection_error")}(connection_id uuid, kind text, message text default null, retry_after_seconds integer default null)
returns jsonb
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn ${connections};
begin
  ${serviceOnly("only the service role reports a connection error")}
  if report_sync_connection_error.kind is null or report_sync_connection_error.kind not in ('transient', 'rate_limited', 'unauthorized', 'permanent') then
    ${invalid("kind is transient, rate_limited, unauthorized or permanent")}
  end if;
  ${loadConnection("report_sync_connection_error.connection_id")}
  update ${connections} set
    ${c("status")} = case when report_sync_connection_error.kind = 'unauthorized' then 'needs_auth' else ${c("status")} end,
    ${c("blockedUntil")} = case when report_sync_connection_error.kind = 'rate_limited' then now() + make_interval(secs => least(greatest(coalesce(report_sync_connection_error.retry_after_seconds, ${String(retryBase)}), 1), 86400)) else ${c("blockedUntil")} end,
    ${c("lastError")} = left(coalesce(report_sync_connection_error.message, report_sync_connection_error.kind), 2000),
    ${c("updatedAt")} = now()
  where ${c("id")} = v_conn.${c("id")} returning * into v_conn;
  if report_sync_connection_error.kind = 'unauthorized' then
    ${connectionEvent("sync_connection.updated", "v_conn")}
  end if;
  return ${connectionJson("v_conn")};
end;
$$;
${serviceGrant(`${fn("report_sync_connection_error")}(uuid, text, text, integer)`)}

-- Retries a failed, conflicting or skipped record, or skips it for good.
create or replace function ${fn("resolve_sync_state")}(state_id uuid, resolution text)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${states};
begin
  ${loadRecord(`select * into v_row from ${states} where ${s("id")} = resolve_sync_state.state_id for update;`, missing("no such sync state"), guard(`v_row.${s("tenant")}`, read, manage, "no such sync state", "resolving a sync state needs the sync.manage permission"))}
  if resolve_sync_state.resolution is null or resolve_sync_state.resolution not in ('retry', 'skip') then
    ${invalid("resolution is retry or skip")}
  end if;
  if v_row.${s("status")} not in ('failed', 'conflict', 'skipped') then
    ${conflict("SYNC_NOT_RESOLVABLE", "only a failed, conflicting or skipped record can be resolved")}
  end if;
  update ${states} set
    ${s("status")} = case when resolve_sync_state.resolution = 'retry' then 'pending' else 'skipped' end,
    ${s("attempts")} = 0, ${s("nextAttemptAt")} = now(), ${s("updatedAt")} = now()
  where ${s("id")} = v_row.${s("id")} returning * into v_row;
  if resolve_sync_state.resolution = 'retry' then
    ${nudge(`v_row.${s("connection")}`)}
  end if;
  return ${stateJson("v_row")};
end;
$$;
${userGrant(`${fn("resolve_sync_state")}(uuid, text)`)}

create or replace function ${fn("get_sync_state")}(connection_id uuid, entity text, local_id text, direction text default 'push')
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select ${stateJson("x")} from ${states} x
  where x.${s("connection")} = get_sync_state.connection_id and x.${s("entity")} = get_sync_state.entity
    and x.${s("localId")} = get_sync_state.local_id and x.${s("direction")} = get_sync_state.direction
$$;
${userGrant(`${fn("get_sync_state")}(uuid, text, text, text)`)}

create or replace function ${fn("list_sync_states")}(tenant ${id}, connection_id uuid default null, status text default null, entity text default null, max_rows integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(${stateJson("q")} order by q.${s("updatedAt")} desc, q.${s("id")}), '[]'::jsonb)
  from (
    select x.* from ${states} x
    where x.${s("tenant")} = list_sync_states.tenant
      and (list_sync_states.connection_id is null or x.${s("connection")} = list_sync_states.connection_id)
      and (list_sync_states.status is null or x.${s("status")} = list_sync_states.status)
      and (list_sync_states.entity is null or x.${s("entity")} = list_sync_states.entity)
    order by x.${s("updatedAt")} desc, x.${s("id")}
    limit least(greatest(coalesce(list_sync_states.max_rows, 100), 1), 500)
  ) q
$$;
${userGrant(`${fn("list_sync_states")}(${id}, uuid, text, text, integer)`)}

-- The mapping of a local record to its remote one, found by either id.
create or replace function ${fn("lookup_sync_id")}(connection_id uuid, entity text, local_id text default null, remote_id text default null)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${idMaps};
begin
  if (lookup_sync_id.local_id is null) = (lookup_sync_id.remote_id is null) then
    ${invalid("name a local id or a remote id, not both and not neither")}
  end if;
  ${loadRecordUnguarded(
    `select * into v_row from ${idMaps} x
    where x.${m("connection")} = lookup_sync_id.connection_id and x.${m("entity")} = lookup_sync_id.entity
      and (x.${m("localId")} = lookup_sync_id.local_id or x.${m("remoteId")} = lookup_sync_id.remote_id);`,
    "return null;",
    "row security",
  )}
  return ${mapJson("v_row")};
end;
$$;
${userGrant(`${fn("lookup_sync_id")}(uuid, text, text, text)`)}

-- Records that a local record is a remote one, for a pull that found a record
-- the app already has. Service role or sync.manage.
create or replace function ${fn("link_sync_id")}(connection_id uuid, entity text, local_id text, remote_id text, remote_version text default null, content_hash text default null)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn ${connections};
  v_row ${idMaps};
begin
  ${loadConnection("link_sync_id.connection_id", "for share")}
  ${guard(`v_conn.${c("tenant")}`, manage, manage, "no such sync connection", "linking records needs the sync.manage permission")}
  if link_sync_id.entity is null or link_sync_id.entity !~ '${SLUG}' or link_sync_id.local_id is null or length(link_sync_id.local_id) not between 1 and 200
    or link_sync_id.remote_id is null or length(link_sync_id.remote_id) not between 1 and 200 then
    ${invalid("an entity, a local id and a remote id are needed")}
  end if;
  if exists (
    select 1 from ${idMaps} z where z.${m("connection")} = v_conn.${c("id")} and z.${m("entity")} = link_sync_id.entity
      and z.${m("remoteId")} = link_sync_id.remote_id and z.${m("localId")} <> link_sync_id.local_id
  ) then
    ${conflict("SYNC_REMOTE_ID_TAKEN", "another local record already maps to this remote id")}
  end if;
  insert into ${idMaps} (${m("tenant")}, ${m("connection")}, ${m("entity")}, ${m("localId")}, ${m("remoteId")}, ${m("remoteVersion")}, ${m("contentHash")})
  values (v_conn.${c("tenant")}, v_conn.${c("id")}, link_sync_id.entity, link_sync_id.local_id, link_sync_id.remote_id, link_sync_id.remote_version, link_sync_id.content_hash)
  on conflict (${m("connection")}, ${m("entity")}, ${m("localId")}) do update set
    ${m("remoteId")} = excluded.${m("remoteId")}, ${m("remoteVersion")} = excluded.${m("remoteVersion")},
    ${m("contentHash")} = excluded.${m("contentHash")}, ${m("syncedAt")} = now()
  returning * into v_row;
  return ${mapJson("v_row")};
end;
$$;
${userGrant(`${fn("link_sync_id")}(uuid, text, text, text, text, text)`)}

-- Service role: where the pull of a stream stopped, or null.
create or replace function ${fn("get_sync_cursor")}(connection_id uuid, stream text)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_cursor jsonb;
begin
  ${serviceOnly("only the service role reads a sync cursor")}
  select x.${u("cursor")} into v_cursor from ${cursors} x
    where x.${u("connection")} = get_sync_cursor.connection_id and x.${u("stream")} = get_sync_cursor.stream;
  return v_cursor;
end;
$$;
${serviceGrant(`${fn("get_sync_cursor")}(uuid, text)`)}

-- Service role: moves a stream's cursor. A null cursor starts the stream over.
create or replace function ${fn("advance_sync_cursor")}(connection_id uuid, stream text, cursor jsonb)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn ${connections};
begin
  ${serviceOnly("only the service role moves a sync cursor")}
  if advance_sync_cursor.stream is null or advance_sync_cursor.stream !~ '${SLUG}' then
    ${invalid("a stream is a lowercase name")}
  end if;
  ${loadConnection("advance_sync_cursor.connection_id", "for share")}
  if advance_sync_cursor.cursor is null or jsonb_typeof(advance_sync_cursor.cursor) = 'null' then
    delete from ${cursors} where ${u("connection")} = v_conn.${c("id")} and ${u("stream")} = advance_sync_cursor.stream;
    return true;
  end if;
  insert into ${cursors} (${u("tenant")}, ${u("connection")}, ${u("stream")}, ${u("cursor")})
  values (v_conn.${c("tenant")}, v_conn.${c("id")}, advance_sync_cursor.stream, advance_sync_cursor.cursor)
  on conflict (${u("connection")}, ${u("stream")}) do update set ${u("cursor")} = excluded.${u("cursor")}, ${u("updatedAt")} = now();
  return true;
end;
$$;
${serviceGrant(`${fn("advance_sync_cursor")}(uuid, text, jsonb)`)}

-- Service role: true the first time a webhook delivery key is seen for a
-- connection, false for a repeat. Keys older than 30 days are forgotten.
create or replace function ${fn("record_sync_webhook")}(connection_id uuid, key text)
returns boolean
language plpgsql
volatile
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_conn ${connections};
  v_new integer;
begin
  ${serviceOnly("only the service role records a sync webhook")}
  if record_sync_webhook.key is null or length(record_sync_webhook.key) not between 1 and 300 then
    ${invalid("a delivery key has 1 to 300 characters")}
  end if;
  ${loadConnection("record_sync_webhook.connection_id", "for share")}
  delete from ${hooks} where ${w("connection")} = v_conn.${c("id")} and ${w("receivedAt")} < now() - interval '30 days';
  insert into ${hooks} (${w("tenant")}, ${w("connection")}, ${w("key")}) values (v_conn.${c("tenant")}, v_conn.${c("id")}, record_sync_webhook.key)
  on conflict do nothing;
  get diagnostics v_new = row_count;
  return v_new = 1;
end;
$$;
${serviceGrant(`${fn("record_sync_webhook")}(uuid, text)`)}

-- Service role: the connections that have work to claim now.
create or replace function ${fn("due_sync_connections")}(max_rows integer default 50)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_out jsonb;
begin
  ${serviceOnly("only the service role lists due sync connections")}
  select coalesce(jsonb_agg(jsonb_build_object('connectionId', q.id, 'organizationId', q.tenant, 'provider', q.provider, 'due', q.due) order by q.due), '[]'::jsonb) into v_out
  from (
    select z.* from (
      select x.${c("id")} as id, x.${c("tenant")} as tenant, x.${c("provider")} as provider,
        (select min(y.${s("nextAttemptAt")}) from ${states} y where y.${s("connection")} = x.${c("id")} and ((y.${s("status")} = 'pending' and y.${s("nextAttemptAt")} <= now()) or (y.${s("status")} = 'syncing' and y.${s("leaseUntil")} < now()))) as due
      from ${connections} x
      where x.${c("status")} = 'active' and (x.${c("blockedUntil")} is null or x.${c("blockedUntil")} <= now())
    ) z
    where z.due is not null
    order by z.due
    limit least(greatest(coalesce(due_sync_connections.max_rows, 50), 1), 500)
  ) q;
  return v_out;
end;
$$;
${serviceGrant(`${fn("due_sync_connections")}(integer)`)}
`;
}
