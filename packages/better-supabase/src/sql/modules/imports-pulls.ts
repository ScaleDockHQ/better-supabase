import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { policy as makePolicy, renderPolicy } from "../policy.ts";
import {
  loadRecordUnguarded,
  requireRow,
  requireTouched,
} from "../record-guard.ts";
import { conflict, ensureCheck, fail, serviceGrant } from "../shared.ts";
import { lockModuleTable } from "./over-app.ts";

/**
 * `names.tables.pulls`: the state of a recurring pull per tenant, source and
 * connection key (`''` for a source with one connection).
 */
export const PULL_TABLE = {
  name: "import_pulls",
  app: {},
  optionalTable: true,
  omitUnless: { option: "pulls", value: "cursor" },
  // The claim is a lease token, not the tenant's data.
  lifecycle: { tenant: "tenant", export: true, omit: ["claim"] },
  columns: {
    tenant: "tenant_id",
    source: "source",
    key: "connection_key",
    status: "status",
    cursor: "cursor",
    run: "run_id",
    claim: "claim",
    leaseSeconds: "lease_seconds",
    leaseUntil: "lease_expires_at",
    lastSuccessAt: "last_success_at",
    lastError: "last_error",
    lastErrorAt: "last_error_at",
    failures: "failures",
    nextDueAt: "next_due_at",
    createdAt: "created_at",
    updatedAt: "updated_at",
  },
} as const;

/** Whether `imports.options.pulls` turns the pull state on. */
function pullsOn(ctx: BlockSqlContext): boolean {
  const raw: unknown = ctx.option("pulls");

  if (raw === undefined) {
    return false;
  }

  if (raw !== "cursor") {
    throw new TypeError("blocks['imports'].options.pulls must be cursor");
  }

  return true;
}

/** The contract entries of the pull functions, when `pulls` is on. */
export function pullContract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  if (!pullsOn(ctx)) {
    return [];
  }

  return [
    {
      name: "claim_import_pull",
      args: ["{id}", "text", "integer", "text"],
      returns: "jsonb",
    },
    {
      name: "advance_import_pull",
      args: ["{id}", "text", "uuid", "jsonb", "jsonb", "text", "uuid"],
      returns: "boolean",
    },
    {
      name: "complete_import_pull",
      args: ["{id}", "text", "uuid", "jsonb", "timestamptz", "text", "uuid"],
      returns: "boolean",
    },
    {
      name: "fail_import_pull",
      args: ["{id}", "text", "uuid", "text", "timestamptz", "text"],
      returns: "boolean",
    },
    {
      name: "delete_import_pull",
      args: ["{id}", "text", "text"],
      returns: "boolean",
    },
    { name: "due_import_pulls", args: ["integer"], returns: "jsonb" },
    {
      name: "import_hashes",
      args: ["{id}", "text", "text", "jsonb"],
      returns: "jsonb",
    },
  ];
}

/**
 * The pull state of API sources (ADR 1294): one row per tenant, source and
 * connection key with the cursor, the claim of the worker that pulls, the last
 * success and error and when the next pull is due. A worker claims the row,
 * stages each page with `advance_import_pull` (the chunk and the cursor commit
 * together), then completes or fails it. Members with the imports manage
 * permission read the rows; only the service role writes them.
 */
export function pullSql(
  ctx: BlockSqlContext,
  runs: string,
  manage: string,
): string {
  if (!pullsOn(ctx)) {
    return "";
  }

  const pulls = ctx.table("pulls");
  const k = ctx.tableName("pulls").name;
  const p = (column: string): string => ctx.col("pulls", column);
  const records = ctx.table("records");
  const x = (column: string): string => ctx.col("records", column);
  const fn = (name: string): string => ctx.fn(name);
  const id = ctx.idType;

  const held = (name: string): string =>
    `x.${p("tenant")} = ${name}.tenant and x.${p("source")} = ${name}.source and x.${p("key")} = coalesce(${name}.key, '')
    and x.${p("claim")} = ${name}.claim and x.${p("status")} = 'running' and x.${p("leaseUntil")} > now()`;

  const notHeld = conflict(
    "IMPORT_PULL_NOT_HELD",
    "the pull is not claimed with this claim, or its lease ran out",
  );

  // A run a pull names belongs to the pull's tenant (another tenant's run
  // answers like a missing one) and imports the pull's source.
  const runCheck = (name: string, run: string): string => `
    if not exists (select 1 from ${runs} r where r.${ctx.col("runs", "id")} = ${run} and r.${ctx.col("runs", "tenant")} = ${name}.tenant) then
      ${fail("IMPORT_NOT_FOUND", "import not found", "P0002")}
    end if;
    if not exists (select 1 from ${runs} r where r.${ctx.col("runs", "id")} = ${run} and r.${ctx.col("runs", "source")} = ${name}.source) then
      ${fail("IMPORT_PULL_SOURCE_MISMATCH", "the run imports another source than the pull", "22023")}
    end if;`;

  // One audit entry per failure, recovery and removal of a pull, never for a
  // cursor, lease or timestamp; nothing without the audit module.
  const audited = (
    name: string,
    type: string,
    summary: string,
    error = "null",
  ): string =>
    ctx.audit({
      type,
      payload: `jsonb_build_object('organizationId', ${name}.tenant, 'name', ${name}.source, 'id', coalesce(${name}.key, ''), 'error', ${error})`,
      subject: `'import-pulls/' || ${name}.source`,
      tenant: `${name}.tenant`,
      audit: {
        category: "integration",
        targetType: "import_pull",
        recordId: `${name}.source || ':' || coalesce(${name}.key, '')`,
        targetLabel: `${name}.source`,
        summary: `'${summary}'`,
        actorKind: "'integration'",
      },
    });

  return `
create table if not exists ${pulls} (
  ${p("tenant")} ${id} not null,
  ${p("source")} text not null,
  ${p("key")} text not null default '',
  ${p("status")} text not null default 'idle',
  ${p("cursor")} jsonb,
  ${p("run")} uuid references ${runs} (${ctx.col("runs", "id")}) on delete set null,
  ${p("claim")} uuid,
  ${p("leaseSeconds")} integer not null default 300,
  ${p("leaseUntil")} timestamptz,
  ${p("lastSuccessAt")} timestamptz,
  ${p("lastError")} text,
  ${p("lastErrorAt")} timestamptz,
  ${p("failures")} integer not null default 0,
  ${p("nextDueAt")} timestamptz,
  ${p("createdAt")} timestamptz not null default now(),
  ${p("updatedAt")} timestamptz not null default now(),
  primary key (${p("tenant")}, ${p("source")}, ${p("key")})
);
${ensureCheck(pulls, `bsb_${k}_status`, `${p("status")} in ('idle', 'running', 'failed')`)}
create index if not exists ${sqlIdent(`${k}_due_idx`)} on ${pulls} (${p("nextDueAt")}) where ${p("nextDueAt")} is not null;
create index if not exists ${sqlIdent(`${k}_run_idx`)} on ${pulls} (${p("run")}) where ${p("run")} is not null;
${lockModuleTable(ctx, "pulls", { read: true })}
${renderPolicy(
  makePolicy({
    table: pulls,
    name: sqlIdent(`${k}_read`),
    command: "select",
    roles: ["authenticated"],
    using: ctx.scope.check(p("tenant"), manage),
  }),
  { target: pulls },
)}

-- Claims the pull of a tenant's source for lease seconds and answers { claim,
-- cursor, runId, lastSuccessAt, failures }, or null while another worker holds
-- a live claim. key names one connection of the source (an account at the
-- provider); each key has its own cursor and claim, and '' is the source's
-- only connection. The first claim creates the row. A worker that needs longer
-- renews the lease with advance_import_pull.
drop function if exists ${fn("claim_import_pull")}(${id}, text, integer);
create or replace function ${fn("claim_import_pull")}(tenant ${id}, source text, lease integer default 300, key text default '')
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_row ${pulls};
begin
  if coalesce(claim_import_pull.source, '') = '' or coalesce(claim_import_pull.lease, 0) not between 1 and 3600 then
    ${fail("IMPORT_ITEM_INVALID", "a pull needs a source and a lease of 1 to 3600 seconds", "22023")}
  end if;
  if length(coalesce(claim_import_pull.key, '')) > 200 then
    ${fail("IMPORT_ITEM_INVALID", "a pull key has at most 200 characters", "22023")}
  end if;
  insert into ${pulls} (${p("tenant")}, ${p("source")}, ${p("key")})
  values (claim_import_pull.tenant, claim_import_pull.source, coalesce(claim_import_pull.key, ''))
  on conflict (${p("tenant")}, ${p("source")}, ${p("key")}) do nothing;
  update ${pulls} x set ${p("status")} = 'running', ${p("claim")} = gen_random_uuid(),
    ${p("leaseSeconds")} = claim_import_pull.lease,
    ${p("leaseUntil")} = now() + make_interval(secs => claim_import_pull.lease), ${p("updatedAt")} = now()
  where x.${p("tenant")} = claim_import_pull.tenant and x.${p("source")} = claim_import_pull.source
    and x.${p("key")} = coalesce(claim_import_pull.key, '')
    and (x.${p("status")} <> 'running' or x.${p("leaseUntil")} is null or x.${p("leaseUntil")} <= now())
  returning x.* into v_row;
  if v_row.${p("claim")} is null then
    return null;
  end if;
  return jsonb_build_object('claim', v_row.${p("claim")}, 'cursor', v_row.${p("cursor")}, 'runId', v_row.${p("run")},
    'lastSuccessAt', v_row.${p("lastSuccessAt")}, 'failures', v_row.${p("failures")});
end;
$$;
${serviceGrant(`${fn("claim_import_pull")}(${id}, text, integer, text)`)}

-- Moves the cursor of a held pull and renews its lease. stage { run, entity,
-- chunk, items } also stores that chunk with store_import_chunk, in the same
-- transaction, so a crash never keeps a cursor without its page or a page
-- without its cursor. False when the chunk was done already. run records the run
-- the pull feeds when the caller stages chunks itself; with a stage it must be
-- the stage's run.
drop function if exists ${fn("advance_import_pull")}(${id}, text, uuid, jsonb, jsonb);
create or replace function ${fn("advance_import_pull")}(tenant ${id}, source text, claim uuid, cursor jsonb, stage jsonb default null, key text default '', run uuid default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run uuid;
  v_stored boolean := true;
begin
  ${requireRow(`perform 1 from ${pulls} x where ${held("advance_import_pull")} for update;`, notHeld)}
  if advance_import_pull.stage is not null then
    if jsonb_typeof(advance_import_pull.stage) <> 'object' or nullif(advance_import_pull.stage ->> 'run', '') is null
      or nullif(advance_import_pull.stage ->> 'entity', '') is null or jsonb_typeof(advance_import_pull.stage -> 'chunk') <> 'number' then
      ${fail("IMPORT_ITEM_INVALID", "a stage is { run, entity, chunk, items }", "22023")}
    end if;
    v_run := (advance_import_pull.stage ->> 'run')::uuid;
    if not exists (select 1 from ${runs} r where r.${ctx.col("runs", "id")} = v_run and r.${ctx.col("runs", "tenant")} = advance_import_pull.tenant) then
      ${fail("IMPORT_NOT_FOUND", "import not found", "P0002")}
    end if;
    -- A page belongs to a run of the same source, so its keys map to the
    -- records that source imported.
    if not exists (select 1 from ${runs} r where r.${ctx.col("runs", "id")} = v_run and r.${ctx.col("runs", "source")} = advance_import_pull.source) then
      ${fail("IMPORT_PULL_SOURCE_MISMATCH", "the staged run imports another source than the pull", "22023")}
    end if;
    if advance_import_pull.run is not null and advance_import_pull.run <> v_run then
      ${fail("IMPORT_ITEM_INVALID", "run and the stage's run differ", "22023")}
    end if;
    v_stored := ${fn("store_import_chunk")}(v_run, advance_import_pull.stage ->> 'entity', (advance_import_pull.stage ->> 'chunk')::integer, advance_import_pull.stage -> 'items');
  elsif advance_import_pull.run is not null then
    ${runCheck("advance_import_pull", "advance_import_pull.run")}
    v_run := advance_import_pull.run;
  end if;
  update ${pulls} x set ${p("cursor")} = advance_import_pull.cursor, ${p("run")} = coalesce(v_run, x.${p("run")}),
    ${p("leaseUntil")} = now() + make_interval(secs => x.${p("leaseSeconds")}), ${p("updatedAt")} = now()
  where ${held("advance_import_pull")};
  return v_stored;
end;
$$;
${serviceGrant(`${fn("advance_import_pull")}(${id}, text, uuid, jsonb, jsonb, text, uuid)`)}

-- Ends a held pull as a success: releases the claim, keeps cursor (or the last
-- advanced one), clears the error and sets when the next pull is due. run
-- records the run the pull fed, of the same tenant and source.
drop function if exists ${fn("complete_import_pull")}(${id}, text, uuid, jsonb, timestamptz);
create or replace function ${fn("complete_import_pull")}(tenant ${id}, source text, claim uuid, cursor jsonb default null, next_due_at timestamptz default null, key text default '', run uuid default null)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_failed boolean;
begin
  ${loadRecordUnguarded(
    `select x.${p("lastError")} is not null or x.${p("failures")} > 0 into v_failed
  from ${pulls} x where ${held("complete_import_pull")} for update;`,
    notHeld,
    "service caller",
  )}
  if complete_import_pull.run is not null then
    ${runCheck("complete_import_pull", "complete_import_pull.run")}
  end if;
  update ${pulls} x set ${p("run")} = coalesce(complete_import_pull.run, x.${p("run")}), ${p("status")} = 'idle', ${p("claim")} = null, ${p("leaseUntil")} = null,
    ${p("cursor")} = coalesce(complete_import_pull.cursor, x.${p("cursor")}), ${p("lastSuccessAt")} = now(),
    ${p("lastError")} = null, ${p("lastErrorAt")} = null, ${p("failures")} = 0,
    ${p("nextDueAt")} = complete_import_pull.next_due_at, ${p("updatedAt")} = now()
  where ${held("complete_import_pull")};
  if v_failed then
    ${audited("complete_import_pull", "import_pull.recovered", "pull recovered")}
  end if;
  return true;
end;
$$;
${serviceGrant(`${fn("complete_import_pull")}(${id}, text, uuid, jsonb, timestamptz, text, uuid)`)}

-- Ends a held pull as a failure: releases the claim, keeps the last advanced
-- cursor so the next pull resumes there, records the message (2000 characters)
-- and counts the failure. retry_at is when the pull is due again.
drop function if exists ${fn("fail_import_pull")}(${id}, text, uuid, text, timestamptz);
create or replace function ${fn("fail_import_pull")}(tenant ${id}, source text, claim uuid, message text, retry_at timestamptz default null, key text default '')
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  ${requireTouched(
    `update ${pulls} x set ${p("status")} = 'failed', ${p("claim")} = null, ${p("leaseUntil")} = null,
    ${p("lastError")} = left(coalesce(fail_import_pull.message, ''), 2000), ${p("lastErrorAt")} = now(),
    ${p("failures")} = x.${p("failures")} + 1, ${p("nextDueAt")} = fail_import_pull.retry_at, ${p("updatedAt")} = now()
  where ${held("fail_import_pull")};`,
    notHeld,
  )}
  ${audited("fail_import_pull", "import_pull.failed", "pull failed", "left(coalesce(fail_import_pull.message, ''), 2000)")}
  return true;
end;
$$;
${serviceGrant(`${fn("fail_import_pull")}(${id}, text, uuid, text, timestamptz, text)`)}

-- Removes the pull of one connection, for a connection that went away, so a
-- new connection starts from no cursor. It also removes a pull under a live
-- claim; that claim's next call answers IMPORT_PULL_NOT_HELD. False when there
-- was no such pull.
create or replace function ${fn("delete_import_pull")}(tenant ${id}, source text, key text default '')
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  ${requireTouched(
    `delete from ${pulls} x
  where x.${p("tenant")} = delete_import_pull.tenant and x.${p("source")} = delete_import_pull.source
    and x.${p("key")} = coalesce(delete_import_pull.key, '');`,
    "return false;",
  )}
  ${audited("delete_import_pull", "import_pull.deleted", "pull deleted")}
  return true;
end;
$$;
${serviceGrant(`${fn("delete_import_pull")}(${id}, text, text)`)}

-- The pulls that are due and not held by a live claim, oldest due first, as
-- [{ organizationId, source, key, nextDueAt, failures }], for a scheduler.
create or replace function ${fn("due_import_pulls")}(row_limit integer default 100)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object('organizationId', d.${p("tenant")}, 'source', d.${p("source")}, 'key', d.${p("key")},
    'nextDueAt', d.${p("nextDueAt")}, 'failures', d.${p("failures")}) order by d.${p("nextDueAt")}, d.${p("tenant")}, d.${p("source")}, d.${p("key")}), '[]'::jsonb)
  from (
    select x.* from ${pulls} x
    where x.${p("nextDueAt")} is not null and x.${p("nextDueAt")} <= now()
      and (x.${p("status")} <> 'running' or x.${p("leaseUntil")} is null or x.${p("leaseUntil")} <= now())
    order by x.${p("nextDueAt")}, x.${p("tenant")}, x.${p("source")}, x.${p("key")}
    limit least(greatest(coalesce(due_import_pulls.row_limit, 100), 1), 1000)
  ) d
$$;
${serviceGrant(`${fn("due_import_pulls")}(integer)`)}

-- The stored content hashes of some keys of an entity, as { "<key>": "<hash>" }
-- or, for keys given as { key, scope }, { "<scope>\\u001f<key>": "<hash>" }, so
-- a pull compares one page with what was imported instead of exporting every
-- hash of the source. Unknown keys are left out; at most 1000 keys.
create or replace function ${fn("import_hashes")}(tenant ${id}, source text, entity text, keys jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  if jsonb_typeof(import_hashes.keys) is distinct from 'array' or jsonb_array_length(import_hashes.keys) > 1000 then
    ${fail("IMPORT_ITEM_INVALID", "keys must be an array of at most 1000 keys", "22023")}
  end if;
  return coalesce((
    select jsonb_object_agg(q.slot, h.${x("contentHash")})
    from (
      select case when jsonb_typeof(k.value) = 'string' then k.value #>> '{}' else k.value ->> 'key' end as key,
        case when jsonb_typeof(k.value) = 'string' then '' else coalesce(k.value ->> 'scope', '') end as scope,
        case when jsonb_typeof(k.value) = 'string' then k.value #>> '{}' else coalesce(k.value ->> 'scope', '') || chr(31) || (k.value ->> 'key') end as slot
      from jsonb_array_elements(import_hashes.keys) k(value)
    ) q
    join ${records} h on h.${x("tenant")} = import_hashes.tenant and h.${x("source")} = import_hashes.source
      and h.${x("entity")} = import_hashes.entity and h.${x("role")} = 'primary'
      and h.${x("scope")} = q.scope and h.${x("externalKey")} = q.key
    where q.key is not null
  ), '{}'::jsonb);
end;
$$;
${serviceGrant(`${fn("import_hashes")}(${id}, text, text, jsonb)`)}
`;
}
