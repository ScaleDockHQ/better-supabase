import type { BlockSqlContext } from "../context.ts";

import { sqlIdent } from "../../core/template.ts";
import { loadRecordUnguarded, requireTouched } from "../record-guard.ts";
import {
  conflict,
  ensureCheck,
  fail,
  lockTable,
  serviceGrant,
} from "../shared.ts";
import { dryRunCleanup } from "./imports-dry-run.ts";
import { revertHooks } from "./imports-revert.ts";

/** How long a chunk of a later wave waits before a worker tries it again. */
const WAVE_WAIT_SECONDS = 10;

/** `names.tables.chunks`: the stored items of one chunk of an entity's import. */
export const CHUNK_TABLE = {
  name: "import_chunks",
  app: {},
  lifecycle: { tenant: "tenant", export: false },
  columns: {
    run: "run_id",
    tenant: "tenant_id",
    entity: "entity",
    chunk: "chunk",
    items: "items",
    status: "status",
    result: "result",
    claimedAt: "claimed_at",
    doneAt: "done_at",
    createdAt: "created_at",
  },
} as const;

/**
 * The chunk table: one row per chunk of an entity's items, so a worker writes a
 * large import in batches that each survive a retry (ADR 0437).
 */
export function chunkTable(ctx: BlockSqlContext, runs: string): string {
  const k = ctx.tableName("chunks").name;
  const chunks = ctx.table("chunks");
  const c = (column: string): string => ctx.col("chunks", column);

  return `
create table if not exists ${chunks} (
  ${c("run")} uuid not null references ${runs} (${ctx.col("runs", "id")}) on delete cascade,
  ${c("tenant")} ${ctx.idType} not null,
  ${c("entity")} text not null,
  ${c("chunk")} integer not null,
  ${c("items")} jsonb,
  ${c("status")} text not null default 'pending',
  ${c("result")} jsonb,
  ${c("claimedAt")} timestamptz,
  ${c("doneAt")} timestamptz,
  ${c("createdAt")} timestamptz not null default now(),
  primary key (${c("run")}, ${c("entity")}, ${c("chunk")})
);
-- A done chunk keeps its result and drops its items (ADR 1223).
alter table ${chunks} alter column ${c("items")} drop not null;
${ensureCheck(chunks, `bsb_${k}_status`, `${c("status")} in ('pending', 'claimed', 'done', 'failed')`)}
${lockTable(chunks, { read: false })}
create index if not exists ${sqlIdent(`${k}_tenant_idx`)} on ${chunks} (${c("tenant")});
create index if not exists ${sqlIdent(`${k}_open_idx`)} on ${chunks} (${c("run")}, ${c("entity")}) where ${c("status")} <> 'done';
`;
}

/**
 * `store_import_chunk`, `claim_import_chunk`, `complete_import_chunk`,
 * `process_import_chunk` and `import_chunk_progress`, all for the service
 * role.
 */
export function chunkFunctions(ctx: BlockSqlContext, runs: string): string {
  const chunks = ctx.table("chunks");
  const c = (column: string): string => ctx.col("chunks", column);
  const r = (column: string): string => ctx.col("runs", column);
  const fn = (name: string): string => ctx.fn(name);

  // A chunk whose earlier wave is still open goes back on the queue with a
  // delay instead of failing, so waiting spends no attempt. Without the queue
  // block the batch refuses it with IMPORT_DEPENDENCY_OPEN as before.
  const requeue = ctx.enqueue(
    "imports",
    `jsonb_build_object('run', process_import_chunk.run, 'entity', process_import_chunk.entity, 'chunk', process_import_chunk.chunk)`,
    `process_import_chunk.run::text || ':' || process_import_chunk.entity || ':' || process_import_chunk.chunk::text || ':wait:' || extract(epoch from clock_timestamp())::text`,
    { delay: String(WAVE_WAIT_SECONDS) },
  );

  const wait = ctx.installed("queue")
    ? `  if ${openWaveSql(ctx, "v_run", "process_import_chunk.run", "process_import_chunk.entity")} then
    ${requeue}
    return jsonb_build_object('waiting', true);
  end if;
`
    : "";

  return `
-- Stores the items of one chunk of an entity, ready for a worker. Storing a chunk
-- again before it is done replaces its items; a done chunk is left as it is and
-- the answer is false.
create or replace function ${fn("store_import_chunk")}(run uuid, entity text, chunk integer, items jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run ${runs};
begin
  ${loadRecordUnguarded(`select * into v_run from ${runs} r where r.${r("id")} = store_import_chunk.run;`, fail("IMPORT_NOT_FOUND", "import not found", "P0002"), "service caller")}
  if v_run.${r("stagingClosedAt")} is not null then
    ${conflict("IMPORT_STAGING_CLOSED", "the import's staging is closed; no more chunks are taken")}
  end if;
  if store_import_chunk.chunk is null or store_import_chunk.chunk < 0 or jsonb_typeof(store_import_chunk.items) is distinct from 'array' then
    ${fail("IMPORT_ITEM_INVALID", "a chunk has a number from 0 and an array of items", "22023")}
  end if;
  insert into ${chunks} (${c("run")}, ${c("tenant")}, ${c("entity")}, ${c("chunk")}, ${c("items")})
  values (store_import_chunk.run, v_run.${r("tenant")}, store_import_chunk.entity, store_import_chunk.chunk, store_import_chunk.items)
  on conflict (${c("run")}, ${c("entity")}, ${c("chunk")}) do update
    set ${c("items")} = excluded.${c("items")}, ${c("status")} = 'pending', ${c("claimedAt")} = null, ${c("result")} = null, ${c("doneAt")} = null
    where ${chunks}.${c("status")} <> 'done';
  return found;
end;
$$;
${serviceGrant(`${fn("store_import_chunk")}(uuid, text, integer, jsonb)`)}

-- Marks a chunk failed with the message a worker gives, so a run can report it
-- instead of retrying it forever. Storing the chunk again makes it pending. A done
-- chunk stays done and the answer is false. A final failure (the queue's last
-- attempt) also fails the run with the chunk's message.
drop function if exists ${fn("fail_import_chunk")}(uuid, text, integer, text);
create or replace function ${fn("fail_import_chunk")}(run uuid, entity text, chunk integer, message text, final boolean default false)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_message text := left(coalesce(fail_import_chunk.message, ''), 500);
begin
  ${requireTouched(
    `update ${chunks} x set ${c("status")} = 'failed', ${c("doneAt")} = now(),
    ${c("result")} = jsonb_build_object('failed', true, 'message', v_message)
  where x.${c("run")} = fail_import_chunk.run and x.${c("entity")} = fail_import_chunk.entity
    and x.${c("chunk")} = fail_import_chunk.chunk and x.${c("status")} in ('pending', 'claimed', 'failed');`,
    "return false;",
  )}
  if coalesce(fail_import_chunk.final, false) then
    update ${runs} r set ${r("status")} = ${ctx.cast("runs", "status", "'failed'")}, ${r("outcome")} = 'failed', ${r("finishedAt")} = now(),
      ${r("errors")} = r.${r("errors")} || jsonb_build_array(jsonb_build_object(
        'entity', fail_import_chunk.entity, 'key', null, 'code', 'IMPORT_CHUNK_FAILED',
        'message', 'chunk ' || fail_import_chunk.chunk::text || ': ' || v_message))
    where r.${r("id")} = fail_import_chunk.run and r.${r("status")} in ('pending', 'running');
  end if;
  return true;
end;
$$;
${serviceGrant(`${fn("fail_import_chunk")}(uuid, text, integer, text, boolean)`)}

-- Takes a pending chunk, or one whose claim is older than lease seconds (a worker
-- that died), and returns { entity, chunk, items }. Null when the chunk is done,
-- missing or held by a live worker. Rows another worker holds are skipped, not waited for.
create or replace function ${fn("claim_import_chunk")}(run uuid, entity text, chunk integer, lease integer default 300)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_items jsonb;
begin
  with pick as (
    select x.${c("run")}, x.${c("entity")}, x.${c("chunk")}
    from ${chunks} x
    where x.${c("run")} = claim_import_chunk.run and x.${c("entity")} = claim_import_chunk.entity and x.${c("chunk")} = claim_import_chunk.chunk
      and x.${c("items")} is not null
      and (x.${c("status")} = 'pending' or (x.${c("status")} = 'claimed' and x.${c("claimedAt")} < now() - make_interval(secs => greatest(claim_import_chunk.lease, 1))))
    for update skip locked
  )
  update ${chunks} x set ${c("status")} = 'claimed', ${c("claimedAt")} = now()
  from pick
  where x.${c("run")} = pick.${c("run")} and x.${c("entity")} = pick.${c("entity")} and x.${c("chunk")} = pick.${c("chunk")}
  returning x.${c("items")} into v_items;
  if v_items is null then
    return null;
  end if;
  return jsonb_build_object('entity', claim_import_chunk.entity, 'chunk', claim_import_chunk.chunk, 'items', v_items);
end;
$$;
${serviceGrant(`${fn("claim_import_chunk")}(uuid, text, integer, integer)`)}

-- Marks a claimed chunk done and keeps what its batch answered. Its items are
-- written, so they are dropped.
create or replace function ${fn("complete_import_chunk")}(run uuid, entity text, chunk integer, result jsonb)
returns boolean
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
begin
  update ${chunks} x set ${c("status")} = 'done', ${c("doneAt")} = now(), ${c("result")} = complete_import_chunk.result, ${c("items")} = null
  where x.${c("run")} = complete_import_chunk.run and x.${c("entity")} = complete_import_chunk.entity
    and x.${c("chunk")} = complete_import_chunk.chunk and x.${c("status")} = 'claimed';
  return found;
end;
$$;
${serviceGrant(`${fn("complete_import_chunk")}(uuid, text, integer, jsonb)`)}

-- One worker step: claim the chunk, write it with import_upsert_batch and mark it
-- done, in one transaction, so a failure leaves the chunk pending for the next try.
-- A chunk that is done answers what its batch answered; one that is missing or
-- held by another worker, or of a run that is not running, answers { skipped: true };
-- one marked failed answers { failed: true, message }. A chunk whose earlier wave
-- is still open is queued again with a delay and answers { waiting: true }.
create or replace function ${fn("process_import_chunk")}(run uuid, entity text, chunk integer)
returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run ${runs};
  v_done jsonb;
  v_claim jsonb;
  v_result jsonb;
begin
  select x.${c("result")} into v_done from ${chunks} x
  where x.${c("run")} = process_import_chunk.run and x.${c("entity")} = process_import_chunk.entity
    and x.${c("chunk")} = process_import_chunk.chunk and x.${c("status")} = 'done';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('done', true);
  end if;
  select x.${c("result")} into v_done from ${chunks} x
  where x.${c("run")} = process_import_chunk.run and x.${c("entity")} = process_import_chunk.entity
    and x.${c("chunk")} = process_import_chunk.chunk and x.${c("status")} = 'failed';
  if found then
    return coalesce(v_done, '{}'::jsonb) || jsonb_build_object('failed', true);
  end if;
  select * into v_run from ${runs} r where r.${r("id")} = process_import_chunk.run;
  if not found or v_run.${r("status")} <> 'running' then
    return jsonb_build_object('skipped', true);
  end if;
${wait}  v_claim := ${fn("claim_import_chunk")}(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk);
  if v_claim is null then
    return jsonb_build_object('skipped', true);
  end if;
  v_result := ${fn("import_upsert_batch")}(process_import_chunk.run, process_import_chunk.entity, v_claim -> 'items');
  perform ${fn("complete_import_chunk")}(process_import_chunk.run, process_import_chunk.entity, process_import_chunk.chunk, v_result);
  return v_result;
end;
$$;
${serviceGrant(`${fn("process_import_chunk")}(uuid, text, integer)`)}

-- How many chunks of a run are pending, claimed and done, so a caller knows when to
-- finish the run.
create or replace function ${fn("import_chunk_progress")}(run uuid)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select jsonb_build_object(
    'pending', count(*) filter (where x.${c("status")} = 'pending'),
    'claimed', count(*) filter (where x.${c("status")} = 'claimed'),
    'done', count(*) filter (where x.${c("status")} = 'done'),
    'failed', count(*) filter (where x.${c("status")} = 'failed'),
    'stagingClosed', exists (
      select 1 from ${runs} r
      where r.${r("id")} = import_chunk_progress.run and r.${r("stagingClosedAt")} is not null)
  )
  from ${chunks} x
  where x.${c("run")} = import_chunk_progress.run
$$;
${serviceGrant(`${fn("import_chunk_progress")}(uuid)`)}

-- Marks that every chunk of a run is stored: store_import_chunk refuses new
-- ones with IMPORT_STAGING_CLOSED, and with chunks.requireClosedStaging
-- finish_import_run waits for it. Closing again keeps the first time; a run
-- that is not pending or running answers IMPORT_RUN_NOT_RUNNING.
create or replace function ${fn("close_import_staging")}(run uuid)
returns timestamptz
language plpgsql
security invoker
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run ${runs};
begin
  ${loadRecordUnguarded(`select * into v_run from ${runs} r where r.${r("id")} = close_import_staging.run for update;`, fail("IMPORT_NOT_FOUND", "import not found", "P0002"), "service caller")}
  if v_run.${r("status")} not in ('pending', 'running') then
    ${conflict("IMPORT_RUN_NOT_RUNNING", "the import is not running")}
  end if;
  update ${runs} r set ${r("stagingClosedAt")} = coalesce(r.${r("stagingClosedAt")}, now())
  where r.${r("id")} = close_import_staging.run
  returning r.${r("stagingClosedAt")} into v_run.${r("stagingClosedAt")};
  return v_run.${r("stagingClosedAt")};
end;
$$;
${serviceGrant(`${fn("close_import_staging")}(uuid)`)}
`;
}

/** The contract entries of the chunk functions. */
export const CHUNK_CONTRACT = [
  {
    name: "store_import_chunk",
    args: ["uuid", "text", "integer", "jsonb"],
    returns: "boolean",
  },
  {
    name: "claim_import_chunk",
    args: ["uuid", "text", "integer", "integer"],
    returns: "jsonb",
  },
  {
    name: "complete_import_chunk",
    args: ["uuid", "text", "integer", "jsonb"],
    returns: "boolean",
  },
  {
    name: "fail_import_chunk",
    args: ["uuid", "text", "integer", "text", "boolean"],
    returns: "boolean",
  },
  {
    name: "process_import_chunk",
    args: ["uuid", "text", "integer"],
    returns: "jsonb",
  },
  { name: "import_chunk_progress", args: ["uuid"], returns: "jsonb" },
  { name: "close_import_staging", args: ["uuid"], returns: "timestamptz" },
  { name: "import_chunk_maintenance", args: [], returns: "jsonb" },
] as const;

const RETENTION = /^\d+ (?:seconds?|minutes?|hours?|days?)$/u;

/** `blocks.imports.options.chunks`, checked. */
export interface ChunkRetention {
  /** How long a failed chunk keeps its items. */
  readonly keepFailedItems: string;
  /**
   * Ends a run idle for longer, once its lease ran out; `null` leaves runs
   * alone.
   */
  readonly staleAfter: string | null;
  /** What ending a stale run does: cancel it, or fail it. */
  readonly onStale: "cancel" | "fail";
  /** Whether `finish_import_run` waits for `close_import_staging`. */
  readonly requireClosedStaging: boolean;
}

function chunkRetentionOf(ctx: BlockSqlContext): ChunkRetention {
  const raw: unknown = ctx.option("chunks") ?? {};
  const record = typeof raw === "object" && raw !== null ? raw : {};

  const keep = "keepFailedItems" in record ? record.keepFailedItems : "7 days";

  const stale = "staleAfter" in record ? record.staleAfter : null;

  for (const [name, value] of [
    ["keepFailedItems", keep],
    ["staleAfter", stale],
  ] as const) {
    if (
      value !== null &&
      value !== undefined &&
      (typeof value !== "string" || !RETENTION.test(value))
    ) {
      throw new TypeError(
        `blocks['imports'].options.chunks.${name} is an interval such as "7 days" (got ${JSON.stringify(value)})`,
      );
    }
  }

  const onStale = "onStale" in record ? record.onStale : "cancel";

  if (onStale !== undefined && onStale !== "cancel" && onStale !== "fail") {
    throw new TypeError(
      `blocks['imports'].options.chunks.onStale is "cancel" or "fail" (got ${JSON.stringify(onStale)})`,
    );
  }

  const closed =
    "requireClosedStaging" in record ? record.requireClosedStaging : false;

  if (closed !== undefined && typeof closed !== "boolean") {
    throw new TypeError(
      `blocks['imports'].options.chunks.requireClosedStaging is a boolean (got ${JSON.stringify(closed)})`,
    );
  }

  return {
    keepFailedItems: typeof keep === "string" ? keep : "7 days",
    staleAfter: typeof stale === "string" ? stale : null,
    onStale: onStale === "fail" ? "fail" : "cancel",
    requireClosedStaging: closed === true,
  };
}

/** Whether `finish_import_run` refuses a run whose staging is still open. */
export function requireClosedStaging(ctx: BlockSqlContext): boolean {
  return chunkRetentionOf(ctx).requireClosedStaging;
}

/**
 * SQL that is true while an earlier wave of `run`'s plan than `entity`'s still
 * has a chunk that is not done. `run` is a row of the runs table.
 */
export function openWaveSql(
  ctx: BlockSqlContext,
  run: string,
  runId: string,
  entity: string,
): string {
  const plan = `${run}.${ctx.col("runs", "plan")}`;
  const k = (column: string): string => ctx.col("chunks", column);

  return `coalesce((${plan} ->> 'unordered')::boolean, false) is distinct from true
    and jsonb_typeof(${plan} -> 'waves') = 'array'
    and exists (
      select 1 from jsonb_array_elements(${plan} -> 'waves') with ordinality as w(wave, n)
      where w.wave ? ${entity} and exists (
        select 1 from jsonb_array_elements(${plan} -> 'waves') with ordinality as earlier(wave, n)
        cross join lateral jsonb_array_elements_text(earlier.wave) dep(entity)
        join ${ctx.table("chunks")} c on c.${k("run")} = ${runId}
          and c.${k("entity")} = dep.entity and c.${k("status")} <> 'done'
        where earlier.n < w.n))`;
}

/**
 * The `chunks` part of a run's JSON: how many chunks are in each status and how
 * many bytes of items they still hold.
 */
export function chunkSummary(
  ctx: BlockSqlContext,
  runId: string,
  includeBytes = true,
): string {
  const c = (column: string): string => ctx.col("chunks", column);

  return `(
    select jsonb_build_object(
      'pending', count(*) filter (where k.${c("status")} = 'pending'),
      'claimed', count(*) filter (where k.${c("status")} = 'claimed'),
      'done', count(*) filter (where k.${c("status")} = 'done'),
      'failed', count(*) filter (where k.${c("status")} = 'failed'),
      'bytes', ${includeBytes ? `coalesce(sum(pg_column_size(k.${c("items")})), 0)` : "0"}
    )
    from ${ctx.table("chunks")} k
    where k.${c("run")} = ${runId}
  )`;
}

/**
 * `import_chunk_maintenance()`, the imports job of `maintenance()`: drops the
 * items of chunks whose run ended and of failed chunks past `keepFailedItems`,
 * and with `staleAfter` cancels a run whose heartbeat stopped.
 */
export function chunkMaintenance(ctx: BlockSqlContext, runs: string): string {
  const chunks = ctx.table("chunks");
  const c = (column: string): string => ctx.col("chunks", column);
  const r = (column: string): string => ctx.col("runs", column);
  const { keepFailedItems, staleAfter, onStale } = chunkRetentionOf(ctx);

  const refresh = ctx.installed("search")
    ? `    perform ${ctx.of("search").fn("search_refresh_run")}(v_stale.${r("id")});\n`
    : "";

  const message = `'the import showed no sign of life for ${staleAfter ?? ""}; maintenance ended it'`;

  const end =
    onStale === "fail"
      ? `    update ${runs} r set ${r("status")} = ${ctx.cast("runs", "status", "'failed'")}, ${r("outcome")} = 'stale', ${r("finishedAt")} = now(),
      ${r("errors")} = r.${r("errors")} || jsonb_build_array(jsonb_build_object('entity', null, 'key', null, 'code', 'IMPORT_RUN_STALE', 'message', ${message}))
    where r.${r("id")} = v_stale.${r("id")};
    ${ctx.record({
      type: "import.failed",
      payload: `jsonb_build_object('organizationId', v_stale.${r("tenant")}, 'id', v_stale.${r("id")}, 'error', ${message})`,
      subject: `'imports/' || v_stale.${r("id")}::text`,
      tenant: `v_stale.${r("tenant")}`,
      audit: false,
    })}
    v_failed := v_failed + 1;`
      : `    update ${runs} r set ${r("status")} = ${ctx.cast("runs", "status", "'canceled'")}, ${r("outcome")} = 'stale', ${r("finishedAt")} = now()
    where r.${r("id")} = v_stale.${r("id")};
${dryRunCleanup(ctx, "v_stale", `v_stale.${r("id")}`)}
    v_canceled := v_canceled + 1;`;

  // A run is stale once its lease ran out and nothing touched it for
  // staleAfter: no start, heartbeat or chunk stored, claimed or done.
  const ending =
    staleAfter === null
      ? ""
      : `  for v_stale in
    select * from ${runs} r
    where r.${r("status")} in ('pending', 'running')
      and coalesce(r.${r("leaseUntil")}, '-infinity'::timestamptz) < now()
      and greatest(r.${r("createdAt")}, r.${r("startedAt")}, r.${r("heartbeatAt")}, (
        select max(greatest(k.${c("createdAt")}, k.${c("claimedAt")}, k.${c("doneAt")}))
        from ${chunks} k where k.${c("run")} = r.${r("id")})) < now() - interval '${staleAfter}'
    for update skip locked
  loop
${end}
    perform ${ctx.fn("import_note_issue")}(v_stale.${r("id")}, v_stale.${r("source")}, v_stale.${r("id")}::text, 'error', 'IMPORT_RUN_STALE', ${message});
${refresh}  end loop;
`;

  return `
-- The imports job of maintenance(): drops the items of chunks whose run ended
-- and of failed chunks older than keepFailedItems${staleAfter === null ? "" : `, and ${onStale === "fail" ? "fails" : "cancels"} a run whose\n-- lease ran out and that was idle for longer than staleAfter`}.
create or replace function ${ctx.fn("import_chunk_maintenance")}()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_canceled integer := 0;
  v_failed integer := 0;
  v_cleared integer;
  v_stale ${runs};
begin
${ending}  update ${chunks} x set ${c("items")} = null
  where x.${c("items")} is not null
    and (x.${c("run")} in (
        select r.${r("id")} from ${runs} r
        where r.${r("status")} in ('completed', 'canceled')
          or (r.${r("status")} = 'failed' and r.${r("finishedAt")} < now() - interval '${keepFailedItems}'))
      or (x.${c("status")} = 'failed' and x.${c("doneAt")} < now() - interval '${keepFailedItems}'));
  get diagnostics v_cleared = row_count;
${revertHooks(ctx).maintenance}  return jsonb_build_object('cleared', v_cleared, 'canceled', v_canceled, 'failed', v_failed);
end;
$$;
${serviceGrant(`${ctx.fn("import_chunk_maintenance")}()`)}
`;
}

/** `enqueue_import_chunks`: one job per chunk, a new key for a failed one. */
export function chunkEnqueue(ctx: BlockSqlContext, runs: string): string {
  const chunks = ctx.table("chunks");
  const c = (column: string): string => ctx.col("chunks", column);
  const r = (column: string): string => ctx.col("runs", column);

  const queue = ctx.enqueue(
    "imports",
    `jsonb_build_object('run', v_run.${r("id")}, 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk)`,
    `v_run.${r("id")}::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text`,
  );

  const retryQueue = ctx.enqueue(
    "imports",
    `jsonb_build_object('run', v_run.${r("id")}, 'entity', enqueue_import_chunks.entity, 'chunk', v_chunk)`,
    `v_run.${r("id")}::text || ':' || enqueue_import_chunks.entity || ':' || v_chunk::text || ':retry:' || extract(epoch from clock_timestamp())::text`,
  );

  return `-- Queues one job per chunk of an entity's items, so a worker writes a large
-- import in batches; the dedupe key makes a retry harmless.
create or replace function ${ctx.fn("enqueue_import_chunks")}(run uuid, entity text, chunks integer)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
#variable_conflict use_column
declare
  v_run ${runs};
  v_chunk integer;
  v_failed integer[];
begin
  ${loadRecordUnguarded(`select * into v_run from ${runs} r where r.${r("id")} = enqueue_import_chunks.run;`, fail("IMPORT_NOT_FOUND", "import not found", "P0002"), "service caller")}
  if enqueue_import_chunks.chunks is null or enqueue_import_chunks.chunks < 1 then
    ${fail("IMPORT_ITEM_INVALID", "chunks must be at least 1", "22023")}
  end if;
  select coalesce(array_agg(x.${c("chunk")}), '{}') into v_failed from ${chunks} x
  where x.${c("run")} = enqueue_import_chunks.run and x.${c("entity")} = enqueue_import_chunks.entity
    and x.${c("status")} = 'failed';
  -- A failed chunk that still has its items goes back to pending, with a new
  -- job, so a retry reaches it.
  update ${chunks} x set ${c("status")} = 'pending', ${c("claimedAt")} = null,
    ${c("doneAt")} = null, ${c("result")} = null
  where x.${c("run")} = enqueue_import_chunks.run and x.${c("entity")} = enqueue_import_chunks.entity
    and x.${c("status")} = 'failed' and x.${c("items")} is not null;
  for v_chunk in 0 .. enqueue_import_chunks.chunks - 1 loop
    if v_chunk = any (v_failed) then
      ${retryQueue}
    else
      ${queue}
    end if;
  end loop;
  return enqueue_import_chunks.chunks;
end;
$$;
${serviceGrant(`${ctx.fn("enqueue_import_chunks")}(uuid, text, integer)`)}
`;
}
